import CatbirdMLSCore
import Foundation
import OSLog
import Observation
import Petrel

/// Outcome of routing a contact search tap from the unified chat inbox.
enum ChatContactRouteOutcome: Equatable, Sendable {
  case openConversation(String)
  case startNewConversation(NewConversationRecipient)
  case blockedDisabled
  case ignoredAccountSwitch
}

/// Configuration for platform-specific chat tab appear and account-switch behavior.
struct ChatTabSessionBehavior: Equatable, Sendable {
  var userInitiatedBlueskyLoad: Bool = true
  var reloadBeforeMLSFallbackPoll: Bool = false
  #if os(macOS)
    /// Ask the server for every conversation when the account changes. When false, the list shows
    /// what is stored and full discovery waits for pull to refresh.
    var reloadMLSOnAccountChange: Bool = false
  #endif
  var clearStaleMLSSelection: Bool = false
}

/// Shared `@MainActor @Observable` controller that owns unified chat tab lifecycle,
/// Bluesky/MLS load state synchronization, search filtering, contact `chatDisabled`
/// gating, Spaces notice dismissal, canonical MLS route resolution, and error alerts
/// across iOS and macOS.
@MainActor
@Observable
final class ChatTabSessionController {
  let coordinator: UnifiedChatCoordinator
  let mlsController: MLSUnifiedListController
  let jumpTargetStore: ChatMessageJumpTargetStore
  private(set) var jumpSceneID: UUID
  private(set) var accountSessionGeneration: Int = 0

  var selectedConvoId: String?
  var searchText: String = ""
  var activeFilter: ChatInboxFilter = .all
  var messageSearchResults: [ChatInboxMessageSearchResult] = []
  var isSearchingMessages: Bool = false
  var isTabVisible: Bool = false
  var isShowingErrorAlert: Bool = false
  var lastErrorMessage: String?
  var isCustomServerUnauthorizedError: Bool = false
  var dismissedSpacesNoticeKey: String?
  var blueskyPaginationStoppedOnFailure: Bool = false
  var isLoadingNextBlueskyPage: Bool = false
  @ObservationIgnored var blueskyPaginationTask: Task<Void, Never>?
  @ObservationIgnored var blueskyPaginationFilter: ChatInboxFilter?
  @ObservationIgnored var blueskyPaginationGeneration: UInt64 = 0

  let userDefaults: UserDefaults
  let triageDefaults: UserDefaults
  let logger = Logger(subsystem: "blue.catbird", category: "ChatTabSession")

  init(
    coordinator: UnifiedChatCoordinator? = nil,
    mlsController: MLSUnifiedListController? = nil,
    userDefaults: UserDefaults = .standard,
    triageDefaults: UserDefaults = ChatInboxTriageStore.defaults,
    jumpTargetStore: ChatMessageJumpTargetStore = .shared,
    sceneID: UUID = UUID()
  ) {
    self.coordinator = coordinator ?? UnifiedChatCoordinator()
    self.mlsController = mlsController ?? MLSUnifiedListController()
    self.userDefaults = userDefaults
    self.triageDefaults = triageDefaults
    self.jumpTargetStore = jumpTargetStore
    self.jumpSceneID = sceneID
  }

  func bindScene(id sceneID: UUID) {
    guard jumpSceneID != sceneID else { return }
    jumpTargetStore.discard(sceneID: jumpSceneID)
    jumpSceneID = sceneID
  }

  // MARK: - Snapshots & Filtering

  func blueskyLoadSnapshot(for appState: AppState) -> UnifiedChatCoordinator.BlueskyLoadSnapshot {
    UnifiedChatCoordinator.BlueskyLoadSnapshot(
      isLoading: appState.chatManager.loadingConversations,
      hasAttemptedLoad: appState.chatManager.hasAttemptedConversationsLoad,
      lastLoadFailed: appState.chatManager.lastConversationsLoadFailed
    )
  }

  func syncBlueskyLoadState(from appState: AppState) {
    coordinator.syncBlueskyLoadState(blueskyLoadSnapshot(for: appState))
  }

  func syncAcceptedConversations(
    _ conversations: [ChatBskyConvoDefs.ConvoView],
    appState: AppState,
    onAccountReset: (() -> Void)? = nil
  ) {
    resetUnifiedListForCurrentAccountIfNeeded(appState: appState, onReset: onAccountReset)
    guard mlsController.accountDID == appState.userDID else { return }
    coordinator.blueskyConversations = conversations
  }

  var availableFilters: [ChatInboxFilter] {
    ChatInboxFilter.availableFilters(mlsEnabled: coordinator.mlsEnabled)
  }

  var effectiveFilter: ChatInboxFilter {
    availableFilters.contains(activeFilter) ? activeFilter : .all
  }

  func filteredPartitions() -> (pinned: [UnifiedConversation], unpinned: [UnifiedConversation]) {
    coordinator.filteredPartitions(for: effectiveFilter)
  }

  func filteredUnifiedConversations(currentUserDID: String) -> [UnifiedConversation] {
    coordinator.conversations.filter {
      $0.matchesSearch(searchText, currentUserDID: currentUserDID)
    }
  }

  func shouldShowPagination(for chatManager: ChatManager) -> Bool {
    guard hasMoreBlueskyPages(for: chatManager), !chatManager.loadingConversations else {
      return false
    }
    return isPaginationRowEligible(for: chatManager)
  }

  func shouldShowPaginationFailure(for chatManager: ChatManager) -> Bool {
    guard hasUnloadedBlueskyPages(for: chatManager),
      !chatManager.loadingConversations,
      !isLoadingNextBlueskyPage,
      blueskyPaginationStoppedOnFailure || chatManager.lastConversationsLoadFailed
    else {
      return false
    }
    return isPaginationRowEligible(for: chatManager)
  }

  func shouldShowFilteredEmpty(for chatManager: ChatManager) -> Bool {
    isFilteredResultEmpty && !hasUnloadedBlueskyPages(for: chatManager)
  }

  func isContactChatDisabled(_ profile: ChatBskyActorDefs.ProfileViewBasic) -> Bool {
    profile.chatDisabled == true
  }

  /// Routes by the coordinator's merged list once the row is present, and by id
  /// shape for deep links that arrive before the lists load.
  func isMLSConversation(_ convoId: String) -> Bool {
    if MLSDirectDraftRoute.recipientDID(fromSelectionID: convoId) != nil { return true }
    if let item = coordinator.conversations.first(where: { $0.id == convoId }) {
      return item.isMLS
    }
    return UnifiedConversation.idLooksLikeMLSConversation(convoId)
  }

  /// The selected Bluesky conversation while it is on screen: the tab is visible and no
  /// destination (a profile, a post) is pushed over it.
  static func shownConversation(
    selection: String?,
    isTabVisible: Bool,
    hasPushedDestination: Bool,
    isMLS: (String) -> Bool
  ) -> String? {
    guard isTabVisible, !hasPushedDestination, let selection, !isMLS(selection) else { return nil }
    return selection
  }

  func publishOpenConversation(appState: AppState, hasPushedDestination: Bool = false) {
    appState.chatManager.setChatTabConversation(
      Self.shownConversation(
        selection: selectedConvoId,
        isTabVisible: isTabVisible,
        hasPushedDestination: hasPushedDestination,
        isMLS: { [weak self] convoId in self?.isMLSConversation(convoId) ?? false }
      )
    )
  }
}

// MARK: - Account Switching & Lifecycle

extension ChatTabSessionController {
  @discardableResult
  func resetUnifiedListForCurrentAccountIfNeeded(
    appState: AppState,
    onReset: (() -> Void)? = nil
  ) -> Bool {
    guard mlsController.resetForAccountIfNeeded(appState: appState, coordinator: coordinator) else {
      return false
    }
    accountSessionGeneration &+= 1
    selectedConvoId = nil
    searchText = ""
    activeFilter = .all
    blueskyPaginationStoppedOnFailure = false
    cancelBlueskyPagination()
    reloadTriageState(for: appState.userDID)
    clearInboxMessageSearch()
    clearPendingMessageJumps()
    onReset?()
    return true
  }

  func handleOnAppear(
    appState: AppState,
    behavior: ChatTabSessionBehavior = ChatTabSessionBehavior(),
    hasPushedDestination: Bool = false,
    onAccountReset: (() -> Void)? = nil,
    onMLSInitError: (@MainActor (String) -> Void)? = nil
  ) {
    isTabVisible = true
    appState.chatManager.setChatTabVisible(true)
    resetUnifiedListForCurrentAccountIfNeeded(appState: appState, onReset: onAccountReset)

    let expectedUserDID = appState.userDID
    Task { @MainActor [weak self] in
      guard let self, appState.userDID == expectedUserDID else { return }
      if appState.chatManager.acceptedConversations.isEmpty
        && !appState.chatManager.loadingConversations
      {
        await appState.chatManager.loadConversations(
          refresh: true,
          userInitiated: behavior.userInitiatedBlueskyLoad,
          alertsOnFailure: { !self.pageShowsFailedLoad(appState: appState) }
        )
        guard appState.userDID == expectedUserDID else { return }
        self.coordinator.blueskyConversations = appState.chatManager.acceptedConversations
        self.syncBlueskyLoadState(from: appState)
      }
    }
    appState.chatManager.startConversationsPolling()
    coordinator.blueskyConversations = appState.chatManager.acceptedConversations
    syncBlueskyLoadState(from: appState)

    startMLSSessionIfAllowed(
      appState: appState,
      behavior: behavior,
      expectedUserDID: expectedUserDID,
      onMLSInitError: onMLSInitError
    )
    publishOpenConversation(appState: appState, hasPushedDestination: hasPushedDestination)
  }

  func handleOnDisappear(appState: AppState) {
    isTabVisible = false
    appState.chatManager.setChatTabVisible(false)
    publishOpenConversation(appState: appState)
    mlsController.stopPolling()
  }

  #if os(macOS)
    func handleAccountContextChanged(
      appState: AppState,
      behavior: ChatTabSessionBehavior = ChatTabSessionBehavior(),
      onAccountReset: (() -> Void)? = nil,
      onSelectionCleared: (() -> Void)? = nil
    ) {
      mlsController.stopPolling()
      let expectedUserDID = appState.userDID
      Task { @MainActor [weak self] in
        guard let self, appState.userDID == expectedUserDID else { return }
        self.resetUnifiedListForCurrentAccountIfNeeded(appState: appState, onReset: onAccountReset)
        if let convoId = self.selectedConvoId,
          !self.coordinator.conversations.contains(where: { $0.id == convoId })
        {
          self.selectedConvoId = nil
          onSelectionCleared?()
        }
        guard self.isTabVisible else { return }
        await appState.chatManager.loadConversations(refresh: true)
        guard self.isTabVisible, appState.userDID == expectedUserDID else { return }
        self.coordinator.blueskyConversations = appState.chatManager.acceptedConversations
        self.syncBlueskyLoadState(from: appState)
        if appState.isMLSRuntimeAllowed {
          if behavior.reloadMLSOnAccountChange {
            await appState.reloadMLSConversations()
            guard self.isTabVisible, appState.userDID == expectedUserDID else { return }
          }
          await self.loadMLSConversations(
            appState: appState,
            clearStaleSelection: behavior.clearStaleMLSSelection
          )
          guard self.isTabVisible, appState.userDID == expectedUserDID else { return }
          self.startMLSPolling(appState: appState, behavior: behavior)
        }
      }
    }
  #endif

  func refreshAllConversations(appState: AppState, clearStaleSelection: Bool = false) async {
    blueskyPaginationStoppedOnFailure = false
    let expectedUserDID = appState.userDID
    async let blueskyRefresh: Void = appState.chatManager.loadConversations(
      refresh: true,
      userInitiated: true,
      alertsOnFailure: { !self.pageShowsFailedLoad(appState: appState) }
    )
    async let mlsRefresh: Void = { @MainActor in
      guard appState.isMLSRuntimeAllowed else { return }
      await appState.reloadMLSConversations()
      guard appState.userDID == expectedUserDID else { return }
      await self.loadMLSConversations(
        appState: appState,
        clearStaleSelection: clearStaleSelection
      )
    }()
    _ = await (blueskyRefresh, mlsRefresh)
    guard appState.userDID == expectedUserDID else { return }
    coordinator.blueskyConversations = appState.chatManager.acceptedConversations
    syncBlueskyLoadState(from: appState)
  }

  /// An inbox without any chats shows a failed load in their place, unless a search covers it. Over
  /// chats that stay on screen, or while encrypted chats can still arrive, the page doesn't mention it.
  private func pageShowsFailedLoad(appState: AppState) -> Bool {
    guard searchText.isEmpty else { return false }
    syncBlueskyLoadState(from: appState)
    if case .fullFailure = coordinator.inboxLoadStatus { return true }
    return false
  }

  func handleSceneBecameActive(appState: AppState) {
    guard isTabVisible, appState.isMLSRuntimeAllowed else { return }
    let expectedUserDID = appState.userDID
    Task { await appState.workspaceStore.refreshIfStale(appState: appState) }
    Task { @MainActor [weak self] in
      guard let self, appState.userDID == expectedUserDID else { return }
      await self.mlsController.loadConversations(appState: appState, coordinator: self.coordinator)
    }
  }

  private func startMLSSessionIfAllowed(
    appState: AppState,
    behavior: ChatTabSessionBehavior,
    expectedUserDID: String,
    onMLSInitError: (@MainActor (String) -> Void)?
  ) {
    coordinator.mlsEnabled = appState.isMLSRuntimeAllowed
    guard appState.isMLSRuntimeAllowed else { return }

    Task { @MainActor [weak self] in
      guard let self, appState.userDID == expectedUserDID else { return }
      await self.loadMLSConversations(
        appState: appState,
        clearStaleSelection: behavior.clearStaleMLSSelection
      )
    }
    startMLSPolling(appState: appState, behavior: behavior)

    let onCanonicalIDsLoaded = staleSelectionHandler(enabled: behavior.clearStaleMLSSelection)

    Task { @MainActor [weak self] in
      guard let self, appState.userDID == expectedUserDID else { return }
      let errorMessage = await self.mlsController.initializeMLSIfNeeded(
        appState: appState,
        coordinator: self.coordinator,
        onCanonicalIDsLoaded: onCanonicalIDsLoaded
      )
      guard appState.userDID == expectedUserDID, let errorMessage else { return }
      if let onMLSInitError {
        onMLSInitError(errorMessage)
      } else {
        self.presentError(errorMessage)
      }
    }
  }

  private func staleSelectionHandler(
    enabled: Bool
  ) -> (@MainActor @Sendable (Set<String>) -> Void)? {
    guard enabled else { return nil }
    return { [weak self] canonicalIDs in
      self?.clearStaleMLSSelectionIfNeeded(canonicalIDs: canonicalIDs)
    }
  }

  private func loadMLSConversations(appState: AppState, clearStaleSelection: Bool) async {
    await mlsController.loadConversations(
      appState: appState,
      coordinator: coordinator,
      onCanonicalIDsLoaded: staleSelectionHandler(enabled: clearStaleSelection)
    )
  }

  private func startMLSPolling(appState: AppState, behavior: ChatTabSessionBehavior) {
    mlsController.startPolling(
      appState: appState,
      coordinator: coordinator,
      reloadBeforeFallbackPoll: behavior.reloadBeforeMLSFallbackPoll,
      onCanonicalIDsLoaded: staleSelectionHandler(enabled: behavior.clearStaleMLSSelection)
    )
  }
}
