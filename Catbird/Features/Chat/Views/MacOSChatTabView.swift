#if os(macOS)
  import CatbirdMLSCore
  import OSLog
  import Petrel
  import PetrelCatbird
  import SwiftUI

  // MARK: - macOS Chat Content View

  /// Full-featured macOS chat view that merges Bluesky DMs and MLS encrypted
  /// conversations into a clean two-pane HSplitView inside the main detail area
  /// (avoiding nested NavigationSplitView chrome conflicts).
  struct MacOSChatContentView: View {
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var theme
    #if DEBUG
      @Environment(\.isPreviewMode) private var isPreviewMode
    #endif

    var onExternalNewConversation: (() -> Void)?

    @State private var session = ChatTabSessionController()
    @State private var pendingInspectorConvoId: String?
    @State private var showingNewMessageSheet = false
    @State private var showingWorkspaceCreateJoinSheet = false
    @State private var settingsWorkspace: WorkspaceSettingsTarget?

    private let logger = Logger(subsystem: "blue.catbird", category: "MacOSChatTab")

    private var macOSBehavior: ChatTabSessionBehavior {
      ChatTabSessionBehavior(
        userInitiatedBlueskyLoad: false,
        reloadBeforeMLSFallbackPoll: true,
        reloadMLSOnAccountChange: true,
        clearStaleMLSSelection: true
      )
    }

    var body: some View {
      Group {
        if case .memberSignInRequired = appState.workspaceStore.sessionResolution {
          WorkspaceMemberSignInPromptView(
            resolution: appState.workspaceStore.sessionResolution,
            onSignInAsMember: { sceneContext.presentAccountSwitcher() },
            onSwitchAccount: { sceneContext.presentAccountSwitcher() }
          )
        } else {
          HStack(spacing: 0) {
            WorkspaceRailView(
              store: appState.workspaceStore,
              directMessagesUnreadCount: appState.workspaceStore.directMessagesUnread(
                ofTotal: appState.totalMessagesUnreadCount),
              onSelectDirectMessages: {
                appState.workspaceStore.selection = .directMessages
              },
              onSelectWorkspace: { groupDID in
                appState.workspaceStore.selection = .workspace(groupDID)
              },
              onPresentCreateJoinSheet: {
                showingWorkspaceCreateJoinSheet = true
              }
            )

            CatbirdHairline(axis: .vertical)

            HSplitView {
              columnTwoSidebar
                .frame(minWidth: 260, idealWidth: 300, maxWidth: 380)

              MacOSChatDetailRouter(
                coordinator: session.coordinator,
                selectedConvoId: session.selectedConvoId,
                selectedTab: .constant(4),
                pendingInspectorConvoId: $pendingInspectorConvoId
              )
              .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
            }
          }
        }
      }
      .background(theme.surface(.canvas))
      .navigationSubtitle(selectedConversationSubtitle)
      .background {
        #if DEBUG
          if !isPreviewMode {
            MLSIntroSheetHost()
          }
        #else
          MLSIntroSheetHost()
        #endif
      }
      .onAppear(perform: handleOnAppear)
      .onDisappear {
        session.handleOnDisappear(appState: appState)
      }
      .modifier(
        MacOSRefreshAction(includeRefreshable: false) {
          await session.refreshAllConversations(appState: appState, clearStaleSelection: true)
        }
      )
      .onChange(of: session.selectedConvoId) { _, newValue in
        if let convoID = newValue {
          session.clearManualUnread(conversationID: convoID, appState: appState)
        }
        session.publishOpenConversation(appState: appState)
      }
      .onChange(of: appState.chatManager.acceptedConversations) { _, newValue in
        session.syncAcceptedConversations(newValue, appState: appState) {
          pendingInspectorConvoId = nil
        }
      }
      .onChange(of: session.blueskyLoadSnapshot(for: appState)) { _, newValue in
        session.coordinator.syncBlueskyLoadState(newValue)
      }
      .onChange(of: appState.userDID) { _, _ in
        session.bindScene(id: sceneContext.sceneID)
        syncWorkspacesContext()
        session.handleAccountContextChanged(
          appState: appState,
          behavior: macOSBehavior,
          onAccountReset: {
            pendingInspectorConvoId = nil
          }
        )
      }
      .onChange(of: sceneContext.navigationManager.targetConversationId) { _, newValue in
        guard let convoId = newValue else { return }
        if convoId != session.selectedConvoId { session.selectedConvoId = convoId }
        sceneContext.navigationManager.targetConversationId = nil
      }
      .onChange(of: sceneContext.navigationManager.targetMLSConversationId) { _, newValue in
        guard let requestedID = newValue else { return }
        let expectedUserDID = appState.userDID
        Task { @MainActor in
          guard let canonicalID = await session.canonicalMLSRoute(for: requestedID, appState: appState) else {
            logger.warning("Refusing unresolved macOS MLS route")
            sceneContext.navigationManager.targetMLSConversationId = nil
            return
          }
          guard appState.userDID == expectedUserDID else { return }
          if canonicalID != session.selectedConvoId {
            session.selectedConvoId = canonicalID
          }
          sceneContext.navigationManager.targetMLSConversationId = nil
        }
      }
      .onChange(of: appState.chatManager.errorState) { oldError, newError in
        session.handleErrorStateChange(oldError: oldError, newError: newError)
      }
      .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MLSConversationLeft"))) { note in
        session.handleMLSConversationLeftNotification(note, appState: appState)
      }
      .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MLSConversationDeleted"))) { note in
        session.handleMLSConversationDeletedNotification(note, appState: appState)
      }
      .onReceive(NotificationCenter.default.publisher(for: ChatInboxTriageStore.didChangeNotification)) { note in
        session.handleTriageNotification(note, userDID: appState.userDID)
      }
      .alert("Chat Error", isPresented: $session.isShowingErrorAlert) {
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
            sceneContext.navigationManager.settingsPresenter?(.servers)
          }
        }
        Button("OK", role: .cancel) {
          session.dismissErrorAlert(appState: appState)
        }
      } message: {
        Text(
          session.lastErrorMessage
            ?? String(localized: "An unknown error occurred", comment: "Fallback chat error alert message.")
        )
      }
      .onKeyPress(.escape) {
        if session.selectedConvoId != nil {
          session.selectedConvoId = nil
          return .handled
        }
        return .ignored
      }
      .sheet(isPresented: $showingNewMessageSheet) {
        PlatformAgeProtectedContent(operation: .directMessaging) {
          NewConversationView()
        }
        .frame(minWidth: 460, minHeight: 500)
      }
      .sheet(isPresented: $showingWorkspaceCreateJoinSheet) {
        WorkspaceCreateJoinSheet(store: appState.workspaceStore)
          .environment(appState)
          .frame(minWidth: 480, minHeight: 560)
      }
      .sheet(item: $settingsWorkspace) { target in
        WorkspaceSettingsView(store: appState.workspaceStore, workspace: target.workspace)
          .environment(appState)
          .frame(minWidth: 480, minHeight: 560)
      }
    }
  }

  extension MacOSChatContentView {
    @ViewBuilder
    fileprivate var columnTwoSidebar: some View {
      switch appState.workspaceStore.selection {
      case .directMessages:
        MacOSChatSidebar(
          session: session,
          onNewConversation: {
            if let onExternalNewConversation {
              onExternalNewConversation()
            } else {
              showingNewMessageSheet = true
            }
          },
          onRefresh: {
            Task {
              await session.refreshAllConversations(appState: appState, clearStaleSelection: true)
            }
          },
          onOpenMLSConversationInfo: { convoID in
            session.selectedConvoId = convoID
            pendingInspectorConvoId = convoID
          },
          onMLSError: { message in
            session.presentError(message)
          }
        )
      case .workspace:
        WorkspaceChannelSidebarView(
          store: appState.workspaceStore,
          selectedConversationID: session.selectedConvoId,
          onSelectChannel: { workspace, channel in
            Task { @MainActor in
              let joined = await appState.workspaceStore.joinChannelIfNeeded(
                appState: appState,
                workspace: workspace,
                channel: channel
              )
              if joined {
                session.selectedConvoId = channel.conversationId
              }
            }
          },
          onOpenWorkspaceSettings: { workspace in
            settingsWorkspace = WorkspaceSettingsTarget(workspace: workspace)
          },
          onEnableActingGroupChannels: { group in
            Task { @MainActor in
              _ = await appState.workspaceStore.enableChannels(appState: appState, for: group)
            }
          }
        )
      }
    }

    fileprivate func syncWorkspacesContext() {
      let resolution = appState.workspaceSessionIdentityResolution()
      appState.workspaceStore.syncAccountContext(
        accountDID: appState.userDID,
        resolution: resolution
      )
      Task { @MainActor in
        _ = await appState.workspaceStore.refreshIfPermitted(appState: appState)
      }
    }

    // MARK: - Event Handlers

    fileprivate func handleOnAppear() {
      session.bindScene(id: sceneContext.sceneID)
      syncWorkspacesContext()
      session.handleOnAppear(
        appState: appState,
        behavior: macOSBehavior,
        onAccountReset: {
          pendingInspectorConvoId = nil
        }
      )

      if let convoId = sceneContext.navigationManager.targetConversationId {
        session.selectedConvoId = convoId
        sceneContext.navigationManager.targetConversationId = nil
      }

      if let requestedID = sceneContext.navigationManager.targetMLSConversationId {
        let expectedUserDID = appState.userDID
        Task { @MainActor in
          guard let canonicalID = await session.canonicalMLSRoute(for: requestedID, appState: appState) else {
            sceneContext.navigationManager.targetMLSConversationId = nil
            return
          }
          guard appState.userDID == expectedUserDID else { return }
          session.selectedConvoId = canonicalID
          sceneContext.navigationManager.targetMLSConversationId = nil
        }
      }
    }

    // MARK: - Window Subtitle

    fileprivate var selectedConversationSubtitle: String {
      guard let convoId = session.selectedConvoId,
        let item = session.coordinator.conversations.first(where: { $0.id == convoId })
      else {
        return ""
      }
      switch item {
      case .bluesky(let convo):
        let otherMembers = convo.members.filter { $0.did.description != appState.userDID }
        return otherMembers.first?.displayName.macOSNonEmpty ?? otherMembers.first?.handle.description ?? ""
      case .mls(let convo, let participants, _, _, _, _):
        if let title = convo.title.macOSNonEmpty { return title }
        let others = participants.filter { $0.id != appState.userDID }
        return Array(others.prefix(2).map { $0.displayName.macOSNonEmpty ?? $0.handle }).joined(separator: ", ")
      }
    }
  }
#endif
