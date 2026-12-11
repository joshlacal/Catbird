import CatbirdMLSCore
import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Unified chat coordinator status")
@MainActor
struct UnifiedChatCoordinatorStatusTests {
  // MARK: - MLSConversationListState Equatable

  @Test("MLSConversationListState equality tracks load-attempt and failure fields")
  func mlsListStateEqualityTracksErrorFields() {
    let base = MLSConversationListState()

    var attempted = base
    attempted.hasAttemptedLoad = true
    #expect(base != attempted)

    var failed = attempted
    failed.lastLoadFailed = true
    #expect(attempted != failed)

    var withMessage = failed
    withMessage.loadErrorMessage = "Encrypted chat isn’t ready on this device yet. Try again in a moment."
    #expect(failed != withMessage)

    var withDifferentMessage = withMessage
    withDifferentMessage.loadErrorMessage = "Couldn’t load encrypted chats. Try again."
    #expect(withMessage != withDifferentMessage)

    var identical = MLSConversationListState()
    identical.hasAttemptedLoad = true
    identical.lastLoadFailed = true
    identical.loadErrorMessage = "Encrypted chat isn’t ready on this device yet. Try again in a moment."
    #expect(withMessage == identical)
  }

  // MARK: - MLS Disabled

  @Test("When MLS is disabled, status follows Bluesky load lifecycle and ignores MLS failure state")
  func mlsDisabledFollowsBlueskyLifecycle() throws {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = false

    // Initial unattempted state is loading.
    #expect(coordinator.inboxLoadStatus == .loading)

    // Actively loading Bluesky is loading.
    coordinator.syncBlueskyLoadState(isLoading: true, hasAttemptedLoad: false, lastLoadFailed: false)
    #expect(coordinator.inboxLoadStatus == .loading)

    // Stale MLS failure while MLS is disabled does not affect empty Bluesky state.
    var staleMLS = MLSConversationListState()
    staleMLS.hasAttemptedLoad = true
    staleMLS.lastLoadFailed = true
    staleMLS.loadErrorMessage = "Encrypted chat error"
    coordinator.mlsState = staleMLS

    coordinator.syncBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: false)
    #expect(coordinator.inboxLoadStatus == .empty)

    // Bluesky failure with empty inbox produces fullFailure.
    coordinator.syncBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: true)
    if case .fullFailure(let message) = coordinator.inboxLoadStatus {
      #expect(!message.isEmpty)
    } else {
      Issue.record("Expected .fullFailure when Bluesky failed with empty inbox, got \(coordinator.inboxLoadStatus)")
    }

    // Bluesky conversations loaded transitions to ready even if stale MLS state had an error.
    coordinator.blueskyConversations = [try makeBlueskyConvo(id: "convo-1")]
    coordinator.syncBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: false)
    #expect(coordinator.inboxLoadStatus == .ready)
  }

  // MARK: - MLS Enabled: Empty & Loading Combinations

  @Test("When MLS is enabled and inbox is empty, loading continues until both sources finish")
  func mlsEnabledWaitsForBothSourcesBeforeEmpty() {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = true

    // Neither attempted -> loading.
    #expect(coordinator.inboxLoadStatus == .loading)

    // Bluesky finished empty, MLS not attempted -> still loading.
    coordinator.syncBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: false)
    #expect(coordinator.inboxLoadStatus == .loading)

    // MLS actively loading -> still loading.
    var loadingMLS = MLSConversationListState()
    loadingMLS.isLoading = true
    coordinator.mlsState = loadingMLS
    #expect(coordinator.inboxLoadStatus == .loading)

    // MLS finished empty, Bluesky still loading -> still loading.
    var doneMLS = MLSConversationListState()
    doneMLS.isLoading = false
    doneMLS.hasAttemptedLoad = true
    coordinator.mlsState = doneMLS
    coordinator.syncBlueskyLoadState(isLoading: true, hasAttemptedLoad: true, lastLoadFailed: false)
    #expect(coordinator.inboxLoadStatus == .loading)

    // Both finished empty without error -> empty.
    coordinator.syncBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: false)
    #expect(coordinator.inboxLoadStatus == .empty)
  }

  // MARK: - MLS Enabled: Full Failure & Recovery

  @Test("Failed MLS load with empty inbox shows fullFailure instead of empty, and clears on recovery")
  func failedMLSLoadWithEmptyInboxNeverShowsEmpty() {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = true
    coordinator.syncBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: false)

    var failedMLS = MLSConversationListState()
    failedMLS.isLoading = false
    failedMLS.hasAttemptedLoad = true
    failedMLS.lastLoadFailed = true
    failedMLS.loadErrorMessage = "Encrypted chat isn’t ready on this device yet. Try again in a moment."
    coordinator.mlsState = failedMLS

    #expect(
      coordinator.inboxLoadStatus
        == .fullFailure(message: "Encrypted chat isn’t ready on this device yet. Try again in a moment.")
    )

    // Retrying transitions back to loading while in flight.
    var retryingMLS = failedMLS
    retryingMLS.isLoading = true
    coordinator.mlsState = retryingMLS
    #expect(coordinator.inboxLoadStatus == .loading)

    // Succeeding with empty list clears failure to .empty.
    var recoveredMLS = MLSConversationListState()
    recoveredMLS.isLoading = false
    recoveredMLS.hasAttemptedLoad = true
    recoveredMLS.lastLoadFailed = false
    recoveredMLS.loadErrorMessage = nil
    coordinator.mlsState = recoveredMLS
    #expect(coordinator.inboxLoadStatus == .empty)
  }

  @Test("Empty inbox with Bluesky failure or combined failure reports fullFailure")
  func emptyInboxBlueskyAndCombinedFailures() {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = true

    // Bluesky failed, MLS succeeded empty -> fullFailure.
    coordinator.syncBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: true)
    var okMLS = MLSConversationListState()
    okMLS.hasAttemptedLoad = true
    coordinator.mlsState = okMLS
    if case .fullFailure = coordinator.inboxLoadStatus {
      // Expected.
    } else {
      Issue.record("Expected .fullFailure when Bluesky failed and MLS is empty, got \(coordinator.inboxLoadStatus)")
    }

    // Both failed -> fullFailure.
    var failedMLS = MLSConversationListState()
    failedMLS.hasAttemptedLoad = true
    failedMLS.lastLoadFailed = true
    failedMLS.loadErrorMessage = "Couldn’t load encrypted chats. Try again."
    coordinator.mlsState = failedMLS
    if case .fullFailure = coordinator.inboxLoadStatus {
      // Expected.
    } else {
      Issue.record("Expected .fullFailure when both sources failed, got \(coordinator.inboxLoadStatus)")
    }
  }

  // MARK: - MLS Enabled: Partial Failure & Ready

  @Test("Bluesky DMs loaded alongside failed MLS reports partialFailure and recovers to ready")
  func blueskyLoadedWithFailedMLSReportsPartialFailure() throws {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = true
    coordinator.blueskyConversations = [try makeBlueskyConvo(id: "convo-bsky")]
    coordinator.syncBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: false)

    // While MLS is still loading, visible Bluesky DMs show .ready.
    var loadingMLS = MLSConversationListState()
    loadingMLS.isLoading = true
    coordinator.mlsState = loadingMLS
    #expect(coordinator.inboxLoadStatus == .ready)

    // When MLS fails, Bluesky DMs stay visible with .partialFailure.
    var failedMLS = MLSConversationListState()
    failedMLS.hasAttemptedLoad = true
    failedMLS.lastLoadFailed = true
    failedMLS.loadErrorMessage = "Couldn’t load encrypted chats. Try again."
    coordinator.mlsState = failedMLS
    #expect(
      coordinator.inboxLoadStatus
        == .partialFailure(mlsErrorMessage: "Couldn’t load encrypted chats. Try again.")
    )

    // When MLS recovers, status returns to .ready.
    var recoveredMLS = MLSConversationListState()
    recoveredMLS.hasAttemptedLoad = true
    recoveredMLS.lastLoadFailed = false
    recoveredMLS.conversations = [makeMLSConvo(id: "00000000-0000-0000-0000-000000000001")]
    coordinator.mlsState = recoveredMLS
    #expect(coordinator.inboxLoadStatus == .ready)
    #expect(coordinator.conversations.count == 2)
  }

  @Test("MLS conversations loaded with Bluesky failure stays ready, and reset returns to loading")
  func mlsLoadedWithBlueskyFailureAndReset() {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = true
    coordinator.syncBlueskyLoadState(isLoading: false, hasAttemptedLoad: true, lastLoadFailed: true)

    var loadedMLS = MLSConversationListState()
    loadedMLS.hasAttemptedLoad = true
    loadedMLS.conversations = [makeMLSConvo(id: "00000000-0000-0000-0000-000000000002")]
    coordinator.mlsState = loadedMLS
    #expect(coordinator.inboxLoadStatus == .ready)

    // A later background MLS reload failure surfaces as partialFailure while keeping loaded chats visible.
    var failedReload = loadedMLS
    failedReload.lastLoadFailed = true
    failedReload.loadErrorMessage = "Couldn’t load encrypted chats. Try again."
    coordinator.mlsState = failedReload
    #expect(
      coordinator.inboxLoadStatus
        == .partialFailure(mlsErrorMessage: "Couldn’t load encrypted chats. Try again.")
    )

    // Account switch reset clears all flags back to loading.
    coordinator.reset()
    #expect(coordinator.conversations.isEmpty)
    #expect(!coordinator.blueskyLoading)
    #expect(!coordinator.blueskyHasAttemptedLoad)
    #expect(!coordinator.blueskyLastLoadFailed)
    #expect(coordinator.mlsState == MLSConversationListState())
    #expect(coordinator.inboxLoadStatus == .loading)
  }

  // MARK: - ChatFailureMessage Mapping

  @Test("MLS list and action failure contexts return plain-language copy without leaking engine errors")
  func failureContextsReturnPlainLanguageCopy() {
    let rawDetail = "sqlite busy in mls_storage.rs:412"
    let errors: [Error] = [
      MlsError.ContextNotInitialized(message: rawDetail),
      MlsError.Internal(message: rawDetail),
      MlsError.StorageError(message: rawDetail),
      URLError(.notConnectedToInternet),
    ]
    let contexts: [ChatFailureContext] = [
      .loadEncryptedChats,
      .markAsRead,
      .leaveChat,
      .turnOnEncryptedChat,
    ]

    for error in errors {
      for context in contexts {
        let text = ChatFailureMessage.text(for: error, context: context)
        #expect(!text.isEmpty)
        #expect(!text.contains(rawDetail))
        #expect(!text.contains(".rs"))
        #expect(!text.contains("MlsError"))
      }
    }

    #expect(!ChatFailureMessage.genericText(for: .markAsRead).isEmpty)
    #expect(!ChatFailureMessage.genericText(for: .loadEncryptedChats).isEmpty)
  }

  // MARK: - Fixtures

  private func makeBlueskyConvo(id: String) throws -> ChatBskyConvoDefs.ConvoView {
    let me = try ChatBskyActorDefs.ProfileViewBasic(
      did: DID(didString: "did:plc:alice"),
      handle: Handle(handleString: "alice.test"),
      displayName: "Alice",
      avatar: nil,
      associated: nil,
      viewer: nil,
      labels: nil,
      createdAt: nil,
      chatDisabled: nil,
      verification: nil,
      kind: nil
    )
    let peer = try ChatBskyActorDefs.ProfileViewBasic(
      did: DID(didString: "did:plc:bob"),
      handle: Handle(handleString: "bob.test"),
      displayName: "Bob",
      avatar: nil,
      associated: nil,
      viewer: nil,
      labels: nil,
      createdAt: nil,
      chatDisabled: nil,
      verification: nil,
      kind: nil
    )
    return ChatBskyConvoDefs.ConvoView(
      id: id,
      rev: "rev-\(id)",
      members: [me, peer],
      lastMessage: nil,
      lastReaction: nil,
      muted: false,
      status: .accepted,
      unreadCount: 0,
      kind: nil
    )
  }

  private func makeMLSConvo(id: String) -> MLSConversationModel {
    MLSConversationModel(
      conversationID: id,
      currentUserDID: "did:plc:alice",
      groupID: Data([0x01, 0x02, 0x03, 0x04]),
      createdAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
  }
}
