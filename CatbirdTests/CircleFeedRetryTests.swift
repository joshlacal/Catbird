//
//  CircleFeedRetryTests.swift
//  CatbirdTests
//

import CatbirdMLSCore
import Foundation
import Petrel
import PetrelCatbird
import Testing

@testable import Catbird

private actor GatedRetryCrypto: ListlessCircleCrypto {
  private(set) var openCalls: [String] = []
  var failure: (any Error)?
  var openable: [UInt64: Data] = [:]
  var onOpenPost: (@Sendable () async -> Void)?

  func setFailure(_ error: (any Error)?) { failure = error }
  func setOpenable(_ value: [UInt64: Data]) { openable = value }
  func setOnOpenPost(_ hook: (@Sendable () async -> Void)?) { onOpenPost = hook }
  func generateCircleKey() async throws -> Data { Data(repeating: 1, count: 32) }

  func openCircleKey(recordJSON: String, spaceURI: String, ownerDID: String) async throws -> OpenedCircleKey? {
    try ScriptedKeyOpen.open(recordJSON: recordJSON, openable: openable)
  }

  // swiftlint:disable:next function_parameter_count
  func sealPost(
    circleID: String, keyVersion: UInt64, circleKey: Data, postURI: String, authorDID: String,
    createdAt: Date, payloadJSON: String, replyJSON: String?, attachmentsJSON: [String]
  ) async throws -> String { throw CircleError.encryptionUnavailable }

  func openPost(
    recordJSON: String, postURI: String, authorDID: String, circleKey: Data, authorEpochJSON: String
  ) async throws -> String {
    openCalls.append(postURI)
    if let onOpenPost { await onOpenPost() }
    if let failure { throw failure }
    return CircleOpenFixtures.payloadJSON()
  }

  nonisolated func postKey(circleKey: Data, circleID: String, postURI: String) throws -> Data {
    Data(repeating: 0, count: 32)
  }
}

private actor FailingKeyTransport: CircleTransport {
  let publicEndpointCallCount: Int = 0
  var responses: [[BlueCatbirdCircleGetKeys.KeyEntry]] = [[]]
  var errorToThrow: (any Error)?
  private(set) var getKeysCalls = 0

  func setResponses(_ value: [[BlueCatbirdCircleGetKeys.KeyEntry]]) { responses = value }
  func setErrorToThrow(_ error: (any Error)?) { errorToThrow = error }

  func getKeys(space: SpaceRef, sinceVersion: Int?) async throws -> CircleKeysResponse {
    if let errorToThrow {
      getKeysCalls += 1
      throw errorToThrow
    }
    let index = min(getKeysCalls, responses.count - 1)
    getKeysCalls += 1
    let entries = responses[index].filter { $0.keyVersion > (sinceVersion ?? 0) }
    return .testing(entries, latest: responses[index].map(\.keyVersion).max() ?? 0)
  }

  func capabilities() async throws -> CircleCapability {
    CircleCapability(enabled: true, protocolRevision: CircleConfiguration.protocolRevision, supportsImages: true)
  }
  func listCircles(cursor: String?) async throws -> CircleListPage { CircleListPage(circles: [], cursor: nil) }
  func getFeed(space: SpaceRef?, cursor: String?) async throws -> CircleFeedPage {
    CircleFeedPage(items: [], cursor: nil)
  }
  func getPostThread(uri: ATProtocolURI, space: SpaceRef) async throws -> CircleThreadPage {
    throw CircleError.invalidResponse
  }
  func listNotifications(cursor: String?) async throws -> CircleNotificationPage {
    CircleNotificationPage(notifications: [], cursor: nil)
  }
  func media(space: SpaceRef, authorDID: DID, cid: CID) async throws -> Data { Data() }
  func updatePreferences(space: SpaceRef, muted: Bool) async throws -> Bool { muted }
  func report(
    post: ATProtocolURI, circle: CircleSummary, reason: CircleReportReason, details: String?
  ) async throws -> UUID { UUID() }
  func activateCircle(space: SpaceRef) async throws -> CircleSummary { CircleOpenFixtures.circle }
  func publishPost(destination: CircleSummary, draft: CirclePostDraft) async throws -> ATProtocolURI {
    throw CircleError.invalidResponse
  }
  func like(post: AppBskyFeedDefs.PostView, circle: CircleSummary) async throws -> ATProtocolURI {
    throw CircleError.invalidResponse
  }
  func deletePost(uri: ATProtocolURI, circle: CircleSummary) async throws {}
  func deleteLike(uri: ATProtocolURI, circle: CircleSummary) async throws {}
  func createSpace(skey: String, circleId: String, name: String, memberDIDs: [DID]) async throws -> CircleSummary {
    CircleOpenFixtures.circle
  }
  func deleteSpace(space: SpaceRef) async throws {}
  func addMember(space: SpaceRef, did: DID) async throws {}
  func removeMember(space: SpaceRef, did: DID) async throws {}
  func listMembers(space: SpaceRef) async throws -> [CircleMember] { [] }
}

private struct RetryHarness {
  let crypto = GatedRetryCrypto()
  let clock = OpenerTestClock()
  let epochs = FakeAuthorEpochResolver()
  let keyTransport = FailingKeyTransport()
  let store: CircleKeyStore
  let cache = CircleFeedCache()
  let opener: CirclePostOpener

  init() throws {
    store = CircleKeyStore(accountDID: CircleOpenFixtures.accountDID, keychain: InMemoryCircleKeychain())
    let keys = CircleKeyManager(
      crypto: crypto, store: store, transport: keyTransport,
      ownerDID: try DID(didString: CircleOpenFixtures.accountDID)
    )
    opener = CirclePostOpener(
      crypto: crypto, keys: keys, epochs: epochs, accountDID: CircleOpenFixtures.accountDID,
      cache: cache, mediaLoader: CircleMediaLoader(), now: { [clock] in clock.now() }
    )
  }

  func holdKeys(_ versions: [UInt64]) async throws {
    for version in versions {
      try await store.store(
        spaceURI: CircleOpenFixtures.spaceURI.uriString(), keyVersion: version,
        circleKey: CircleOpenFixtures.key(version), createdAt: Date(), reason: "created"
      )
    }
  }
}

@Suite("Circle feed single-post retry", .serialized)
@MainActor
struct CircleFeedRetryTests {
  private final class ActiveAccountHolder: @unchecked Sendable {
    var did: String
    init(_ did: String) { self.did = did }
  }

  private func makeModel(
    harness: RetryHarness,
    transport: MockCircleTransport,
    activeDIDProvider: (@MainActor () -> String?)? = nil
  ) -> CircleFeedModel {
    let opener = harness.opener
    return CircleFeedModel(
      service: CircleService(transport: transport), space: CircleOpenFixtures.spaceURI,
      accountDID: CircleOpenFixtures.accountDID, cache: harness.cache, activeDIDProvider: activeDIDProvider,
      openerProvider: { opener }, ownerHandleResolver: { did in did == CircleOpenFixtures.owner ? "owner.test" : nil }
    )
  }

  @Test("Retry reaches the opener within failedOpenTTL while keeping the memo for normal loading and other posts")
  func retryReachesOpenerWithinFailedOpenTTL() async throws {
    let harness = try RetryHarness()
    try await harness.holdKeys([1])
    await harness.crypto.setFailure(CircleCryptoError.notOpenable("scripted"))

    let first = CircleOpenFixtures.encryptedItem(0)
    let second = CircleOpenFixtures.encryptedItem(1)
    let uri0 = CircleOpenFixtures.postURI(0)
    let uri1 = CircleOpenFixtures.postURI(1)
    let model = makeModel(harness: harness, transport: MockCircleTransport(feedItems: [first, second]))

    try await model.load()
    #expect(await harness.crypto.openCalls.count == 2)
    guard case .unverifiable? = model.opened[uri0], case .unverifiable? = model.opened[uri1] else {
      Issue.record("expected both posts to be .unverifiable after initial failure")
      return
    }

    // Still within the 600-second failedOpenTTL window: normal load keeps the memo.
    harness.clock.advance(by: 60)
    await harness.crypto.setFailure(nil)

    try await model.load()
    #expect(await harness.crypto.openCalls.count == 2)
    guard case .unverifiable? = model.opened[uri0], case .unverifiable? = model.opened[uri1] else {
      Issue.record("expected normal load to keep memoized .unverifiable within 600s")
      return
    }

    // Retrying only `first` bypasses the failure memo for `first` and opens it.
    await model.retryPost(first)
    #expect(await harness.crypto.openCalls.count == 3)
    #expect(await harness.crypto.openCalls.last == uri0.uriString())
    guard case .post(let openedPost, _)? = model.opened[uri0] else {
      Issue.record("expected retried post to open, got \(String(describing: model.opened[uri0]))")
      return
    }
    #expect(openedPost.post.uri == uri0)
    #expect(model.retryErrors[uri0] == nil)

    // `second` remains memoized for normal loading.
    guard case .unverifiable? = model.opened[uri1] else {
      Issue.record("expected other post to remain .unverifiable")
      return
    }
    try await model.load()
    #expect(await harness.crypto.openCalls.count == 3)
  }

  @Test("Retry refreshes Circle keys immediately and opens a pending-key post in place")
  func retryRefreshesKeysWithinBatchThrottleWindow() async throws {
    let harness = try RetryHarness()
    try await harness.holdKeys([1])
    await harness.keyTransport.setResponses([[], [try CircleOpenFixtures.keyEntry(version: 2)]])
    await harness.crypto.setOpenable([2: CircleOpenFixtures.key(2)])

    let item = CircleOpenFixtures.encryptedItem(0, keyVersion: 2)
    let uri = CircleOpenFixtures.postURI(0)
    let model = makeModel(harness: harness, transport: MockCircleTransport(feedItems: [item]))

    try await model.load()
    guard case .pendingKey(_, let version)? = model.opened[uri] else {
      Issue.record("expected .pendingKey on initial load")
      return
    }
    #expect(version == 2)
    #expect(await harness.keyTransport.getKeysCalls == 1)

    // Without waiting for keyRefreshInterval, single-post retry refreshes keys and opens.
    await model.retryPost(item)
    #expect(await harness.keyTransport.getKeysCalls == 2)
    guard case .post? = model.opened[uri] else {
      Issue.record("expected .post after retry key refresh, got \(String(describing: model.opened[uri]))")
      return
    }
    #expect(model.retryErrors[uri] == nil)
  }

  @Test("Retrying a post on the second page replaces only that post and keeps items and cursor unchanged")
  func retryKeepsSecondPagePostInPlaceAndPreservesCursor() async throws {
    let harness = try RetryHarness()
    try await harness.holdKeys([1])

    let page1Item = CircleOpenFixtures.encryptedItem(0)
    let page2Item = CircleOpenFixtures.encryptedItem(1)
    let uri0 = CircleOpenFixtures.postURI(0)
    let uri1 = CircleOpenFixtures.postURI(1)
    let transport = MockCircleTransport(feedItems: [page1Item], nextCursor: "cursor_page2")
    let model = makeModel(harness: harness, transport: transport)

    try await model.load()
    #expect(model.items.map { $0.post.postURI } == [uri0])
    #expect(model.cursor == "cursor_page2")

    // Load page 2 while crypto fails so the second-page post is memoized as .unverifiable.
    await harness.crypto.setFailure(CircleCryptoError.notOpenable("scripted"))
    await transport.setFeedItems([page2Item], cursor: "cursor_page3")
    try await model.loadMore()

    #expect(model.items.map { $0.post.postURI } == [uri0, uri1])
    #expect(model.cursor == "cursor_page3")
    guard case .post? = model.opened[uri0], case .unverifiable? = model.opened[uri1] else {
      Issue.record("expected page 1 post opened and page 2 post unverifiable")
      return
    }

    // Point transport back to page 1 so any accidental load() would shrink items.
    await transport.setFeedItems([page1Item], cursor: "cursor_page2")
    await harness.crypto.setFailure(nil)

    await model.retryPost(page2Item)

    #expect(model.items.map { $0.post.postURI } == [uri0, uri1])
    #expect(model.cursor == "cursor_page3")
    #expect(await transport.feedCallCount == 2)
    guard case .post? = model.opened[uri0], case .post? = model.opened[uri1] else {
      Issue.record("expected both page 1 and retried page 2 posts to be opened")
      return
    }
    #expect(model.retryErrors[uri1] == nil)
  }

  @Test("A failed retry records a short failure message and clears it once a later retry succeeds")
  func failedRetryRecordsShortFailureMessage() async throws {
    let harness = try RetryHarness()
    try await harness.holdKeys([1])
    await harness.crypto.setFailure(CircleCryptoError.notOpenable("scripted"))

    let item = CircleOpenFixtures.encryptedItem(0)
    let uri = CircleOpenFixtures.postURI(0)
    let model = makeModel(harness: harness, transport: MockCircleTransport(feedItems: [item]))

    try await model.load()
    #expect(model.retryErrors[uri] == nil)

    // Retry while opening still fails: short failure message is shown.
    await model.retryPost(item)
    #expect(await harness.crypto.openCalls.count == 2)
    guard case .unverifiable? = model.opened[uri] else {
      Issue.record("expected .unverifiable after failed retry")
      return
    }
    let failureMessage = try #require(model.retryErrors[uri])
    #expect(!failureMessage.isEmpty)

    // Retry while key refresh throws also surfaces a short failure message.
    await harness.keyTransport.setErrorToThrow(CircleError.upstreamUnavailable)
    await model.retryPost(item)
    let refreshFailureMessage = try #require(model.retryErrors[uri])
    #expect(!refreshFailureMessage.isEmpty)
    #expect(refreshFailureMessage != failureMessage)

    // Once recovery succeeds, the failure message clears.
    await harness.keyTransport.setErrorToThrow(nil)
    await harness.crypto.setFailure(nil)
    await model.retryPost(item)
    guard case .post? = model.opened[uri] else {
      Issue.record("expected .post after retry succeeds")
      return
    }
    #expect(model.retryErrors[uri] == nil)
  }

  @Test("A retry result is dropped if the active account changes while retry is in flight")
  func retryDropsResultAfterAccountChange() async throws {
    let harness = try RetryHarness()
    try await harness.holdKeys([1])
    await harness.crypto.setFailure(CircleCryptoError.notOpenable("scripted"))

    let item = CircleOpenFixtures.encryptedItem(0)
    let uri = CircleOpenFixtures.postURI(0)
    let activeHolder = ActiveAccountHolder(CircleOpenFixtures.accountDID)
    let model = makeModel(
      harness: harness, transport: MockCircleTransport(feedItems: [item]), activeDIDProvider: { activeHolder.did }
    )

    try await model.load()
    guard case .unverifiable? = model.opened[uri] else {
      Issue.record("expected .unverifiable on initial load")
      return
    }

    let gate = CircleAsyncGate()
    await harness.crypto.setFailure(nil)
    await harness.crypto.setOnOpenPost { await gate.enter() }

    let retryTask = Task { @MainActor in await model.retryPost(item) }
    await gate.awaitEntry()

    // Switch the active account while the retry is suspended in the opener.
    activeHolder.did = "did:plc:other_account"
    await harness.crypto.setOnOpenPost(nil)
    await gate.release()
    await retryTask.value

    guard case .unverifiable? = model.opened[uri] else {
      Issue.record("expected stale retry result to be dropped, got \(String(describing: model.opened[uri]))")
      return
    }
    #expect(model.retryErrors[uri] == nil)
  }

  @Test("A retry result is dropped if the Circle is deleted while retry is in flight")
  func retryDropsResultAfterCircleDeleted() async throws {
    let harness = try RetryHarness()
    try await harness.holdKeys([1])
    await harness.crypto.setFailure(CircleCryptoError.notOpenable("scripted"))

    let item = CircleOpenFixtures.encryptedItem(0)
    let uri = CircleOpenFixtures.postURI(0)
    let model = makeModel(harness: harness, transport: MockCircleTransport(feedItems: [item]))

    try await model.load()
    guard case .unverifiable? = model.opened[uri] else {
      Issue.record("expected .unverifiable on initial load")
      return
    }

    let gate = CircleAsyncGate()
    await harness.crypto.setFailure(nil)
    await harness.crypto.setOnOpenPost { await gate.enter() }

    let retryTask = Task { @MainActor in await model.retryPost(item) }
    await gate.awaitEntry()

    NotificationCenter.default.post(
      name: .circleDeleted, object: nil,
      userInfo: ["accountDID": CircleOpenFixtures.accountDID, "spaceURI": CircleOpenFixtures.spaceURI.uriString()]
    )

    await harness.crypto.setOnOpenPost(nil)
    await gate.release()
    await retryTask.value

    #expect(model.items.isEmpty)
    #expect(model.opened.isEmpty)
    #expect(model.retryErrors.isEmpty)
  }
}
