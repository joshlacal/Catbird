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

  @State private var session = ChatTabSessionController()
  /// A first message's new conversation, held while a destination (such as the person's
  /// profile) is pushed over its draft screen, so finishing the send doesn't pop it.
  @State private var pendingDraftHandoff: (selection: String, conversation: String)?
  @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
  @State private var preferredCompactColumn: NavigationSplitViewColumn = .sidebar
  @State private var showingNewMessageSheet = false
  @State private var hasAppearedInSession = false
  fileprivate let logger = Logger(subsystem: "blue.catbird", category: "ChatUI")
  @State private var mlsConversationPrompt: MLSConversationPrompt?
  @State private var deviceApproval = DeviceApprovalModel()

  private var coordinator: UnifiedChatCoordinator {
    session.coordinator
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

    private var chatNavigationPath: Binding<CatbirdNavigationPath> {
    sceneContext.navigationManager.pathBinding(for: 4)
  }

  private var shouldUseSplitView: Bool {
    horizontalSizeClass == .regular
  }

  // MARK: - Body

  var body: some View {
    chatContainer
      .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
      .onAppear(perform: handleOnAppear)
      .onDisappear(perform: handleOnDisappear)
      .onChange(of: scenePhase) { oldPhase, newPhase in
        if newPhase == .active, oldPhase != .active {
          session.handleSceneBecameActive(appState: appState)
        }
      }
      .onChange(of: session.selectedConvoId) { oldValue, newValue in
        handleConversationChange(oldValue: oldValue, newValue: newValue)
        publishOpenConversation()
        if shouldUseSplitView {
          preferredCompactColumn = newValue != nil ? .detail : .sidebar
        }
      }
      .onChange(of: sceneContext.navigationManager.reselectionCount(for: AppNavigationManager.chatTabIndex)) { _, _ in
        guard session.isTabVisible else { return }
        sceneContext.navigationManager.requestChatRoot()
        consumeNavigationRequests()
      }
    .onChange(of: appState.chatManager.acceptedConversations) { _, newValue in
      guard session.isTabVisible else { return }
      session.syncAcceptedConversations(newValue, appState: appState)
    }
    .onChange(of: appState.userDID) { _, _ in
      session.handleAccountContextChanged(
        appState: appState,
        onSelectionCleared: {
              chatNavigationPath.wrappedValue = CatbirdNavigationPath()
        }
      )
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
      session.handleErrorStateChange(oldError: oldError, newError: newError)
    }
    .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MLSConversationLeft"))) { note in
      session.handleMLSConversationLeftNotification(note)
    }
    .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MLSConversationDeleted"))) { note in
      session.handleMLSConversationDeletedNotification(note, appState: appState)
    }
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
          matchedSourceID: session.isTabVisible ? "compose" : "compose.inactive.chat"
        )
        .nuxNudge(id: .groupChatsAnnouncement)
              .padding(.bottom, Space.xl)
              .padding(.trailing, Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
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
          .navigationDestination(item: $session.selectedConvoId) { convoId in
            conversationDetailContent(for: convoId)
          }
            .modifier(CatbirdRouteDestinationModifier(appState: appState, path: chatNavigationPath))
      }
      .onChange(of: chatNavigationPath.wrappedValue.isEmpty) { _, isEmpty in
        handleDetailPathEmptyChange(isEmpty)
      }
    }
  }

  // MARK: - Unified Sidebar

  @ViewBuilder
    private var unifiedSidebarContent: some View {
      ChatConversationListView(
        session: session,
        deviceApproval: deviceApproval,
        mlsConversationPrompt: $mlsConversationPrompt,
        isSplitActive: shouldUseSplitView,
        onSelectConversation: { convoId in
          showConversation(convoId)
        },
        onNewMessage: {
          showingNewMessageSheet = true
        }
      )
      .searchable(text: $session.searchText, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search")
      .onChange(of: session.searchText) { _, newValue in
        appState.chatManager.searchLocal(searchTerm: newValue, currentUserDID: appState.userDID)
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
          guard session.selectedConvoId == convoId else { return }
          if chatNavigationPath.wrappedValue.isEmpty {
            showConversation(conversationID)
          } else {
            pendingDraftHandoff = (convoId, conversationID)
          }
        }
        .id("\(convoId):\(appState.userDID)")
      } else if session.isMLSConversation(convoId) {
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
        Group {
          if let convoId = session.selectedConvoId {
            conversationDetailContent(for: convoId)
          } else {
            EmptyConversationView()
          }
        }
        // Registered inside the stack: outside it, SwiftUI finds no destination for a pushed
        // post, profile or hashtag and the tap does nothing.
        .modifier(CatbirdRouteDestinationModifier(appState: appState, path: chatNavigationPath))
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
        if session.selectedConvoId == handoff.selection {
          showConversation(handoff.conversation)
        }
      }
    }

    /// The floating New Message button only shows over the bare list; split
    /// layouts use the sidebar toolbar button so it never covers the composer.
    /// Once mounted after the first Messages visit, keep it resident across tab
    /// switches so Liquid Glass chrome and tab-bar clearance probes aren't rebuilt.
    private var shouldShowChatFAB: Bool {
      guard session.isTabVisible || hasAppearedInSession, !shouldUseSplitView else { return false }
      return session.selectedConvoId == nil && chatNavigationPath.wrappedValue.isEmpty
    }
  }

  // MARK: - Event Handlers

  extension ChatTabView {
    private func handleOnAppear() {
      hasAppearedInSession = true
      session.handleOnAppear(
        appState: appState,
        hasPushedDestination: !chatNavigationPath.wrappedValue.isEmpty,
        onMLSInitError: { errorMessage in
          mlsConversationPrompt = .status(
            title: String(localized: "Encrypted Chat", comment: "Alert title when encrypted chat setup fails"),
            message: errorMessage
          )
        }
      )
      // A root request or conversation link can arrive before this tab mounts.
      consumeNavigationRequests()
    }

    private func handleOnDisappear() {
      session.handleOnDisappear(appState: appState)
    }

    private func publishOpenConversation() {
      session.publishOpenConversation(
        appState: appState,
        hasPushedDestination: !chatNavigationPath.wrappedValue.isEmpty
      )
    }

    /// The selected Bluesky conversation while it is on screen: the tab is visible and no
    /// destination (a profile, a post) is pushed over it. A pushed ConversationView polls as
    /// its own view appears and disappears.
    static func shownConversation(
      selection: String?, isTabVisible: Bool, hasPushedDestination: Bool, isMLS: (String) -> Bool
    ) -> String? {
      ChatTabSessionController.shownConversation(
        selection: selection,
        isTabVisible: isTabVisible,
        hasPushedDestination: hasPushedDestination,
        isMLS: isMLS
      )
    }

    private func handleConversationChange(oldValue: String?, newValue: String?) {
      if oldValue != newValue && newValue != nil {
        chatNavigationPath.wrappedValue = CatbirdNavigationPath()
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
      session.selectedConvoId = convoId
    if shouldUseSplitView {
        preferredCompactColumn = .detail
      }
    }

    private func returnToConversationList() {
      session.selectedConvoId = nil
      sceneContext.navigationManager.targetConversationId = nil
      sceneContext.navigationManager.targetMLSConversationId = nil
      chatNavigationPath.wrappedValue = CatbirdNavigationPath()
      if shouldUseSplitView {
        columnVisibility = .doubleColumn
        preferredCompactColumn = .sidebar
      }
    }
  }

  // MARK: - Extracted Conversation List (Shared by UIKit ChatListHostViewController & ChatTabView)

  struct ChatConversationListView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var theme

    @Bindable var session: ChatTabSessionController
    @Bindable var deviceApproval: DeviceApprovalModel
    @Binding var mlsConversationPrompt: MLSConversationPrompt?
    let isSplitActive: Bool
    let onSelectConversation: (String) -> Void
    let onNewMessage: () -> Void

    private var mlsChatEnabledForCurrentAccount: Bool {
      appState.isMLSRuntimeAllowed
    }

    private var coordinator: UnifiedChatCoordinator {
      session.coordinator
    }

    var body: some View {
      conversationList
        // Keyed on the account, not per row: explicit `.id()` on rows inside a List's
        // ForEach breaks the collection view diff (UICollectionView "invalid number of
        // items in section" crash when an update lands mid-transition).
        .id(appState.userDID)
        .listStyle(.plain)
        // A conversation that moves (new message, send) slides to its new place.
        .catbirdAnimation(Motion.enter, value: coordinator.conversations.map(\.id))
        .scrollContentBackground(.hidden)
        .modifier(DeviceApprovalTracking(model: deviceApproval, isActive: session.isTabVisible))
        .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
        .background(MLSIntroSheetHost(isActive: session.isTabVisible))
        .onChange(of: session.blueskyLoadSnapshot(for: appState)) { _, newValue in
          guard session.isTabVisible else { return }
          coordinator.syncBlueskyLoadState(newValue)
        }
        .refreshable {
          await session.refreshAllConversations(appState: appState)
        }
        .overlay {
          listOverlay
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
        .alert("Messages", isPresented: $session.isShowingErrorAlert) {
          if session.isCustomServerUnauthorizedError {
            Button("Reset to Bluesky") {
              session.dismissErrorAlert(appState: appState)
              Task { @MainActor in
                if await appState.resetServersToBlueskyDefaults() {
                  await session.refreshAllConversations(appState: appState)
                }
              }
            }
            Button("Open Servers Settings") {
              session.dismissErrorAlert(appState: appState)
              sceneContext.presentSettings(.servers)
            }
          }
          Button("OK", role: .cancel) {
            session.dismissErrorAlert(appState: appState)
          }
        } message: {
          if let lastErrorMessage = session.lastErrorMessage {
            Text(lastErrorMessage)
          } else {
            Text("Something went wrong. Try again.")
          }
        }
    }

    @ViewBuilder
    private var conversationList: some View {
      if isSplitActive {
        List(
          selection: Binding(
            get: { session.selectedConvoId },
            set: { newValue in
              if let newValue, newValue != session.selectedConvoId {
                onSelectConversation(newValue)
              }
            }
          )
        ) {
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
    if !session.searchText.isEmpty {
      searchResultsContent
    } else {
      if coordinator.shouldShowLabyrinthBackupBanner {
        Section {
          LabyrinthBackupInlineBanner(
            userDID: appState.userDID,
            onConfiguredOrDismissed: {
              coordinator.isLabyrinthBackupConfiguredOrDismissed = true
            }
          )
          .listRowSeparator(.hidden)
          .listRowInsets(EdgeInsets(top: Space.sm, leading: Space.lg, bottom: Space.sm, trailing: Space.lg))
          .listRowBackground(Color.clear)
        }
      }
      if mlsChatEnabledForCurrentAccount,
         let eligibility = appState.spacesEligibility,
         !eligibility.eligible,
         !session.isSpacesNoticeDismissed(for: eligibility, userDID: appState.userDID) {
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
              session.dismissSpacesNotice(for: eligibility, userDID: appState.userDID)
            }
          )
          .listRowInsets(EdgeInsets(top: Space.sm, leading: Space.md, bottom: Space.sm, trailing: Space.md))
          .listRowSeparator(.hidden)
          .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
        }
      }

        if mlsChatEnabledForCurrentAccount, deviceApproval.hasVisibleBanner {
        Section {
          DeviceApprovalCard(model: deviceApproval)
            .listRowInsets(EdgeInsets(top: Space.sm, leading: Space.md, bottom: Space.sm, trailing: Space.md))
            .listRowSeparator(.hidden)
            .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
        }
      }

      if case .partialFailure(let message) = coordinator.inboxLoadStatus {
        Section {
          CatbirdNotice(
            tone: .warning,
            title: Text(
              "Encrypted Chats Unavailable",
              comment: "Inline banner title when encrypted chats failed to load while Bluesky DMs remain visible"
            ),
            message: Text(verbatim: message),
            actionTitle: Text(
              "Retry",
              comment: "Retry button on inline encrypted chat load failure banner"
            )
          ) {
            Task { await session.refreshAllConversations(appState: appState) }
          }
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

        if session.shouldShowPagination(for: appState.chatManager) {
          paginationView
        }

        Spacer()
            .frame(height: Space.x5l + Space.x3l)
          .listRowSeparator(.hidden)
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
      }
      .listSectionSeparator(.hidden, edges: .top)
    }
  }

  @ViewBuilder
  private var listOverlay: some View {
    let chatManager = appState.chatManager
    if !session.searchText.isEmpty {
      if chatManager.filteredProfiles.isEmpty
        && session.filteredUnifiedConversations(currentUserDID: appState.userDID).isEmpty
      {
        ContentUnavailableView.search(text: session.searchText)
      }
    } else {
      switch coordinator.inboxLoadStatus {
      case .loading:
        ProgressView()
      case .fullFailure(let message):
        if appState.chatManager.errorState == .customServerUnauthorized
          || CatbirdOAuthScopes.activeServerAuthorizationMismatch()?.chatUnsupported == true
        {
          ErrorStateView(
            error: ChatManager.ChatError.customServerUnauthorized,
            title: String(
              localized: "Couldn’t Load Messages", comment: "Error state title when messages fail to load."),
            style: .overlay,
            retryAction: { Task { await session.refreshAllConversations(appState: appState) } }
          )
        } else {
          ErrorStateView(
            message: message,
            title: String(
              localized: "Couldn’t Load Messages", comment: "Error state title when messages fail to load."),
            systemImage: "wifi.exclamationmark",
            style: .overlay,
            retryAction: { Task { await session.refreshAllConversations(appState: appState) } }
          )
        }
      case .empty:
        CatbirdEmptyState(
          "It’s Quiet in Here",
          message: "Start a chat and it will show up here."
        ) {
          Button("New Message") {
              onNewMessage()
          }
          .buttonStyle(.catbird(.primary, size: .md))
        }
      case .partialFailure, .ready:
        EmptyView()
      }
    }
  }

  @ViewBuilder
  private func selectableConversationRow<Content: View>(
    id: String,
    @ViewBuilder content: () -> Content
  ) -> some View {
      if isSplitActive {
      content()
        .tag(id)
    } else {
      Button {
          onSelectConversation(id)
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
          .tint(convo.isMuted ? theme.accentChrome : theme.semantic(.warning))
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

  @ViewBuilder
  private var searchResultsContent: some View {
    let filteredConversations = session.filteredUnifiedConversations(currentUserDID: appState.userDID)
    if !appState.chatManager.filteredProfiles.isEmpty {
        SettingsSection("Contacts") {
        ForEach(appState.chatManager.filteredProfiles, id: \.did) { profileBasic in
          contactRow(for: profileBasic)
        }
      }
    }

    if !filteredConversations.isEmpty {
        SettingsSection("Conversations") {
        ForEach(filteredConversations) { item in
          unifiedRow(for: item)
        }
      }
    }
  }

  @ViewBuilder
  private func contactRow(for profileBasic: ChatBskyActorDefs.ProfileViewBasic) -> some View {
    let isDisabled = session.isContactChatDisabled(profileBasic)
    Button {
      startConversation(with: profileBasic)
    } label: {
      HStack {
          ChatProfileAvatarView(profile: profileBasic, size: AvatarSize.md)
        VStack(alignment: .leading) {
          Text(profileBasic.chatDisplayName)
              .appFont(AppTextRole.headline)
              .foregroundStyle(theme.text(.primary))
          Text(verbatim: "@\(profileBasic.handle.description)")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
          if isDisabled {
            Text("Can’t be messaged")
                .appFont(AppTextRole.caption)
                .foregroundStyle(theme.text(.secondary))
          }
        }
      }
      .padding(.vertical, Space.sm)
    }
    .buttonStyle(.plain)
    .disabled(isDisabled)
    .opacity(isDisabled ? 0.5 : 1)
    .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
  }

  @ViewBuilder
  private var paginationView: some View {
    ProgressView("Loading more…")
      .frame(maxWidth: .infinity)
        .padding(Space.lg)
      .listRowSeparator(.hidden)
      .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
      .onAppear {
        Task {
          await appState.chatManager.loadConversations(refresh: false)
        }
      }
  }

  private func startConversation(with profile: ChatBskyActorDefs.ProfileViewBasic) {
    let viewerDID = appState.userDID
    Task { @MainActor in
      let outcome = await session.resolveContactRoute(for: profile, appState: appState)
      switch outcome {
      case .openConversation(let convoID):
          onSelectConversation(convoID)
      case .startNewConversation(let newRecipient):
        MLSDirectDraftRoute.rememberRecipient(newRecipient, accountDID: viewerDID)
          onSelectConversation(MLSDirectDraftRoute.selectionID(recipientDID: newRecipient.did))
      case .blockedDisabled, .ignoredAccountSwitch:
        break
      }
    }
  }

  private func openMLSConversationInfo(_ convoID: String) {
      onSelectConversation(convoID)
    NotificationCenter.default.post(
      name: Notification.Name("MLSOpenConversationInfo"),
      object: convoID
    )
  }

  private func markMLSConversationAsRead(_ conversation: MLSConversationModel) {
    Task {
      if let errorMessage = await session.markMLSConversationAsRead(conversation, appState: appState) {
        mlsConversationPrompt = .status(
          title: String(
            localized: "Couldn’t Mark as Read",
            comment: "Alert title when marking an encrypted conversation as read fails"
          ),
          message: errorMessage
        )
      }
    }
  }

  private func deleteMLSConversationForMe(_ conversation: MLSConversationModel, targetDID: String) {
    session.deleteMLSConversationForMe(conversation, targetDID: targetDID, appState: appState)
  }

  private func leaveMLSConversation(_ conversation: MLSConversationModel) {
    Task {
      let outcome = await session.leaveMLSConversation(conversation, appState: appState)
      if case .failed(let errorMessage) = outcome {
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
    session.toggleMLSMute(conversation, appState: appState)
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
