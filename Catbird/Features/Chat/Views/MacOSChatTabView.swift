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
  @State private var mlsController = MLSUnifiedListController()
  @State private var showingNewMessageSheet = false
  @State private var isShowingErrorAlert = false
  @State private var lastErrorMessage: String?

  private let logger = Logger(subsystem: "blue.catbird", category: "MacOSChatTab")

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
        },
        onRetryMLS: {
          Task { await retryMLSConversations() }
        },
        onPresentError: { message in
          presentErrorAlert(message)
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
      guard mlsController.accountDID == appState.userDID else { return }
      coordinator.blueskyConversations = newValue
    }
    .onChange(of: blueskyLoadSnapshot) { _, newValue in
      coordinator.updateBlueskyLoadState(newValue)
    }
    .onChange(of: appState.userDID) { _, _ in
      handleAccountContextChanged()
    }
    .onChange(of: sceneContext.navigationManager.targetConversationId) { _, newValue in
      guard let convoId = newValue else { return }
      if convoId != selectedConvoId { selectedConvoId = convoId }
      sceneContext.navigationManager.targetConversationId = nil
    }
    .onChange(of: sceneContext.navigationManager.targetMLSConversationId) { _, newValue in
      guard let requestedID = newValue else { return }
      Task { @MainActor in
        guard let canonicalID = await canonicalMLSRoute(for: requestedID) else {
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
      guard let convoID = note.object as? String else { return }
      if let noteDID = note.userInfo?["userDID"] as? String, noteDID != appState.userDID {
        return
      }
      mlsController.removeConversationLocally(convoID, coordinator: coordinator)
      if convoID == selectedConvoId {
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
      _ = await mlsController.initializeMLS(
        appState: appState,
        coordinator: coordinator,
        onCanonicalIDsResolved: reconcileSelectedMLSConversation(against:)
      )
    } else {
      await appState.reloadMLSConversations()
      await loadMLSConversations()
    }
  }

  private func handleOnAppear() {
    resetUnifiedListForCurrentAccountIfNeeded()

    // Bluesky DMs
    Task {
      if appState.chatManager.acceptedConversations.isEmpty && !appState.chatManager.loadingConversations {
        await appState.chatManager.loadConversations(refresh: true)
      }
    }
    appState.chatManager.startConversationsPolling()
    coordinator.blueskyConversations = appState.chatManager.acceptedConversations
    coordinator.updateBlueskyLoadState(blueskyLoadSnapshot)

    if let convoId = sceneContext.navigationManager.targetConversationId {
      selectedConvoId = convoId
      sceneContext.navigationManager.targetConversationId = nil
    }

    // MLS
    coordinator.mlsEnabled = mlsChatEnabledForCurrentAccount
    if mlsChatEnabledForCurrentAccount {
      let needsMLSInit = appState.spacesEligibility == nil
        || appState.mlsCoordinator == nil
        || (appState.spacesEligibility?.eligible == true
          && !ExperimentalSettings.shared.hasRecordedMLSEnrollment(for: appState.userDID))

      if needsMLSInit && appState.mlsCoordinator == nil {
        Task { await initializeMLSAndSurfaceError() }
      } else {
        Task { await loadMLSConversations() }
        if needsMLSInit {
          Task { await initializeMLSAndSurfaceError() }
        }
      }
      startMLSPolling()
    }

    if let requestedID = sceneContext.navigationManager.targetMLSConversationId {
      Task { @MainActor in
        guard let canonicalID = await canonicalMLSRoute(for: requestedID) else {
          sceneContext.navigationManager.targetMLSConversationId = nil
          return
        }
        selectedConvoId = canonicalID
        sceneContext.navigationManager.targetMLSConversationId = nil
      }
    }
  }

  private func handleOnDisappear() {
    stopMLSPolling()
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
      await appState.chatManager.loadConversations(refresh: true)
      if mlsChatEnabledForCurrentAccount {
        await appState.reloadMLSConversations()
        await loadMLSConversations()
        startMLSPolling()
      }
    }
  }

  private func handleErrorStateChange(oldError: ChatManager.ChatError?, newError: ChatManager.ChatError?) {
    if let error = newError, !isShowingErrorAlert {
      let errorMessage = error.localizedDescription
      if lastErrorMessage != errorMessage {
        presentErrorAlert(errorMessage)
      }
    } else if newError == nil {
      isShowingErrorAlert = false
      lastErrorMessage = nil
    }
  }

  private func presentErrorAlert(_ message: String) {
    lastErrorMessage = message
    isShowingErrorAlert = true
  }

  // MARK: - MLS Data Loading

  @MainActor
  private func initializeMLSAndSurfaceError() async {
    if let errorMessage = await mlsController.initializeMLS(
      appState: appState,
      coordinator: coordinator,
      onCanonicalIDsResolved: reconcileSelectedMLSConversation(against:)
    ) {
      presentErrorAlert(errorMessage)
    }
  }

  @MainActor
  private func loadMLSConversations() async {
    await mlsController.loadConversations(
      appState: appState,
      coordinator: coordinator,
      onCanonicalIDsResolved: reconcileSelectedMLSConversation(against:)
    )
  }

  @MainActor
  private func reconcileSelectedMLSConversation(against canonicalIDs: Set<String>) {
    // Only deselect if the active selection is an MLS conversation that no longer
    // exists; never clear an active Bluesky DM during an MLS refresh/poll.
    if let selectedConvoId,
       !coordinator.blueskyConversations.contains(where: { $0.id == selectedConvoId }),
       UnifiedConversation.idLooksLikeMLSConversation(selectedConvoId),
       !canonicalIDs.contains(selectedConvoId) {
      self.selectedConvoId = nil
    }
  }

  @MainActor
  private func canonicalMLSRoute(for requestedID: String) async -> String? {
    if MLSConversationIdentityBoundary.isCanonicalStableID(requestedID) {
      return requestedID
    }
    guard let mlsCoordinator = await appState.getOrOpenMLSCoordinator(),
          let rows = try? await mlsCoordinator.listConversations(limit: 100) else {
      return nil
    }
    let records = rows.map {
      MLSConversationIdentityBoundary.Record(
        conversationID: $0.conversationId,
        groupID: $0.groupId.hexEncodedString()
      )
    }
    return try? MLSConversationIdentityBoundary.resolve(requestedID, in: records)
  }

  // MARK: - MLS Polling

  private func startMLSPolling() {
    mlsController.startPolling(
      appState: appState,
      coordinator: coordinator,
      reloadNetworkOnTimer: true,
      onCanonicalIDsResolved: reconcileSelectedMLSConversation(against:)
    )
  }

  private func stopMLSPolling() {
    mlsController.stopPolling()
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
