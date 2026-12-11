import CatbirdMLSCore
import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("UnifiedChatCoordinator inbox load status")
@MainActor
struct UnifiedChatCoordinatorTests {
  // MARK: - Helpers

  private func makeBlueskyConversation(id: String = "bsky-convo-1") throws -> ChatBskyConvoDefs.ConvoView {
    let member = try ChatBskyActorDefs.ProfileViewBasic(
      did: DID(didString: "did:plc:peer1234567890abcdef"),
      handle: Handle(handleString: "peer.bsky.social"),
      displayName: "Peer",
      avatar: nil,
      associated: nil,
      viewer: nil,
      labels: nil,
      createdAt: nil,
      chatDisabled: false,
      verification: nil,
      kind: nil
    )
    return ChatBskyConvoDefs.ConvoView(
      id: id,
      rev: "rev-1",
      members: [member],
      lastMessage: nil,
      lastReaction: nil,
      muted: false,
      status: .accepted,
      unreadCount: 0,
      kind: nil
    )
  }

  private func makeMLSConversation(
    id: String = "11111111-2222-4333-8444-555555555555"
  ) -> MLSConversationModel {
    MLSConversationModel(
      conversationID: id,
      currentUserDID: "did:plc:viewer1234567890abcd",
      groupID: Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f, 0x10]),
      createdAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
  }

  // MARK: - MLSConversationListState Equatable

  @Test("MLSConversationListState Equatable reflects hasAttemptedLoad, lastLoadFailed, and loadErrorMessage")
  func mlsStateEqualityIncludesLoadAndErrorFields() {
    let base = MLSConversationListState()

    var attempted = base
    attempted.hasAttemptedLoad = true
    #expect(attempted != base)

    var failed = attempted
    failed.lastLoadFailed = true
    #expect(failed != attempted)

    var withMessage = failed
    withMessage.loadErrorMessage = "Couldn’t load encrypted chats. Try again."
    #expect(withMessage != failed)

    var differentMessage = withMessage
    differentMessage.loadErrorMessage = "Check your connection and try again."
    #expect(differentMessage != withMessage)

    var identical = MLSConversationListState()
    identical.hasAttemptedLoad = true
    identical.lastLoadFailed = true
    identical.loadErrorMessage = "Couldn’t load encrypted chats. Try again."
    #expect(identical == withMessage)
  }

  // MARK: - Bluesky-only (MLS disabled)

  @Test("Initial state with MLS disabled reports loading until Bluesky finishes first attempt")
  func initialBlueskyOnlyIsLoading() {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = false
    #expect(coordinator.inboxLoadStatus == .loading)

    coordinator.updateBlueskyLoadState(isLoading: true, hasAttemptedLoad: false, lastLoadFailed: false)
    #expect(coordinator.inboxLoadStatus == .loading)
  }

  @Test("Bluesky-only empty success reports empty")
  func blueskyOnlyEmptySuccess() {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = false
    coordinator.updateBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: false)
    #expect(coordinator.inboxLoadStatus == .empty)
  }

  @Test("Bluesky-only failure with empty inbox reports failed")
  func blueskyOnlyFailure() {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = false
    coordinator.updateBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: true)
    #expect(coordinator.inboxLoadStatus == .failed(message: UnifiedChatCoordinator.defaultBlueskyLoadErrorMessage))
  }

  @Test("Bluesky-only loaded conversations reports ready")
  func blueskyOnlyReady() throws {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = false
    coordinator.blueskyConversations = [try makeBlueskyConversation()]
    coordinator.updateBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: false)
    #expect(coordinator.inboxLoadStatus == .ready)
  }

  // MARK: - Combined Bluesky + MLS

  @Test("Empty inbox stays loading while MLS is still loading or unattempted")
  func emptyInboxLoadingWhileMLSPending() {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = true
    coordinator.updateBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: false)

    // MLS has not attempted load yet
    #expect(coordinator.inboxLoadStatus == .loading)

    // MLS is actively loading
    var loadingMLS = MLSConversationListState()
    loadingMLS.isLoading = true
    coordinator.mlsState = loadingMLS
    #expect(coordinator.inboxLoadStatus == .loading)
  }

  @Test("Empty inbox stays loading while Bluesky is loading even if MLS already failed")
  func emptyInboxLoadingWhileBlueskyPendingAndMLSFailed() {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = true
    coordinator.updateBlueskyLoadState(isLoading: true, hasAttemptedLoad: false, lastLoadFailed: false)

    var failedMLS = MLSConversationListState()
    failedMLS.isLoading = false
    failedMLS.hasAttemptedLoad = true
    failedMLS.lastLoadFailed = true
    failedMLS.loadErrorMessage = "Encrypted chat isn’t ready on this device yet. Try again in a moment."
    coordinator.mlsState = failedMLS

    #expect(coordinator.inboxLoadStatus == .loading)
  }

  @Test("MLS failure with empty Bluesky inbox reports failed instead of empty")
  func mlsFailureWithEmptyBlueskyReportsFailed() {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = true
    coordinator.updateBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: false)

    let errorMessage = "Encrypted chat isn’t ready on this device yet. Try again in a moment."
    var failedMLS = MLSConversationListState()
    failedMLS.isLoading = false
    failedMLS.hasAttemptedLoad = true
    failedMLS.lastLoadFailed = true
    failedMLS.loadErrorMessage = errorMessage
    coordinator.mlsState = failedMLS

    #expect(coordinator.inboxLoadStatus == .failed(message: errorMessage))
  }

  @Test("MLS failure without custom message falls back to default MLS error copy")
  func mlsFailureWithoutMessageUsesDefault() {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = true
    coordinator.updateBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: false)

    var failedMLS = MLSConversationListState()
    failedMLS.isLoading = false
    failedMLS.hasAttemptedLoad = true
    failedMLS.lastLoadFailed = true
    failedMLS.loadErrorMessage = nil
    coordinator.mlsState = failedMLS

    #expect(coordinator.inboxLoadStatus == .failed(message: UnifiedChatCoordinator.defaultMLSLoadErrorMessage))
  }

  @Test("Both Bluesky and MLS failing with empty inbox reports failed")
  func bothSourcesFailedReportsFailed() {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = true
    coordinator.updateBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: true)

    var failedMLS = MLSConversationListState()
    failedMLS.isLoading = false
    failedMLS.hasAttemptedLoad = true
    failedMLS.lastLoadFailed = true
    failedMLS.loadErrorMessage = "Couldn’t load encrypted chats. Try again."
    coordinator.mlsState = failedMLS

    #expect(coordinator.inboxLoadStatus == .failed(message: UnifiedChatCoordinator.defaultBlueskyLoadErrorMessage))
  }

  @Test("Both Bluesky and MLS succeeding with no conversations reports empty")
  func bothSourcesSucceededEmptyReportsEmpty() {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = true
    coordinator.updateBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: false)

    var emptyMLS = MLSConversationListState()
    emptyMLS.isLoading = false
    emptyMLS.hasAttemptedLoad = true
    emptyMLS.lastLoadFailed = false
    coordinator.mlsState = emptyMLS

    #expect(coordinator.inboxLoadStatus == .empty)
  }

  @Test("Loaded Bluesky DMs with failed MLS reports partialMLSFailure")
  func blueskyVisibleWithMLSFailureReportsPartialFailure() throws {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = true
    coordinator.blueskyConversations = [try makeBlueskyConversation()]
    coordinator.updateBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: false)

    let errorMessage = "Couldn’t load encrypted chats. Try again."
    var failedMLS = MLSConversationListState()
    failedMLS.isLoading = false
    failedMLS.hasAttemptedLoad = true
    failedMLS.lastLoadFailed = true
    failedMLS.loadErrorMessage = errorMessage
    coordinator.mlsState = failedMLS

    #expect(coordinator.inboxLoadStatus == .partialMLSFailure(message: errorMessage))
  }

  @Test("Loaded Bluesky DMs while MLS is still loading reports ready without blocking")
  func blueskyVisibleWhileMLSLoadingReportsReady() throws {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = true
    coordinator.blueskyConversations = [try makeBlueskyConversation()]
    coordinator.updateBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: false)

    var loadingMLS = MLSConversationListState()
    loadingMLS.isLoading = true
    coordinator.mlsState = loadingMLS

    #expect(coordinator.inboxLoadStatus == .ready)
  }

  @Test("Background MLS poll failure with cached MLS conversations reports partialMLSFailure")
  func cachedMLSWithPollFailureReportsPartialFailure() {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = true
    coordinator.updateBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: false)

    let errorMessage = "Check your connection and try again."
    var staleFailedMLS = MLSConversationListState()
    staleFailedMLS.conversations = [makeMLSConversation()]
    staleFailedMLS.isLoading = false
    staleFailedMLS.hasAttemptedLoad = true
    staleFailedMLS.lastLoadFailed = true
    staleFailedMLS.loadErrorMessage = errorMessage
    coordinator.mlsState = staleFailedMLS

    #expect(coordinator.inboxLoadStatus == .partialMLSFailure(message: errorMessage))
  }

  @Test("Retrying MLS after failure transitions back to ready or empty")
  func retryClearsFailureStatus() throws {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = true
    coordinator.updateBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: false)

    var failedMLS = MLSConversationListState()
    failedMLS.isLoading = false
    failedMLS.hasAttemptedLoad = true
    failedMLS.lastLoadFailed = true
    failedMLS.loadErrorMessage = "Couldn’t load encrypted chats. Try again."
    coordinator.mlsState = failedMLS
    #expect(coordinator.inboxLoadStatus == .failed(message: "Couldn’t load encrypted chats. Try again."))

    // Retry starts loading
    var retryingMLS = failedMLS
    retryingMLS.isLoading = true
    coordinator.mlsState = retryingMLS
    #expect(coordinator.inboxLoadStatus == .loading)

    // Retry succeeds with an MLS conversation
    var succeededMLS = MLSConversationListState()
    succeededMLS.conversations = [makeMLSConversation()]
    succeededMLS.isLoading = false
    succeededMLS.hasAttemptedLoad = true
    succeededMLS.lastLoadFailed = false
    succeededMLS.loadErrorMessage = nil
    coordinator.mlsState = succeededMLS
    #expect(coordinator.inboxLoadStatus == .ready)

    // Partial failure also clears on retry success
    coordinator.blueskyConversations = [try makeBlueskyConversation()]
    var partialFailed = succeededMLS
    partialFailed.lastLoadFailed = true
    partialFailed.loadErrorMessage = "Couldn’t load encrypted chats. Try again."
    coordinator.mlsState = partialFailed
    #expect(coordinator.inboxLoadStatus == .partialMLSFailure(message: "Couldn’t load encrypted chats. Try again."))

    var recovered = partialFailed
    recovered.lastLoadFailed = false
    recovered.loadErrorMessage = nil
    coordinator.mlsState = recovered
    #expect(coordinator.inboxLoadStatus == .ready)
  }

  @Test("Reset clears Bluesky and MLS load and error flags")
  func resetClearsAllLoadState() throws {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = true
    coordinator.blueskyConversations = [try makeBlueskyConversation()]
    coordinator.updateBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: true)

    var failedMLS = MLSConversationListState()
    failedMLS.hasAttemptedLoad = true
    failedMLS.lastLoadFailed = true
    failedMLS.loadErrorMessage = "Error"
    coordinator.mlsState = failedMLS

    coordinator.reset()

    #expect(coordinator.conversations.isEmpty)
    #expect(!coordinator.mlsEnabled)
    #expect(!coordinator.blueskyIsLoading)
    #expect(!coordinator.blueskyHasAttemptedLoad)
    #expect(!coordinator.blueskyLastLoadFailed)
    #expect(!coordinator.mlsState.hasAttemptedLoad)
    #expect(!coordinator.mlsState.lastLoadFailed)
    #expect(coordinator.mlsState.loadErrorMessage == nil)
    #expect(coordinator.inboxLoadStatus == .loading)
  }

  // MARK: - ChatFailureMessage plain-language mapping

  @Test("ChatFailureMessage maps MLS list load and mark-as-read errors to plain language")
  func chatFailureMessageMapsNewContexts() {
    let uninitializedLoad = ChatFailureMessage.text(
      for: MlsError.ContextNotInitialized,
      context: .loadEncryptedChats
    )
    #expect(!uninitializedLoad.isEmpty)
    #expect(!uninitializedLoad.contains("ContextNotInitialized"))

    let genericLoad = ChatFailureMessage.text(
      for: NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "raw_internal_error_42"]),
      context: .loadEncryptedChats
    )
    #expect(!genericLoad.contains("raw_internal_error_42"))

    let genericMarkRead = ChatFailureMessage.text(
      for: MLSUnifiedListController.ActionError.invalidReadSequence,
      context: .markAsRead
    )
    #expect(!genericMarkRead.isEmpty)
    #expect(!genericMarkRead.contains("invalidReadSequence"))
  }
}
