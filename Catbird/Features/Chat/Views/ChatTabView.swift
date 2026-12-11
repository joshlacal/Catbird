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
  @State private var mlsSummaryCache = MLSConversationSummaryCache()
  @State private var inFlightMLSListTask: Task<Void, Never>?
  @State private var needsTrailingMLSListLoad = false
  @State private var mlsPollingTask: Task<Void, Never>?
  @State private var mlsPollCycleCount: Int = 0
  @State private var coordinatorAccountDID: String?
  @State private var isTabVisible = false
  @State private var hasAppearedInSession = false
  fileprivate let logger = Logger(subsystem: "blue.catbird", category: "ChatUI")
  @State private var mlsConversationPrompt: MLSConversationPrompt?
  @State private var deviceApproval = DeviceApprovalModel()

  /// Per-account MLS chat enabled state
  private var mlsChatEnabledForCurrentAccount: Bool {
    appState.isMLSRuntimeAllowed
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
      guard coordinatorAccountDID == appState.userDID else { return }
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
      mlsSummaryCache.invalidate(conversationID: convoID)
      var updatedState = coordinator.mlsState
      updatedState.conversations.removeAll { $0.conversationID == convoID }
      updatedState.participants.removeValue(forKey: convoID)
      updatedState.unreadCounts.removeValue(forKey: convoID)
      updatedState.lastMessages.removeValue(forKey: convoID)
      updatedState.memberChanges.removeValue(forKey: convoID)
      coordinator.mlsState = updatedState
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
    .refreshable {
      async let bsky: Void = appState.chatManager.loadConversations(refresh: true, userInitiated: true)
      async let mls: Void = {
        await appState.reloadMLSConversations()
        await loadMLSConversations()
      }()
      _ = await (bsky, mls)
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
    let chatManager = appState.chatManager
    if !searchText.isEmpty {
      if chatManager.filteredProfiles.isEmpty && filteredUnifiedConversations.isEmpty {
        ContentUnavailableView.search(text: searchText)
      }
    } else if coordinator.conversations.isEmpty {
      if chatManager.loadingConversations || !chatManager.hasAttemptedConversationsLoad {
        ProgressView()
      } else if chatManager.lastConversationsLoadFailed {
        ContentUnavailableView {
          Label("Couldn’t Load Messages", systemImage: "wifi.exclamationmark")
        } description: {
          Text("Check your connection and try again.")
            .appFont(AppTextRole.body)
        } actions: {
          Button("Try Again") {
            Task { await chatManager.loadConversations(refresh: true, userInitiated: true) }
          }
        }
      } else {
        CatbirdEmptyState(
          "It’s Quiet in Here",
          message: "Start a chat and it will show up here."
        ) {
          Button("New Message") {
            showingNewMessageSheet = true
          }
          .buttonStyle(.catbird(.primary, size: .md))
        }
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
      .padding(.vertical, Space.sm)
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

    // MLS
    coordinator.mlsEnabled = mlsChatEnabledForCurrentAccount
    if mlsChatEnabledForCurrentAccount {
      let needsMLSInit = appState.spacesEligibility == nil
        || appState.mlsCoordinator == nil
        || (appState.spacesEligibility?.eligible == true
          && !ExperimentalSettings.shared.hasRecordedMLSEnrollment(for: appState.userDID))

      Task {
        await loadMLSConversations()
      }
      startMLSPolling()

      if needsMLSInit {
        Task {
          do {
            try await appState.initializeMLS()
          } catch {
            logger.error("MLS init failed from ChatTabView.onAppear: \(error.localizedDescription)")
          }
        }
      }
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
    let currentUserDID = appState.userDID
    guard coordinatorAccountDID != currentUserDID else { return }

    coordinatorAccountDID = currentUserDID
    selectedConvoId = nil
    searchText = ""
    coordinator.reset()
    coordinator.mlsEnabled = mlsChatEnabledForCurrentAccount
    coordinator.blueskyConversations = appState.chatManager.acceptedConversations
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
    NotificationCenter.default.post(
      name: Notification.Name("MLSOpenConversationInfo"),
      object: convoID
    )
  }

  private func markMLSConversationAsRead(_ conversation: MLSConversationModel) {
    let convoID = conversation.conversationID
    let expectedUserDID = appState.userDID
    Task {
      guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else { return }
      do {
        var targetSeq: Int64 = 0
        if let row = try await mlsCoordinator.listConversations(limit: 200)
          .first(where: { $0.conversationId == convoID }) {
          targetSeq = row.lastSeq
        }
        if targetSeq <= 0,
           let latest = try? await mlsCoordinator.listMessages(
             conversationId: convoID,
             beforeSeq: nil,
             limit: 1
           ).first {
          targetSeq = latest.seq
        }
        guard targetSeq > 0 else { return }
        try await mlsCoordinator.markConversationRead(conversationId: convoID, readThroughSeq: targetSeq)
        try await mlsCoordinator.acknowledgeEntriesUpTo(conversationId: convoID, upToSeq: targetSeq)
        _ = try? await mlsCoordinator.advanceReadState(conversationId: convoID, candidateSeq: UInt64(targetSeq))
        await MainActor.run {
          guard appState.userDID == expectedUserDID else { return }
          appState.updateMLSUnreadCount()
        }
        await loadMLSConversations()
      } catch {
        logger.error("Failed to mark MLS conversation read: \(error.localizedDescription)")
      }
    }
  }

  // MARK: - MLS Data Loading

  @MainActor
  private func loadMLSConversations() async {
    if let existingTask = inFlightMLSListTask {
      needsTrailingMLSListLoad = true
      await existingTask.value
      return
    }
    let task = Task { @MainActor in
      repeat {
        needsTrailingMLSListLoad = false
        await performLoadMLSConversations()
      } while needsTrailingMLSListLoad && !Task.isCancelled
    }
    inFlightMLSListTask = task
    await task.value
    inFlightMLSListTask = nil
  }

  @MainActor
  private func performLoadMLSConversations() async {
    resetUnifiedListForCurrentAccountIfNeeded()

    guard mlsChatEnabledForCurrentAccount else {
      coordinator.mlsEnabled = false
      return
    }
    coordinator.mlsEnabled = true

    let userDID = appState.userDID
    guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else {
      var idleState = coordinator.mlsState
      idleState.isLoading = false
      coordinator.mlsState = idleState
      return
    }

    do {
      let rows = try await mlsCoordinator.listConversations(limit: 100)
      let defaults = UserDefaults(suiteName: MLSAppGroupStorage.appGroupIdentifier) ?? .standard
      let deletedForMe = MLSDeletedForMe(accountDID: userDID, defaults: defaults)

      var rawUpdatedAtMsByConvoID: [String: Int64] = [:]
      rawUpdatedAtMsByConvoID.reserveCapacity(rows.count)
      var rawLastSeqByConvoID: [String: Int64] = [:]
      rawLastSeqByConvoID.reserveCapacity(rows.count)

      let loadedConversations: [MLSConversationModel] = rows.compactMap { row in
        rawUpdatedAtMsByConvoID[row.conversationId] = row.updatedAtMs
        rawLastSeqByConvoID[row.conversationId] = row.lastSeq
        let muteKey = "mls.mutedUntil.\(userDID.lowercased()).\(row.conversationId)"
        let mutedSeconds = defaults.double(forKey: muteKey)
        let mutedUntil = mutedSeconds > 0 ? Date(timeIntervalSince1970: mutedSeconds) : nil
        let base = MLSConversationModel(row: row, currentUserDID: userDID)
        return MLSConversationModel(
          conversationID: base.conversationID,
          currentUserDID: base.currentUserDID,
          groupID: base.groupID,
          epoch: base.epoch,
          generation: base.generation,
          sequencerDID: base.sequencerDID,
          spaceURI: base.spaceURI,
          joinMethod: base.joinMethod,
          joinEpoch: base.joinEpoch,
          title: base.title,
          description: base.description,
          createdAt: base.createdAt,
          updatedAt: base.updatedAt,
          lastMessageAt: base.lastMessageAt,
          unreadCount: base.unreadCount,
          mutedUntil: mutedUntil
        )
      }

      let identityRecords = loadedConversations.map {
        MLSConversationIdentityBoundary.Record(
          conversationID: $0.conversationID,
          groupID: $0.groupID.hexEncodedString()
        )
      }
      guard let canonicalRecords = try? MLSConversationIdentityBoundary.canonicalize(identityRecords) else {
        logger.warning("Refusing live MLS conversations with ambiguous identity rows")
        return
      }
      let canonicalIDs = Set(canonicalRecords.map(\.conversationID))

      for conversation in loadedConversations {
        if !canonicalIDs.contains(conversation.conversationID) {
          let reason = !MLSConversationIdentityBoundary.isCanonicalStableID(conversation.conversationID)
            ? "non-canonical conversation ID"
            : "unresolved or ambiguous identity mapping"
          logger.warning("Excluding non-canonical MLS conversation row from live list: conversationID=\(conversation.conversationID, privacy: .public), groupID=\(conversation.groupID.hexEncodedString(), privacy: .public), reason=\(reason, privacy: .public)")
        }
      }

      guard appState.userDID == userDID else { return }
      let acceptedConversations = loadedConversations.filter {
        canonicalIDs.contains($0.conversationID)
      }

      if let lastEvent = mlsCoordinator.lastChangeEvent {
        switch lastEvent {
        case .messagesUpdated(let changedID), .groupMetadataUpdated(let changedID):
          mlsSummaryCache.invalidate(conversationID: changedID)
        default:
          break
        }
      }

      let hydrated = await mlsSummaryCache.hydrate(
        acceptedConversations: acceptedConversations,
        rawUpdatedAtMsByConvoID: rawUpdatedAtMsByConvoID,
        rawLastSeqByConvoID: rawLastSeqByConvoID,
        userDID: userDID,
        deletedForMe: deletedForMe,
        listMessages: { convoID, beforeSeq, limit in
          try await mlsCoordinator.listMessages(conversationId: convoID, beforeSeq: beforeSeq, limit: limit)
        },
        listMembers: { convoID in
          try await mlsCoordinator.listMembers(conversationId: convoID)
        }
      )

      guard coordinatorAccountDID == userDID else {
        logger.debug("Discarding MLS list load for stale account \(userDID)")
        return
      }

      var allDIDs = Set<String>()
      for (_, members) in hydrated.membersByConvoID {
        for member in members { allDIDs.insert(member.did) }
      }
      let cachedProfiles = await appState.mlsProfileEnricher.getCachedProfiles(for: Array(allDIDs))
      // Cached names go stale when someone renames on Bluesky, so refetch old entries too.
      let staleDIDs = await appState.mlsProfileEnricher.didsNeedingRefresh(Array(allDIDs))

      var participants: [String: [MLSParticipantViewModel]] = [:]
      participants.reserveCapacity(hydrated.membersByConvoID.count)
      var needsNetworkEnrichment = !staleDIDs.isEmpty
      for (convoID, members) in hydrated.membersByConvoID {
        participants[convoID] = members.map { member in
          let canonicalDID = MLSProfileEnricher.canonicalDID(member.did)
          let cachedProfile = cachedProfiles[canonicalDID]
          if cachedProfile == nil {
            needsNetworkEnrichment = true
          }
          return MLSParticipantViewModel(
            id: member.did,
            handle: cachedProfile?.handle ?? member.handle ?? member.did.split(separator: ":").last.map(String.init) ?? member.did,
            displayName: cachedProfile?.displayName ?? member.displayName,
            avatarURL: cachedProfile?.avatarURL
          )
        }
      }

      // Single state assignment to avoid flicker
      var newState = MLSConversationListState()
      newState.conversations = hydrated.conversations
      newState.participants = participants
      newState.unreadCounts = hydrated.unreadCounts
      newState.lastMessages = hydrated.lastMessages
      newState.latestActivity = hydrated.latestActivity
      newState.isLoading = false
      coordinator.mlsState = newState

      // Background: enrich any uncached/stale profiles from network
      if needsNetworkEnrichment {
        let membersSnapshot = hydrated.membersByConvoID
        Task {
          await enrichMLSParticipantsFromNetwork(membersByConvoID: membersSnapshot, userDID: userDID)
        }
      }
    } catch {
      logger.error("Failed to load MLS conversations: \(error)")
    }
  }

  private func enrichMLSParticipantsFromNetwork(membersByConvoID: [String: [MLSMemberModel]], userDID: String) async {
    guard coordinatorAccountDID == userDID else { return }

    var allDIDs = Set<String>()
    for (_, members) in membersByConvoID {
      for member in members { allDIDs.insert(member.did) }
    }

    guard let client = appState.atProtoClient else { return }
    let profilesByDID = await appState.mlsProfileEnricher.ensureProfiles(
      for: Array(allDIDs), using: client, currentUserDID: userDID
    )
    guard !profilesByDID.isEmpty else { return }
    guard coordinatorAccountDID == userDID else { return }

    var enrichedParticipants: [String: [MLSParticipantViewModel]] = [:]
    for (convoID, members) in membersByConvoID {
      enrichedParticipants[convoID] = members.map { member in
        let canonicalDID = MLSProfileEnricher.canonicalDID(member.did)
        let profile = profilesByDID[canonicalDID] ?? profilesByDID[member.did]
        return MLSParticipantViewModel(
          id: member.did,
          handle: profile?.handle ?? member.handle ?? member.did.split(separator: ":").last.map(String.init) ?? member.did,
          displayName: profile?.displayName ?? member.displayName,
          avatarURL: profile?.avatarURL
        )
      }
    }

    let existingParticipants = coordinator.mlsState.participants
    let changed = enrichedParticipants.contains { key, val in
      guard let existing = existingParticipants[key] else { return true }
      return existing != val
    }
    if changed {
      var updatedState = coordinator.mlsState
      updatedState.participants = enrichedParticipants
      coordinator.mlsState = updatedState
    }
  }

  // MARK: - MLS Polling & Actions

  private func startMLSPolling() {
    mlsPollingTask?.cancel()
    mlsPollingTask = Task {
      await appState.stateInvalidationBus.withMLSConversationListChanges { changes in
        // Run event-driven refresh and slow fallback poll concurrently
        await withTaskGroup(of: Void.self) { group in
          group.addTask {
            for await _ in changes {
              guard !Task.isCancelled else { break }
              await self.loadMLSConversations()
            }
          }
          group.addTask {
            while !Task.isCancelled {
              try? await Task.sleep(for: .seconds(120))
              guard !Task.isCancelled else { break }
              await self.loadMLSConversations()
            }
          }
        }
      }
    }
  }

  private func stopMLSPolling() {
    mlsPollingTask?.cancel()
    mlsPollingTask = nil
  }

  private func deleteMLSConversationForMe(_ conversation: MLSConversationModel, targetDID: String) {
    let convoID = conversation.conversationID
    guard appState.userDID == targetDID else {
      logger.warning("Account switched before deleteMLSConversationForMe confirmed; dropping mutation")
      return
    }
    MLSDeletedForMe(accountDID: targetDID).hide(convoID)
    Task { await MLSImageCache.shared.purge(for: targetDID) }
    mlsSummaryCache.invalidate(conversationID: convoID)

    var updatedState = coordinator.mlsState
    updatedState.conversations.removeAll { $0.conversationID == convoID }
    updatedState.participants.removeValue(forKey: convoID)
    updatedState.unreadCounts.removeValue(forKey: convoID)
    updatedState.lastMessages.removeValue(forKey: convoID)
    updatedState.memberChanges.removeValue(forKey: convoID)
    coordinator.mlsState = updatedState
    if selectedConvoId == convoID { selectedConvoId = nil }

    NotificationCenter.default.post(
      name: Notification.Name("MLSConversationDeleted"),
      object: convoID,
      userInfo: ["userDID": targetDID]
    )
    appState.updateMLSUnreadCount()
  }

  private func leaveMLSConversation(_ conversation: MLSConversationModel) {
    let convoID = conversation.conversationID
    let expectedUserDID = appState.userDID
    Task {
      guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator() else { return }
      do {
        _ = try await mlsCoordinator.leaveConversation(conversationId: convoID)
        await MLSImageCache.shared.purge(for: mlsCoordinator.accountDid)
        await MainActor.run {
          guard appState.userDID == expectedUserDID else { return }
          var updatedState = coordinator.mlsState
          updatedState.conversations.removeAll { $0.conversationID == convoID }
          updatedState.participants.removeValue(forKey: convoID)
          updatedState.unreadCounts.removeValue(forKey: convoID)
          updatedState.lastMessages.removeValue(forKey: convoID)
          updatedState.memberChanges.removeValue(forKey: convoID)
          coordinator.mlsState = updatedState
          if selectedConvoId == convoID { selectedConvoId = nil }
        }
        if await MainActor.run(body: { appState.userDID == expectedUserDID }) {
          appState.updateMLSUnreadCount()
        }
      } catch {
        logger.error("Failed to leave MLS conversation: \(error.localizedDescription)")
      }
    }
  }

  private func toggleMLSMute(_ conversation: MLSConversationModel) {
    MLSConversationMuteStore.setMuted(
      until: conversation.isMuted ? nil : .distantFuture,
      accountDID: appState.userDID,
      conversationID: conversation.conversationID
    )
    appState.updateMLSUnreadCount()
    Task {
      await loadMLSConversations()
    }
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
#if DEBUG
#Preview("ChatTabView") {
  ChatTabView()
    .previewWithAuthenticatedState()
}
#endif
#endif
