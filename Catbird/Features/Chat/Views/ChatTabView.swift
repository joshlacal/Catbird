import CatbirdMLSCore
import OSLog
import Petrel
import SwiftUI

#if os(iOS)

// MARK: - MLS Conversation Prompt

/// Single confirmation/status prompt for MLS conversation destructive actions.
///
/// Deliberately one value driving one `.alert` layer. These conversation lists
/// live in the eagerly-built `MainContentView` tab tree, where every extra
/// modifier layer enlarges the composed view value on the main thread stack.
/// Separate alerts per action overflowed the 1 MB device stack at launch.
struct MLSConversationPrompt: Identifiable {
  enum Kind {
    case confirmDeleteForMe(MLSConversationModel, targetDID: String)
    case confirmLeave(MLSConversationModel)
    case status
  }

  let id = UUID()
  let kind: Kind
  let title: String
  let message: String

  static func deleteForMe(_ conversation: MLSConversationModel, targetDID: String) -> Self {
    .init(
      kind: .confirmDeleteForMe(conversation, targetDID: targetDID),
      title: String(localized: "Delete Conversation for Me?", comment: "Alert title confirming local deletion of an encrypted conversation"),
      message: String(
        localized: "This will remove the conversation and its message history from this device only. You will not leave the conversation, and other participants will not be affected. This cannot be undone.",
        comment: "Alert message explaining local-only deletion of an encrypted conversation"
      )
    )
  }

  static func leave(_ conversation: MLSConversationModel) -> Self {
    .init(
      kind: .confirmLeave(conversation),
      title: String(localized: "Leave Conversation?", comment: "Alert title confirming leaving an encrypted conversation"),
      message: String(
        localized: "Are you sure you want to leave this conversation? You will no longer be able to send or receive messages.",
        comment: "Alert message explaining consequences of leaving an encrypted conversation"
      )
    )
  }

  static func status(title: String, message: String) -> Self {
    .init(kind: .status, title: title, message: message)
  }
}

// MARK: - Chat Tab View

struct ChatTabView: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppState.self) private var appState
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.composerTransitionNamespace) private var composerNamespace
  @Environment(\.scenePhase) private var scenePhase

  @State private var selectedConvoId: String?
  /// A first message's new conversation, held while a destination (such as the person's
  /// profile) is pushed over its draft screen, so finishing the send doesn't pop it.
  @State private var pendingDraftHandoff: (selection: String, conversation: String)?
  @State private var searchText = ""
  @State private var isShowingErrorAlert = false
  @State private var lastErrorMessage: String?
  @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
  @State private var preferredCompactColumn: NavigationSplitViewColumn = .sidebar
  @State private var showingNewMessageSheet = false
  @State private var dismissedSpacesNoticeKey: String?
  @State private var coordinator = UnifiedChatCoordinator()
  @State private var mlsController = MLSUnifiedListController()
  @State private var isTabVisible = false
  @State private var hasAppearedInSession = false
  fileprivate let logger = Logger(subsystem: "blue.catbird", category: "ChatUI")
  @State private var mlsConversationPrompt: MLSConversationPrompt?
  @State private var deviceApproval = DeviceApprovalModel()

  /// Per-account MLS chat enabled state
  private var mlsChatEnabledForCurrentAccount: Bool {
    appState.isMLSRuntimeAllowed
  }

  private var blueskyLoadSnapshot: UnifiedChatCoordinator.BlueskyLoadSnapshot {
    UnifiedChatCoordinator.BlueskyLoadSnapshot(
      isLoading: appState.chatManager.loadingConversations,
      hasAttemptedLoad: appState.chatManager.hasAttemptedConversationsLoad,
      lastLoadFailed: appState.chatManager.lastConversationsLoadFailed
    )
  }

  /// Retained for backwards compatibility.
  /// No longer drives view switching — the unified list shows both types together.
  enum ChatMode: String, CaseIterable {
    case bluesky = "Bluesky DMs"
    case mls = "Catbird Groups"

    var displayName: String {
      switch self {
      case .bluesky:
        return String(localized: "Bluesky DMs", comment: "Chat mode label for Bluesky direct messages")
      case .mls:
        return String(localized: "Encrypted Chat", comment: "Chat mode label for Catbird encrypted conversations")
      }
    }

    var icon: String {
      switch self {
      case .bluesky: return "bubble.left.and.bubble.right"
      case .mls: return "lock.shield"
      }
    }
  }

  private var chatNavigationPath: Binding<NavigationPath> {
    sceneContext.navigationManager.pathBinding(for: 4)
  }

  private var shouldUseSplitView: Bool {
    horizontalSizeClass == .regular
  }

  // MARK: - Body

  var body: some View {
    chatContainer
      .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
      .background(MLSIntroSheetHost(isActive: isTabVisible))
      .onAppear(perform: handleOnAppear)
      .onDisappear(perform: handleOnDisappear)
      .onChange(of: scenePhase) { oldPhase, newPhase in
        handleScenePhaseChange(from: oldPhase, to: newPhase)
      }
      .onChange(of: selectedConvoId) { oldValue, newValue in
        handleConversationChange(oldValue: oldValue, newValue: newValue)
        publishOpenConversation()
        if shouldUseSplitView {
          preferredCompactColumn = newValue != nil ? .detail : .sidebar
        }
      }
      .onChange(of: sceneContext.navigationManager.reselectionCount(for: AppNavigationManager.chatTabIndex)) { _, _ in
        guard isTabVisible else { return }
        sceneContext.navigationManager.requestChatRoot()
        consumeNavigationRequests()
      }
    .onChange(of: appState.chatManager.acceptedConversations) { _, newValue in
      guard isTabVisible else { return }
      resetUnifiedListForCurrentAccountIfNeeded()
      guard mlsController.accountDID == appState.userDID else { return }
      coordinator.blueskyConversations = newValue
    }
    .onChange(of: appState.userDID) { _, _ in
      handleAccountContextChanged()
    }
    .onChange(of: sceneContext.navigationManager.targetConversationId) { _, _ in
      consumeNavigationRequests()
    }
    .onChange(of: sceneContext.navigationManager.chatRootRequestID) { _, _ in
      consumeNavigationRequests()
    }
    .onChange(of: sceneContext.navigationManager.targetMLSConversationId) { _, _ in
      consumeNavigationRequests()
    }
    .onChange(of: appState.chatManager.errorState) { oldError, newError in
      handleErrorStateChange(oldError: oldError, newError: newError)
    }
    .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MLSConversationLeft"))) { note in
      // MLSConversationDetailView/MLSGroupDetailView post this after a successful
      // leave. Its own `dismiss()` is a no-op here since this view is hosted inline
      // (driven by `selectedConvoId`), not sheet-presented — without this, leaving
      // via the Chat Info sheet left the just-left conversation's detail screen
      // stuck on screen showing a "couldn't load messages" error.
      if let convoID = note.object as? String, convoID == selectedConvoId {
        selectedConvoId = nil
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MLSConversationDeleted"))) { note in
      guard let convoID = note.object as? String else { return }
      if let noteDID = note.userInfo?["userDID"] as? String {
        guard noteDID == appState.userDID else { return }
      }
      mlsController.removeConversationLocally(convoID, coordinator: coordinator)
      if convoID == selectedConvoId {
        selectedConvoId = nil
      }
    }
    // One alert layer, not three: this body sits inside the eagerly-built
    // MainContentView tab tree, where each extra modifier layer grows the
    // composed view value. Three stacked alerts here exhausted the 1 MB
    // device main-thread stack at launch (EXC_BAD_ACCESS on the stack guard).
    .alert(
      mlsConversationPrompt?.title ?? "",
      isPresented: .init(
        get: { mlsConversationPrompt != nil },
        set: { if !$0 { mlsConversationPrompt = nil } }
      ),
      presenting: mlsConversationPrompt
    ) { prompt in
      switch prompt.kind {
      case .confirmDeleteForMe(let convo, let targetDID):
        Button("Cancel", role: .cancel) { mlsConversationPrompt = nil }
        Button("Delete for Me", role: .destructive) {
          mlsConversationPrompt = nil
          deleteMLSConversationForMe(convo, targetDID: targetDID)
        }
      case .confirmLeave(let convo):
        Button("Cancel", role: .cancel) { mlsConversationPrompt = nil }
        Button("Leave", role: .destructive) {
          mlsConversationPrompt = nil
          leaveMLSConversation(convo)
        }
      case .status:
        Button("OK", role: .cancel) { mlsConversationPrompt = nil }
      }
    } message: { prompt in
      Text(prompt.message)
    }
    .alert(isPresented: $isShowingErrorAlert, content: createErrorAlert)
    .sheet(isPresented: $showingNewMessageSheet) {
      NewConversationView()
        .composerZoomTransition(namespace: composerNamespace)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
    #if !targetEnvironment(macCatalyst)
    .overlay(alignment: .bottomTrailing) {
      if shouldShowChatFAB {
        ChatFAB(
          newMessageAction: {
            showingNewMessageSheet = true
          },
          matchedSourceID: isTabVisible ? "compose" : "compose.inactive.chat"
        )
        .nuxNudge(id: .groupChatsAnnouncement)
        .padding(.bottom, 20)
        .padding(.trailing, 20)
        // Span the tab content so the layer's bottom is the safe-area edge,
        // then rest that edge on the tab bar itself.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .restsOnTabBar()
      }
    }
    #endif
  }

  @ViewBuilder
  private var chatContainer: some View {
    if shouldUseSplitView {
      NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $preferredCompactColumn) {
        unifiedSidebarContent
          .navigationSplitViewColumnWidth(min: 320, ideal: 380, max: 400)
      } detail: {
        unifiedDetailContent
      }
      .navigationSplitViewStyle(.automatic)
    } else {
      NavigationStack(path: chatNavigationPath) {
        unifiedSidebarContent
          .navigationDestination(item: $selectedConvoId) { convoId in
            conversationDetailContent(for: convoId)
          }
          .navigationDestination(for: NavigationDestination.self) { destination in
            NavigationHandler.viewForDestination(
              destination,
              path: chatNavigationPath,
              appState: appState
            )
          }
      }
      .onChange(of: chatNavigationPath.wrappedValue.isEmpty) { _, isEmpty in
        handleDetailPathEmptyChange(isEmpty)
      }
    }
  }

  // MARK: - Unified Sidebar

  @ViewBuilder
  private var conversationList: some View {
    if shouldUseSplitView {
      List(selection: $selectedConvoId) {
        conversationListRows
      }
    } else {
      List {
        conversationListRows
      }
    }
  }

  @ViewBuilder
  private var conversationListRows: some View {
    if !searchText.isEmpty {
      searchResultsContent
    } else {
      if mlsChatEnabledForCurrentAccount,
         let eligibility = appState.spacesEligibility,
         !eligibility.eligible,
         !isSpacesNoticeDismissed(for: eligibility) {
        Section {
          MLSSpacesNoticeCard(
            eligibility: eligibility,
            onReauthorizeScopes: { present in
              await appState.reauthorizeSpacesForMLS(present: present)
            },
            onTurnOffEncryptedChat: {
              do {
                try await appState.optOutOfMLSChat()
                return nil
              } catch {
                return ChatFailureMessage.text(for: error, context: .turnOffEncryptedChat)
              }
            },
            onDismiss: {
              dismissSpacesNotice(for: eligibility)
            }
          )
          .listRowInsets(EdgeInsets(top: Space.sm, leading: Space.md, bottom: Space.sm, trailing: Space.md))
          .listRowSeparator(.hidden)
          .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
        }
      }

      if mlsChatEnabledForCurrentAccount, deviceApproval.copy != nil {
        Section {
          DeviceApprovalCard(model: deviceApproval)
            .listRowInsets(EdgeInsets(top: Space.sm, leading: Space.md, bottom: Space.sm, trailing: Space.md))
            .listRowSeparator(.hidden)
            .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
        }
      }

      if case .partialMLSFailure(let message) = coordinator.inboxLoadStatus {
        Section {
          CatbirdNotice(
            tone: .error,
            title: Text(
              "Encrypted Chats Unavailable",
              comment: "Inline banner title when encrypted chats fail to load while Bluesky DMs are visible"
            ),
            message: Text(message),
            actionTitle: Text(
              "Retry",
              comment: "Button title to retry loading encrypted chats"
            ),
            action: {
              Task { await retryMLSConversations() }
            }
          )
          .listRowInsets(EdgeInsets(top: Space.sm, leading: Space.md, bottom: Space.sm, trailing: Space.md))
          .listRowSeparator(.hidden)
          .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
        }
      }

      Section {
        MessageRequestsInboxRow()
          .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)

        ForEach(coordinator.conversations) { item in
          unifiedRow(for: item)
            .listRowSeparator(item.id == coordinator.conversations.first?.id ? .hidden : .visible, edges: .top)
        }

        if shouldShowPagination {
          paginationView
        }

        Spacer()
          .frame(height: 80)
          .listRowSeparator(.hidden)
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
      }
      .listSectionSeparator(.hidden, edges: .top)
    }
  }

  @ViewBuilder
  private var unifiedSidebarContent: some View {
    conversationList
    // Keyed on the account, not per row: explicit `.id()` on rows inside a List's
    // ForEach breaks the collection view diff (UICollectionView "invalid number of
    // items in section" crash when an update lands mid-transition).
    .id(appState.userDID)
    .listStyle(.plain)
    // A conversation that moves (new message, send) slides to its new place.
    .catbirdAnimation(Motion.enter, value: coordinator.conversations.map(\.id))
    .scrollContentBackground(.hidden)
    .modifier(DeviceApprovalTracking(model: deviceApproval, isActive: isTabVisible))
    .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
    .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search")
    .onChange(of: searchText) { _, newValue in
      appState.chatManager.searchLocal(searchTerm: newValue, currentUserDID: appState.userDID)
    }
    .onChange(of: blueskyLoadSnapshot) { _, newValue in
      guard isTabVisible else { return }
      coordinator.updateBlueskyLoadState(newValue)
    }
    .refreshable {
      await reloadAllConversations()
    }
    .overlay {
      listOverlay
    }
    .navigationTitle("Messages")
    #if os(iOS)
    .toolbarTitleDisplayMode(.large)
    #endif
    .themedNavigationBar(appState.themeManager)
    #if !targetEnvironment(macCatalyst)
    .toolbar {
      ToolbarItem(placement: .cancellationAction) {
        MessageRequestsButton()
      }
      if shouldUseSplitView {
        ToolbarItem(placement: .primaryAction) {
          Button {
            showingNewMessageSheet = true
          } label: {
            Label("New Message", systemImage: "square.and.pencil")
          }
        }
      }
      ToolbarItem(placement: .primaryAction) {
        ChatToolbarMenu()
      }
      ToolbarItem(placement: .primaryAction) {
        SettingsAvatarToolbarButton {
          sceneContext.presentSettings(.home)
        }
      }
    }
    #endif
  }

  // MARK: - Empty, Loading and Error States

  @ViewBuilder
  private var listOverlay: some View {
    if !searchText.isEmpty {
      if appState.chatManager.filteredProfiles.isEmpty && filteredUnifiedConversations.isEmpty {
        ContentUnavailableView.search(text: searchText)
      }
    } else {
      switch coordinator.inboxLoadStatus {
      case .loading:
        ProgressView()
      case .failed(let message):
        ContentUnavailableView {
          Label("Couldn’t Load Messages", systemImage: "wifi.exclamationmark")
        } description: {
          Text(message)
            .enhancedAppBody()
        } actions: {
          Button("Try Again") {
            Task { await reloadAllConversations() }
          }
          .buttonStyle(.catbird(.primary, size: .md))
        }
      case .empty:
        CatbirdEmptyState(
          "It’s Quiet in Here",
          message: "Start a chat and it will show up here."
        ) {
          Button("New Message") {
            showingNewMessageSheet = true
          }
          .buttonStyle(.catbird(.primary, size: .md))
        }
      case .partialMLSFailure, .ready:
        EmptyView()
      }
    }
  }

  // MARK: - Row Routing

  @ViewBuilder
  private func selectableConversationRow<Content: View>(
    id: String,
    @ViewBuilder content: () -> Content
  ) -> some View {
    if shouldUseSplitView {
      content()
        .tag(id)
    } else {
      Button {
        showConversation(id)
      } label: {
        content()
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
  }

  @ViewBuilder
  private func unifiedRow(for item: UnifiedConversation) -> some View {
    switch item {
    case .bluesky(let convo):
      selectableConversationRow(id: item.id) {
        ConversationRow(convo: convo, currentUserDID: appState.userDID)
      }
      .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
      .modifier(ConditionalSwipeActions(conversation: convo, enabled: true))
      .modifier(ConversationContextMenu(conversation: convo))

    case .mls(let convo, let participants, let unreadCount, let lastMessage, let memberChange, _):
      selectableConversationRow(id: item.id) {
        MLSConversationRowView(
          conversation: convo,
          participants: participants,
          recentMemberChange: memberChange,
          unreadCount: unreadCount,
          lastMessage: lastMessage
        )
      }
      .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
      .swipeActions(edge: .trailing, allowsFullSwipe: false) {
        Button(role: .destructive) {
          mlsConversationPrompt = .deleteForMe(convo, targetDID: appState.userDID)
        } label: {
          Label("Delete for Me", systemImage: "trash")
        }
        Button(role: .destructive) {
          mlsConversationPrompt = .leave(convo)
        } label: {
          Label("Leave", systemImage: "rectangle.portrait.and.arrow.right")
        }
        Button {
          toggleMLSMute(convo)
        } label: {
          if convo.isMuted {
            Label("Unmute", systemImage: "bell")
          } else {
            Label("Mute", systemImage: "bell.slash")
          }
        }
        .tint(convo.isMuted ? Color.accentColor : .orange)
      }
      .contextMenu {
        Button {
          markMLSConversationAsRead(convo)
        } label: {
          Label("Mark as Read", systemImage: "envelope.open")
        }
        .disabled(unreadCount == 0)

        Button {
          toggleMLSMute(convo)
        } label: {
          if convo.isMuted {
            Label("Unmute", systemImage: "bell")
          } else {
            Label("Mute", systemImage: "bell.slash")
          }
        }

        Divider()

        Button {
          openMLSConversationInfo(convo.conversationID)
        } label: {
          Label("Chat Info", systemImage: "info.circle")
        }

        Divider()

        Button(role: .destructive) {
          mlsConversationPrompt = .deleteForMe(convo, targetDID: appState.userDID)
        } label: {
          Label("Delete for Me", systemImage: "trash")
        }

        Button(role: .destructive) {
          mlsConversationPrompt = .leave(convo)
        } label: {
          Label("Leave Conversation", systemImage: "rectangle.portrait.and.arrow.right")
        }
      }
    }
  }

  // MARK: - Unified Detail

  @ViewBuilder
  private func conversationDetailContent(for convoId: String) -> some View {
    // Keep the detail identity stable while a deep-linked conversation's
    // sidebar row arrives; list membership must not replace its lifecycle.
    // Before the row arrives, route by id shape so MLS deep links don't open
    // the Bluesky detail view.
    if let recipientDID = MLSDirectDraftRoute.recipientDID(fromSelectionID: convoId) {
      // No chat with this person yet: the chat screen for them, whose first message
      // creates the conversation and then selects it.
      DirectChatDraftView(recipientDID: recipientDID) { _, conversationID in
        // The send can finish after they have moved on; only replace this screen, and
        // wait until anything pushed over it has been popped.
        guard selectedConvoId == convoId else { return }
        if chatNavigationPath.wrappedValue.isEmpty {
          showConversation(conversationID)
        } else {
          pendingDraftHandoff = (convoId, conversationID)
        }
      }
      .id("\(convoId):\(appState.userDID)")
    } else if isMLSConversation(convoId) {
      // MLSConversationDetailView already gates pending requests internally via MLSRequestConversationGate.
      MLSConversationDetailView(conversationId: convoId)
        .id("\(convoId):\(appState.userDID)")
    } else {
      ConversationView(convoId: convoId, isChatTabSelection: true)
        .id(convoId)
    }
  }

  @ViewBuilder
  private var unifiedDetailContent: some View {
    NavigationStack(path: chatNavigationPath) {
      if let convoId = selectedConvoId {
        conversationDetailContent(for: convoId)
      } else {
        EmptyConversationView()
      }
    }
    .navigationDestination(for: NavigationDestination.self) { destination in
      NavigationHandler.viewForDestination(
        destination,
        path: chatNavigationPath,
        appState: appState
      )
    }
    // A destination pushed over the conversation takes the screen until it is popped. Observed
    // on the detail stack rather than added to the body's chain (see the note at its alert).
    .onChange(of: chatNavigationPath.wrappedValue.isEmpty) { _, isEmpty in
      handleDetailPathEmptyChange(isEmpty)
    }
  }

  private func handleDetailPathEmptyChange(_ isEmpty: Bool) {
    publishOpenConversation()
    if isEmpty, let handoff = pendingDraftHandoff {
      pendingDraftHandoff = nil
      if selectedConvoId == handoff.selection {
        showConversation(handoff.conversation)
      }
    }
  }

  // MARK: - Search Results

  private var filteredUnifiedConversations: [UnifiedConversation] {
    coordinator.conversations.filter {
      $0.matchesSearch(searchText, currentUserDID: appState.userDID)
    }
  }

  @ViewBuilder
  private var searchResultsContent: some View {
    if !appState.chatManager.filteredProfiles.isEmpty {
      Section("Contacts") {
        ForEach(appState.chatManager.filteredProfiles, id: \.did) { profileBasic in
          contactRow(for: profileBasic)
        }
      }
    }

    if !filteredUnifiedConversations.isEmpty {
      Section("Conversations") {
        ForEach(filteredUnifiedConversations) { item in
          unifiedRow(for: item)
        }
      }
    }
  }

  @ViewBuilder
  private func contactRow(for profileBasic: ChatBskyActorDefs.ProfileViewBasic) -> some View {
    Button {
      startConversation(with: profileBasic)
    } label: {
      HStack {
        ChatProfileAvatarView(profile: profileBasic, size: 40)
        VStack(alignment: .leading) {
          Text(profileBasic.chatDisplayName)
            .appHeadline()
            .foregroundColor(.primary)
          Text(verbatim: "@\(profileBasic.handle.description)")
            .appSubheadline()
            .foregroundColor(.secondary)
          if profileBasic.chatDisabled == true {
            Text("Can’t be messaged")
              .appCaption()
              .foregroundColor(.secondary)
          }
        }
      }
      .spacingSM(.vertical)
    }
    .buttonStyle(.plain)
    .disabled(profileBasic.chatDisabled == true)
    .opacity(profileBasic.chatDisabled == true ? 0.5 : 1)
    .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
  }

  // MARK: - Helper Properties

  /// The floating New Message button only shows over the bare list; split
  /// layouts use the sidebar toolbar button so it never covers the composer.
  /// Once mounted after the first Messages visit, keep it resident across tab
  /// switches so Liquid Glass chrome and tab-bar clearance probes aren't rebuilt.
  private var shouldShowChatFAB: Bool {
    guard (isTabVisible || hasAppearedInSession), !shouldUseSplitView else { return false }
    return selectedConvoId == nil && chatNavigationPath.wrappedValue.isEmpty
  }

  private var shouldShowPagination: Bool {
    !appState.chatManager.acceptedConversations.isEmpty &&
    appState.chatManager.conversationsCursor != nil &&
    !appState.chatManager.loadingConversations
  }

  @ViewBuilder
  private var paginationView: some View {
    ProgressView("Loading more…")
      .frame(maxWidth: .infinity)
      .padding()
      .listRowSeparator(.hidden)
      .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
      .onAppear {
        Task {
          await appState.chatManager.loadConversations(refresh: false)
        }
      }
  }

  // MARK: - Event Handlers

  private func handleOnAppear() {
    isTabVisible = true
    hasAppearedInSession = true
    appState.chatManager.setChatTabVisible(true)
    resetUnifiedListForCurrentAccountIfNeeded()

    // A root request or conversation link can arrive before this tab mounts.
    consumeNavigationRequests()
    // Bluesky DMs
    Task {
      if appState.chatManager.acceptedConversations.isEmpty && !appState.chatManager.loadingConversations {
        await appState.chatManager.loadConversations(refresh: true, userInitiated: true)
      }
    }
    appState.chatManager.startConversationsPolling()
    coordinator.blueskyConversations = appState.chatManager.acceptedConversations
    coordinator.updateBlueskyLoadState(blueskyLoadSnapshot)

    // MLS
    coordinator.mlsEnabled = mlsChatEnabledForCurrentAccount
    if mlsChatEnabledForCurrentAccount {
      let needsMLSInit = appState.spacesEligibility == nil
        || appState.mlsCoordinator == nil
        || (appState.spacesEligibility?.eligible == true
          && !ExperimentalSettings.shared.hasRecordedMLSEnrollment(for: appState.userDID))

      if needsMLSInit && appState.mlsCoordinator == nil {
        Task {
          await initializeMLSAndSurfaceError()
        }
      } else {
        Task {
          await loadMLSConversations()
        }
        if needsMLSInit {
          Task {
            await initializeMLSAndSurfaceError()
          }
        }
      }
      startMLSPolling()
    }
    publishOpenConversation()
  }

  private func handleOnDisappear() {
    isTabVisible = false
    appState.chatManager.setChatTabVisible(false)
    publishOpenConversation()
    stopMLSPolling()
  }

  /// Tells ChatManager which Bluesky conversation this tab shows. Its polling follows this
  /// selection rather than ConversationView's appearance, which a split view can report out
  /// of order. MLS conversations poll through their own detail view.
  private func publishOpenConversation() {
    appState.chatManager.setChatTabConversation(
      Self.shownConversation(
        selection: selectedConvoId,
        isTabVisible: isTabVisible,
        hasPushedDestination: !chatNavigationPath.wrappedValue.isEmpty,
        isMLS: { isMLSConversation($0) }
      )
    )
  }

  /// The selected Bluesky conversation while it is on screen: the tab is visible and no
  /// destination (a profile, a post) is pushed over it. A pushed ConversationView polls as
  /// its own view appears and disappears.
  static func shownConversation(
    selection: String?, isTabVisible: Bool, hasPushedDestination: Bool, isMLS: (String) -> Bool
  ) -> String? {
    guard isTabVisible, !hasPushedDestination, let selection, !isMLS(selection) else { return nil }
    return selection
  }

  @MainActor
  private func resetUnifiedListForCurrentAccountIfNeeded() {
    if mlsController.resetForAccountIfNeeded(appState: appState, coordinator: coordinator) {
      selectedConvoId = nil
      searchText = ""
    }
  }

  private func handleAccountContextChanged() {
    stopMLSPolling()
    Task { @MainActor in
      resetUnifiedListForCurrentAccountIfNeeded()
      if let convoId = selectedConvoId {
        if !coordinator.conversations.contains(where: { $0.id == convoId }) {
          selectedConvoId = nil
          chatNavigationPath.wrappedValue = NavigationPath()
        }
      }
      // Hidden tabs reload in `handleOnAppear()` when selected; don't fetch or
      // start an orphaned MLS polling loop while Messages isn't on screen.
      guard isTabVisible else { return }
      await appState.chatManager.loadConversations(refresh: true)
      guard isTabVisible else { return }
      if mlsChatEnabledForCurrentAccount {
        await loadMLSConversations()
        guard isTabVisible else { return }
        startMLSPolling()
      }
    }
  }

  private func handleScenePhaseChange(from oldPhase: ScenePhase, to newPhase: ScenePhase) {
    // Only react when transitioning into the active phase while Messages is on screen;
    // hidden tabs reconcile in `handleOnAppear()` when opened.
    guard newPhase == .active, oldPhase != .active else { return }
    guard isTabVisible, mlsChatEnabledForCurrentAccount else { return }
    Task {
      // The notification extension can update the local projection while the app is backgrounded.
      // AppState owns foreground network reconciliation for the account.
      await loadMLSConversations()
    }
  }

  private func handleConversationChange(oldValue: String?, newValue: String?) {
    if oldValue != newValue && newValue != nil {
      chatNavigationPath.wrappedValue = NavigationPath()
    }
  }

  private func consumeNavigationRequests() {
    let navigation = sceneContext.navigationManager
    if navigation.consumeChatRootRequest() {
      returnToConversationList()
    }
    // Consume even an already-selected ID so a later appearance cannot replay it.
    if let convoId = navigation.consumeTargetConversation() {
      showConversation(convoId)
    }
    if let convoId = navigation.consumeTargetMLSConversation() {
      showConversation(convoId)
    }
  }

  private func showConversation(_ convoId: String) {
    selectedConvoId = convoId
    if shouldUseSplitView {
      preferredCompactColumn = .detail
    }
  }

  /// Routes by the coordinator's merged list once the row is present, and by id
  /// shape for deep links that arrive before the lists load.
  private func isMLSConversation(_ convoId: String) -> Bool {
    if MLSDirectDraftRoute.recipientDID(fromSelectionID: convoId) != nil { return true }
    if let item = coordinator.conversations.first(where: { $0.id == convoId }) {
      return item.isMLS
    }
    return UnifiedConversation.idLooksLikeMLSConversation(convoId)
  }

  private func returnToConversationList() {
    selectedConvoId = nil
    sceneContext.navigationManager.targetConversationId = nil
    sceneContext.navigationManager.targetMLSConversationId = nil
    chatNavigationPath.wrappedValue = NavigationPath()
    if shouldUseSplitView {
      columnVisibility = .doubleColumn
      preferredCompactColumn = .sidebar
    }
  }

  private func handleErrorStateChange(oldError: ChatManager.ChatError?, newError: ChatManager.ChatError?) {
    if let error = newError, !isShowingErrorAlert {
      let errorMessage = error.localizedDescription
      if lastErrorMessage != errorMessage {
        lastErrorMessage = errorMessage
        isShowingErrorAlert = true
      }
    } else if newError == nil {
      isShowingErrorAlert = false
      lastErrorMessage = nil
    }
  }

  private func createErrorAlert() -> Alert {
    let messageView: Text = if let lastErrorMessage {
      Text(lastErrorMessage)
    } else {
      Text("Something went wrong. Try again.")
    }
    return Alert(
      title: Text("Messages"),
      message: messageView,
      dismissButton: .default(Text("OK")) {
        appState.chatManager.errorState = nil
        lastErrorMessage = nil
      }
    )
  }

  private func startConversation(with profile: ChatBskyActorDefs.ProfileViewBasic) {
    let targetDID = profile.did.didString()
    let viewerDID = appState.userDID
    let recipient = NewConversationRecipient(
      did: targetDID,
      handle: profile.handle.description,
      displayName: profile.displayName,
      avatarURL: profile.finalAvatarURL()
    )
    Task { @MainActor in
      logger.debug("Routing inbox search tap for user: \(profile.handle.description)")
      let existingBluesky = await appState.chatManager.existingProfileConversation(
        with: targetDID,
        expectedViewerDID: viewerDID
      )
      let existingEncrypted = await ExistingConversationFinder.encryptedDirect(
        with: targetDID,
        appState: appState
      )
      guard appState.userDID == viewerDID else { return }

      let destination = ChatEntryRouter.destination(
        for: recipient,
        bluesky: ExistingConversationFinder.blueskyDirect(existingBluesky),
        encrypted: existingEncrypted
      )
      searchText = ""
      switch destination {
      case .bluesky(let convoID):
        showConversation(convoID)
      case .encrypted(let convoID):
        ExistingConversationFinder.revealIfHidden(convoID, accountDID: viewerDID)
        showConversation(convoID)
      case .newConversation(let newRecipient):
        MLSDirectDraftRoute.rememberRecipient(newRecipient, accountDID: viewerDID)
        showConversation(MLSDirectDraftRoute.selectionID(recipientDID: newRecipient.did))
      }
    }
  }

  // MARK: - Spaces Notice Dismissal

  private func spacesNoticeKey(for eligibility: SpacesEligibilityStatus) -> String {
    let reason: String
    switch eligibility.reason {
    case .pdsDoesNotSupportSpaces: reason = "unsupportedPDS"
    case .missingOAuthScopes: reason = "missingScopes"
    case .available: reason = "available"
    }
    return "mls.spacesNoticeDismissed.\(appState.userDID.lowercased()).\(reason)"
  }

  private func isSpacesNoticeDismissed(for eligibility: SpacesEligibilityStatus) -> Bool {
    let key = spacesNoticeKey(for: eligibility)
    return dismissedSpacesNoticeKey == key || UserDefaults.standard.bool(forKey: key)
  }

  private func dismissSpacesNotice(for eligibility: SpacesEligibilityStatus) {
    let key = spacesNoticeKey(for: eligibility)
    dismissedSpacesNoticeKey = key
    UserDefaults.standard.set(true, forKey: key)
  }

  private func openMLSConversationInfo(_ convoID: String) {
    showConversation(convoID)
    MLSUnifiedListController.requestOpenConversationInfo(convoID)
  }

  private func markMLSConversationAsRead(_ conversation: MLSConversationModel) {
    Task {
      if let errorMessage = await mlsController.markAsRead(
        conversation,
        appState: appState,
        coordinator: coordinator
      ) {
        mlsConversationPrompt = .status(
          title: String(
            localized: "Couldn’t Mark as Read",
            comment: "Alert title when marking an encrypted chat as read fails"
          ),
          message: errorMessage
        )
      }
    }
  }

  // MARK: - MLS Data Loading

  @MainActor
  private func reloadAllConversations() async {
    async let bsky: Void = appState.chatManager.loadConversations(refresh: true, userInitiated: true)
    async let mls: Void = {
      if mlsChatEnabledForCurrentAccount {
        await retryMLSConversations()
      }
    }()
    _ = await (bsky, mls)
    coordinator.blueskyConversations = appState.chatManager.acceptedConversations
    coordinator.updateBlueskyLoadState(blueskyLoadSnapshot)
  }

  @MainActor
  private func retryMLSConversations() async {
    guard mlsChatEnabledForCurrentAccount else { return }
    if appState.mlsCoordinator == nil {
      _ = await mlsController.initializeMLS(appState: appState, coordinator: coordinator)
    } else {
      await appState.reloadMLSConversations()
      await loadMLSConversations()
    }
  }

  @MainActor
  private func initializeMLSAndSurfaceError() async {
    if let errorMessage = await mlsController.initializeMLS(
      appState: appState,
      coordinator: coordinator
    ) {
      mlsConversationPrompt = .status(
        title: String(
          localized: "Encrypted Chat",
          comment: "Alert title when encrypted chat setup fails"
        ),
        message: errorMessage
      )
    }
  }

  @MainActor
  private func loadMLSConversations() async {
    await mlsController.loadConversations(appState: appState, coordinator: coordinator)
  }

  // MARK: - MLS Polling & Actions

  private func startMLSPolling() {
    mlsController.startPolling(appState: appState, coordinator: coordinator)
  }

  private func stopMLSPolling() {
    mlsController.stopPolling()
  }

  private func deleteMLSConversationForMe(_ conversation: MLSConversationModel, targetDID: String) {
    let deleted = mlsController.deleteForMe(
      conversation,
      targetDID: targetDID,
      appState: appState,
      coordinator: coordinator
    )
    if deleted, selectedConvoId == conversation.conversationID {
      selectedConvoId = nil
    }
  }

  private func leaveMLSConversation(_ conversation: MLSConversationModel) {
    Task {
      let result = await mlsController.leave(
        conversation,
        appState: appState,
        coordinator: coordinator
      )
      if result.succeeded {
        if selectedConvoId == conversation.conversationID {
          selectedConvoId = nil
        }
      } else if let errorMessage = result.errorMessage {
        mlsConversationPrompt = .status(
          title: String(
            localized: "Couldn’t Leave Conversation",
            comment: "Alert title when leaving an encrypted conversation fails"
          ),
          message: errorMessage
        )
      }
    }
  }

  private func toggleMLSMute(_ conversation: MLSConversationModel) {
    mlsController.toggleMute(conversation, appState: appState, coordinator: coordinator)
  }
}

// MARK: - Supporting Views

private struct ConditionalSwipeActions: ViewModifier {
  let conversation: ChatBskyConvoDefs.ConvoView
  let enabled: Bool
  @Environment(AppState.self) private var appState
  @State private var showingOwnerLeaveAlert = false
  @State private var showingLeaveAlert = false

  func body(content: Content) -> some View {
    if enabled {
      content
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
          Button(role: .destructive) {
            // Group owners can't leave until the group is locked
            // (`OwnerCannotLeave`) — confirm the lock-then-leave path instead.
            if conversation.isOwnedGroupConversation(currentUserDID: appState.userDID) {
              showingOwnerLeaveAlert = true
            } else {
              showingLeaveAlert = true
            }
          } label: {
            Label("Leave", systemImage: "rectangle.portrait.and.arrow.right")
          }

          Button {
            if conversation.muted {
              Task { await appState.chatManager.unmuteConversation(convoId: conversation.id) }
            } else {
              Task { await appState.chatManager.muteConversation(convoId: conversation.id) }
            }
          } label: {
            if conversation.muted {
              Label("Unmute", systemImage: "bell")
            } else {
              Label("Mute", systemImage: "bell.slash")
            }
          }
          .tint(conversation.muted ? Color.accentColor : .orange)
        }
        .alert("Leave Conversation?", isPresented: $showingLeaveAlert) {
          Button("Cancel", role: .cancel) { }
          Button("Leave", role: .destructive) {
            Task { await appState.chatManager.leaveConversation(convoId: conversation.id) }
          }
        } message: {
          Text("The conversation will be removed from your list. Your messages will be deleted for you, but not for the other participants.")
        }
        .alert("Lock & Leave Group", isPresented: $showingOwnerLeaveAlert) {
          Button("Cancel", role: .cancel) { }
          Button("Lock & Leave", role: .destructive) {
            Task { await appState.chatManager.lockAndLeaveConversation(convoId: conversation.id) }
          }
        } message: {
          Text("As the owner, you must lock this group before leaving. Your messages will be deleted for you, but not for the other participants.")
        }
    } else {
      content
    }
  }
}

#endif

#if os(iOS)
#Preview("ChatTabView") {
  ChatTabView()
    .previewWithAuthenticatedState()
}
#endif
