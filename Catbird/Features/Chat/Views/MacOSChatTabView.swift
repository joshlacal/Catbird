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
@available(macOS 13.0, *)
struct MacOSChatContentView: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.isPreviewMode) private var isPreviewMode

  var onExternalNewConversation: (() -> Void)?

  @State private var selectedConvoId: String?
  @State private var searchText = ""
  @State private var coordinator = UnifiedChatCoordinator()
  @State private var mlsController = MLSConversationListController()
  @State private var coordinatorAccountDID: String?
  @State private var showingNewMessageSheet = false
  @State private var isShowingErrorAlert = false
  @State private var lastErrorMessage: String?

  private let logger = Logger(subsystem: "blue.catbird", category: "MacOSChatTab")

  /// Per-account MLS chat enabled state
  private var mlsChatEnabledForCurrentAccount: Bool {
    appState.isMLSRuntimeAllowed
  }

  var body: some View {
    HSplitView {
      MacOSChatSidebar(
        coordinator: coordinator,
        mlsController: mlsController,
        selectedConvoId: $selectedConvoId,
        searchText: $searchText,
        onNewConversation: {
          if let onExternalNewConversation {
            onExternalNewConversation()
          } else {
            showingNewMessageSheet = true
          }
        },
        onRefresh: {
          Task { await refreshAllConversations() }
        }
      )
      .frame(minWidth: 260, idealWidth: 300, maxWidth: 380)

      MacOSChatDetailRouter(
        coordinator: coordinator,
        selectedConvoId: selectedConvoId,
        selectedTab: .constant(4)
      )
      .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
    }
    .background(theme.surface(.canvas))
    .navigationSubtitle(selectedConversationSubtitle)
    .background {
      if !isPreviewMode {
        MLSIntroSheetHost()
      }
    }
    .onAppear(perform: handleOnAppear)
    .onDisappear(perform: handleOnDisappear)
    .onReceive(NotificationCenter.default.publisher(for: .macOSRefreshActiveContent)) { notification in
      guard MacOSRefreshScope.matches(notification, sceneID: sceneContext.sceneID) else { return }
      Task { await refreshAllConversations() }
    }
    .onChange(of: appState.chatManager.acceptedConversations) { _, newValue in
      resetUnifiedListForCurrentAccountIfNeeded()
      guard coordinatorAccountDID == appState.userDID else { return }
      coordinator.blueskyConversations = newValue
    }
    .onChange(of: appState.userDID) { _, _ in
      handleAccountContextChanged()
    }
    .onChange(of: sceneContext.navigationManager.targetConversationId) { _, newValue in
      guard let convoId = newValue else { return }
      if convoId != selectedConvoId { selectedConvoId = convoId }
      sceneContext.navigationManager.targetConversationId = nil
    }
    .onChange(of: mlsController.mlsState) { _, newState in
      coordinator.mlsEnabled = mlsController.mlsEnabled
      coordinator.mlsState = newState
    }
    .onChange(of: mlsController.lastCanonicalIDs) { _, canonicalIDs in
      // Only deselect if the active selection is an MLS conversation that no longer
      // exists; never clear an active Bluesky DM during an MLS refresh/poll.
      guard mlsController.hasLoadedMLSList,
            let selectedConvoId,
            !coordinator.blueskyConversations.contains(where: { $0.id == selectedConvoId }),
            UnifiedConversation.idLooksLikeMLSConversation(selectedConvoId),
            !canonicalIDs.contains(selectedConvoId)
      else { return }
      self.selectedConvoId = nil
    }
    .onChange(of: sceneContext.navigationManager.targetMLSConversationId) { _, newValue in
      guard let requestedID = newValue else { return }
      Task { @MainActor in
        mlsController.attach(to: appState)
        guard let canonicalID = await mlsController.canonicalMLSRoute(for: requestedID) else {
          logger.warning("Refusing unresolved macOS MLS route")
          sceneContext.navigationManager.targetMLSConversationId = nil
          return
        }
        if canonicalID != selectedConvoId {
          selectedConvoId = canonicalID
        }
        sceneContext.navigationManager.targetMLSConversationId = nil
      }
    }
    .onChange(of: appState.chatManager.errorState) { oldError, newError in
      handleErrorStateChange(oldError: oldError, newError: newError)
    }
    .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MLSConversationLeft"))) { note in
      // See ChatTabView's identical handler: MLSConversationDetailView is hosted
      // inline here too, so its own dismiss() after a Chat-Info-sheet leave is a
      // no-op — this is what actually clears the detail pane back to empty.
      if let convoID = note.object as? String, convoID == selectedConvoId {
        selectedConvoId = nil
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MLSConversationDeleted"))) { note in
      if let convoID = mlsController.handleConversationDeletedNotification(note),
         convoID == selectedConvoId {
        selectedConvoId = nil
      }
    }
    .alert("Chat Error", isPresented: $isShowingErrorAlert) {
      Button("OK", role: .cancel) {
        appState.chatManager.errorState = nil
        lastErrorMessage = nil
      }
    } message: {
      Text(lastErrorMessage ?? String(localized: "An unknown error occurred", comment: "Fallback chat error alert message."))
    }
    .onKeyPress(.escape) {
      if selectedConvoId != nil {
        selectedConvoId = nil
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
  }

  // MARK: - Event Handlers

  @MainActor
  private func refreshAllConversations() async {
    mlsController.attach(to: appState)
    await appState.chatManager.loadConversations(refresh: true)
    coordinator.blueskyConversations = appState.chatManager.acceptedConversations
    if mlsChatEnabledForCurrentAccount {
      await appState.reloadMLSConversations()
      await mlsController.loadConversations()
    }
  }

  private func handleOnAppear() {
    mlsController.attach(to: appState)
    resetUnifiedListForCurrentAccountIfNeeded()

    // Bluesky DMs
    Task {
      if appState.chatManager.acceptedConversations.isEmpty && !appState.chatManager.loadingConversations {
        await appState.chatManager.loadConversations(refresh: true)
      }
    }
    appState.chatManager.startConversationsPolling()
    coordinator.blueskyConversations = appState.chatManager.acceptedConversations

    if let convoId = sceneContext.navigationManager.targetConversationId {
      selectedConvoId = convoId
      sceneContext.navigationManager.targetConversationId = nil
    }

    // MLS
    mlsController.onAppear()
    coordinator.mlsEnabled = mlsController.mlsEnabled
    coordinator.mlsState = mlsController.mlsState

    if let requestedID = sceneContext.navigationManager.targetMLSConversationId {
      Task { @MainActor in
        guard let canonicalID = await mlsController.canonicalMLSRoute(for: requestedID) else {
          sceneContext.navigationManager.targetMLSConversationId = nil
          return
        }
        selectedConvoId = canonicalID
        sceneContext.navigationManager.targetMLSConversationId = nil
      }
    }
  }

  private func handleOnDisappear() {
    mlsController.onDisappear()
  }

  @MainActor
  private func resetUnifiedListForCurrentAccountIfNeeded() {
    mlsController.attach(to: appState)
    let currentUserDID = appState.userDID
    guard coordinatorAccountDID != currentUserDID else { return }

    coordinatorAccountDID = currentUserDID
    selectedConvoId = nil
    searchText = ""
    mlsController.resetForCurrentAccountIfNeeded()
    coordinator.reset()
    coordinator.mlsEnabled = mlsController.mlsEnabled
    coordinator.blueskyConversations = appState.chatManager.acceptedConversations
  }

  private func handleAccountContextChanged() {
    mlsController.attach(to: appState)
    mlsController.resetForAccountSwitch()
    Task { @MainActor in
      resetUnifiedListForCurrentAccountIfNeeded()
      await appState.chatManager.loadConversations(refresh: true)
      if mlsChatEnabledForCurrentAccount {
        await appState.reloadMLSConversations()
        await mlsController.loadConversations()
        mlsController.startPolling()
      }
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

  // MARK: - Window Subtitle

  private var selectedConversationSubtitle: String {
    guard let convoId = selectedConvoId,
          let item = coordinator.conversations.first(where: { $0.id == convoId }) else {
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
