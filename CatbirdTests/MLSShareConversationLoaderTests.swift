import CatbirdMLSCore
import Foundation
import Testing

@testable import Catbird

@Suite("MLS Share Conversation Loader Tests")
@MainActor
struct MLSShareConversationLoaderTests {
  private let accountA = "did:plc:accountaaaaaaaaaaaaaaaaa"
  private let accountB = "did:plc:accountbbbbbbbbbbbbbbbbb"
  private let peerAlice = "did:plc:aliceaaaaaaaaaaaaaaaaaaa"
  private let peerBob = "did:plc:bobbbbbbbbbbbbbbbbbbbbbb"

  private let convoID1 = "11111111-1111-4111-8111-111111111111"
  private let convoID2 = "22222222-2222-4222-8222-222222222222"
  private let convoID3 = "33333333-3333-4333-8333-333333333333"

  @Test("Collapses a legacy group alias and passes only canonical rows to cachedOrFetchMembers")
  func canonicalizesAndDeduplicatesRows() async {
    let valid1 = makeRow(id: convoID1, groupByte: 0x01, title: "Valid One")
    let alias1 = makeRow(id: String(repeating: "01", count: 16), groupByte: 0x01, title: "Legacy Alias")
    let rawOnly = makeRow(id: String(repeating: "02", count: 16), groupByte: 0x02, title: "Raw Only")
    let malformed = makeRow(id: "NOT-A-VALID-UUID", groupByte: 0x03, title: "Malformed")
    let valid2 = makeRow(id: convoID2, groupByte: 0x04, title: "Valid Two")

    var requestedLimit: UInt32?
    var memberFetchRowIDs: [String] = []
    let loader = MLSShareConversationLoader(initiallyLoading: true)

    await loader.load(
      expectedUserDID: accountA,
      currentUserDID: { self.accountA },
      isValidOrigin: { true },
      dependencies: makeDependencies(
        listConversations: { limit in
          requestedLimit = limit
          return [alias1, valid1, rawOnly, malformed, valid2]
        },
        cachedOrFetchMembers: { rows in
          memberFetchRowIDs = rows.map(\.conversationId)
          return [
            self.convoID1: [self.accountA, self.peerAlice],
            self.convoID2: [self.accountA, self.peerBob]
          ]
        }
      )
    )

    #expect(requestedLimit == 100)
    #expect(loader.isLoading == false)
    #expect(loader.conversations.map(\.conversationID) == [convoID1, convoID2])
    #expect(memberFetchRowIDs == [convoID1, convoID2])
  }

  @Test("Fails closed when a group has multiple canonical rows", arguments: [false, true])
  func failsClosedOnAmbiguousIdentityRows(repeatID: Bool) async {
    let rowA = makeRow(id: convoID1, groupByte: 0x01)
    let rowB = makeRow(id: repeatID ? convoID1 : convoID2, groupByte: 0x01)
    let healthy = makeRow(id: convoID3, groupByte: 0x04)
    var memberFetchCalled = false
    let loader = MLSShareConversationLoader(initiallyLoading: true)

    await loader.load(
      expectedUserDID: accountA,
      currentUserDID: { self.accountA },
      isValidOrigin: { true },
      dependencies: makeDependencies(
        listConversations: { _ in [rowA, rowB, healthy] },
        cachedOrFetchMembers: { _ in
          memberFetchCalled = true
          return [:]
        }
      )
    )

    #expect(loader.isLoading == false)
    #expect(loader.conversations.isEmpty)
    #expect(loader.participants.isEmpty)
    #expect(memberFetchCalled == false)
  }

  @Test("Filters out hidden conversations via MLSDeletedForMe and keeps revealed ones")
  func filtersHiddenConversations() async {
    let defaults = freshDefaults()
    let deletedAt = Date(timeIntervalSince1970: 2_000)
    let deletedStore = MLSDeletedForMe(accountDID: accountA, defaults: defaults, now: { deletedAt })
    deletedStore.hide(convoID1)
    deletedStore.hide(convoID2)

    let hiddenRow = makeRow(id: convoID1, groupByte: 0x01, updatedAtMs: 1_500_000)
    let revealedRow = makeRow(id: convoID2, groupByte: 0x02, updatedAtMs: 2_500_000)
    let normalRow = makeRow(id: convoID3, groupByte: 0x03, updatedAtMs: 1_000_000)

    var memberFetchRowIDs: [String] = []
    let loader = MLSShareConversationLoader(initiallyLoading: true)
    await loader.load(
      expectedUserDID: accountA,
      currentUserDID: { self.accountA },
      isValidOrigin: { true },
      dependencies: makeDependencies(
        defaults: defaults,
        now: { deletedAt },
        listConversations: { _ in [hiddenRow, revealedRow, normalRow] },
        cachedOrFetchMembers: { rows in
          memberFetchRowIDs = rows.map(\.conversationId)
          return [:]
        }
      )
    )

    #expect(loader.conversations.map(\.conversationID) == [convoID2, convoID3])
    #expect(memberFetchRowIDs == [convoID2, convoID3])
  }

  @Test("Renders cached profiles immediately and clears isLoading before background enrichment completes")
  func rendersCachedImmediatelyAndEnrichesProgressively() async throws {
    let row = makeRow(id: convoID1, groupByte: 0x01)
    let aliceAvatar = try #require(URL(string: "https://cdn.example/alice.jpg"))
    let bobAvatar = try #require(URL(string: "https://cdn.example/bob.jpg"))
    let cachedAlice = MLSProfileEnricher.ProfileData(
      did: peerAlice, handle: "alice.bsky.social", displayName: "Alice", avatarURL: aliceAvatar
    )
    let enrichedBob = MLSProfileEnricher.ProfileData(
      did: peerBob, handle: "bob.bsky.social", displayName: "Bob", avatarURL: bobAvatar
    )

    var continuation: CheckedContinuation<[String: MLSProfileEnricher.ProfileData], Never>?
    var requestedRefreshDIDs: [String] = []
    var ensureAccount: String?
    let loader = MLSShareConversationLoader(initiallyLoading: true)

    await loader.load(
      expectedUserDID: accountA,
      currentUserDID: { self.accountA },
      isValidOrigin: { true },
      dependencies: makeDependencies(
        listConversations: { _ in [row] },
        cachedOrFetchMembers: { _ in [self.convoID1: [self.peerAlice, self.peerBob]] },
        getCachedProfiles: { _ in [self.peerAlice: cachedAlice] },
        didsNeedingRefresh: { _ in [self.peerBob] },
        ensureProfiles: { dids, userDID in
          requestedRefreshDIDs = dids
          ensureAccount = userDID
          return await withCheckedContinuation { continuation = $0 }
        }
      )
    )

    #expect(loader.isLoading == false)
    let initial = try #require(loader.participants[convoID1])
    #expect(initial.map(\.handle) == ["alice.bsky.social", "bobbbbbbbbbbbbbbbbbbbbbb"])
    #expect(initial[0].displayName == "Alice")
    #expect(initial[1].displayName == nil)

    await Task.yield()
    #expect(requestedRefreshDIDs == [peerBob])
    #expect(ensureAccount == accountA)

    try #require(continuation).resume(returning: [peerBob: enrichedBob])
    await loader.enrichmentTask?.value

    let updated = try #require(loader.participants[convoID1])
    #expect(updated.map(\.handle) == ["alice.bsky.social", "bob.bsky.social"])
    #expect(updated.map(\.displayName) == ["Alice", "Bob"])
    #expect(updated.map(\.avatarURL) == [aliceAvatar, bobAvatar])
  }

  @Test("Skips network enrichment when warm cache reports no stale DIDs")
  func warmCacheSkipsNetworkEnrichment() async {
    let row = makeRow(id: convoID1, groupByte: 0x01)
    let cachedAlice = MLSProfileEnricher.ProfileData(
      did: peerAlice, handle: "alice.bsky.social", displayName: "Alice", avatarURL: nil
    )
    var ensureProfilesCalled = false
    let loader = MLSShareConversationLoader(initiallyLoading: true)

    await loader.load(
      expectedUserDID: accountA,
      currentUserDID: { self.accountA },
      isValidOrigin: { true },
      dependencies: makeDependencies(
        listConversations: { _ in [row] },
        cachedOrFetchMembers: { _ in [self.convoID1: [self.peerAlice]] },
        getCachedProfiles: { _ in [self.peerAlice: cachedAlice] },
        ensureProfiles: { _, _ in
          ensureProfilesCalled = true
          return [:]
        }
      )
    )

    #expect(loader.isLoading == false)
    #expect(loader.enrichmentTask == nil)
    #expect(ensureProfilesCalled == false)
  }

  @Test("Discards in-flight enrichment and cancels cleanly on account switch")
  func discardsEnrichmentOnAccountSwitch() async throws {
    let row = makeRow(id: convoID1, groupByte: 0x01)
    var activeAccountDID = accountA
    var continuation: CheckedContinuation<[String: MLSProfileEnricher.ProfileData], Never>?
    let loader = MLSShareConversationLoader(initiallyLoading: true)

    await loader.load(
      expectedUserDID: accountA,
      currentUserDID: { activeAccountDID },
      isValidOrigin: { true },
      dependencies: makeDependencies(
        listConversations: { _ in [row] },
        cachedOrFetchMembers: { _ in [self.convoID1: [self.peerBob]] },
        didsNeedingRefresh: { _ in [self.peerBob] },
        ensureProfiles: { _, _ in
          await withCheckedContinuation { continuation = $0 }
        }
      )
    )

    await Task.yield()
    activeAccountDID = accountB

    let bobProfile = MLSProfileEnricher.ProfileData(
      did: peerBob, handle: "bob.bsky.social", displayName: "Bob", avatarURL: nil
    )
    try #require(continuation).resume(returning: [peerBob: bobProfile])
    await loader.enrichmentTask?.value

    let finalParticipants = try #require(loader.participants[convoID1])
    #expect(finalParticipants[0].displayName == nil)
    #expect(finalParticipants[0].handle == "bobbbbbbbbbbbbbbbbbbbbbb")
  }

  @Test("Explicit cancel prevents in-flight enrichment from mutating participants")
  func explicitCancelDiscardsEnrichment() async throws {
    let row = makeRow(id: convoID1, groupByte: 0x01)
    var continuation: CheckedContinuation<[String: MLSProfileEnricher.ProfileData], Never>?
    let loader = MLSShareConversationLoader(initiallyLoading: true)

    await loader.load(
      expectedUserDID: accountA,
      currentUserDID: { self.accountA },
      isValidOrigin: { true },
      dependencies: makeDependencies(
        listConversations: { _ in [row] },
        cachedOrFetchMembers: { _ in [self.convoID1: [self.peerBob]] },
        didsNeedingRefresh: { _ in [self.peerBob] },
        ensureProfiles: { _, _ in
          await withCheckedContinuation { continuation = $0 }
        }
      )
    )

    await Task.yield()
    let task = loader.enrichmentTask
    loader.cancel()
    #expect(loader.enrichmentTask == nil)

    let bobProfile = MLSProfileEnricher.ProfileData(
      did: peerBob, handle: "bob.bsky.social", displayName: "Bob", avatarURL: nil
    )
    try #require(continuation).resume(returning: [peerBob: bobProfile])
    await task?.value

    let finalParticipants = try #require(loader.participants[convoID1])
    #expect(finalParticipants[0].displayName == nil)
  }

  @Test("Clears loading state gracefully when listConversations throws")
  func resilientOnCoordinatorFailure() async {
    struct StubError: Error {}
    let loader = MLSShareConversationLoader(initiallyLoading: true)

    await loader.load(
      expectedUserDID: accountA,
      currentUserDID: { self.accountA },
      isValidOrigin: { true },
      dependencies: makeDependencies(listConversations: { _ in throw StubError() })
    )

    #expect(loader.isLoading == false)
    #expect(loader.conversations.isEmpty)
    #expect(loader.participants.isEmpty)
    #expect(loader.didFail)

    await loader.load(
      expectedUserDID: accountA,
      currentUserDID: { self.accountA },
      isValidOrigin: { true },
      dependencies: makeDependencies()
    )
    #expect(!loader.didFail, "Finding no chats isn't a failure")
  }
}

// MARK: - Chats Waiting on a Request

extension MLSShareConversationLoaderTests {
  @Test("Leaves out chats still waiting on a request")
  func excludesPendingRequests() async {
    let accepted = makeRow(id: convoID1, groupByte: 0x01)
    let pending = makeRow(id: convoID2, groupByte: 0x02)
    var memberFetchRowIDs: [String] = []
    let loader = MLSShareConversationLoader(initiallyLoading: true)
    var dependencies = makeDependencies(
      listConversations: { _ in [accepted, pending] },
      cachedOrFetchMembers: { rows in
        memberFetchRowIDs = rows.map(\.conversationId)
        return [:]
      }
    )
    dependencies.pendingRequestConversationIDs = { [self.convoID2] }

    await loader.load(
      expectedUserDID: accountA,
      currentUserDID: { self.accountA },
      isValidOrigin: { true },
      dependencies: dependencies
    )

    #expect(loader.conversations.map(\.conversationID) == [convoID1])
    #expect(memberFetchRowIDs == [convoID1])
  }

  @Test("Offers no chats when the requests can't be read")
  func unreadableRequests() async {
    let row = makeRow(id: convoID1, groupByte: 0x01)
    let loader = MLSShareConversationLoader(initiallyLoading: true)
    var dependencies = makeDependencies(listConversations: { _ in [row] })
    dependencies.pendingRequestConversationIDs = { throw URLError(.cannotConnectToHost) }

    await loader.load(
      expectedUserDID: accountA,
      currentUserDID: { self.accountA },
      isValidOrigin: { true },
      dependencies: dependencies
    )

    #expect(loader.conversations.isEmpty)
    #expect(loader.didFail)
  }

  @Test(
    "Only unanswered, declined and closed requests keep a chat out",
    arguments: [
      ("incoming_pending", true), ("incomingPending", true), ("outgoing_pending", true),
      ("declined", true), ("closed", true), ("accepted", false), ("", false)
    ])
  func requestConsent(_ consent: String, blocks: Bool) {
    #expect(MLSShareConversationLoader.blocksSending(consent) == blocks)
  }
}

// MARK: - Test Fixtures

extension MLSShareConversationLoaderTests {
  private func makeRow(
    id: String,
    groupByte: UInt8,
    title: String? = nil,
    updatedAtMs: Int64 = 1_000_000
  ) -> MLSConversationRow {
    MLSConversationRow(
      conversationId: id,
      groupId: Data(repeating: groupByte, count: 16),
      generation: 1,
      epoch: 1,
      lastSeq: 1,
      sequencerDid: accountA,
      spaceUri: nil,
      title: title,
      unreadCount: 0,
      updatedAtMs: updatedAtMs
    )
  }

  private func freshDefaults() -> UserDefaults {
    let suite = "MLSShareConversationLoaderTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite) ?? .standard
    defaults.removePersistentDomain(forName: suite)
    return defaults
  }

  private typealias ProfileMap = [String: MLSProfileEnricher.ProfileData]

  private func makeDependencies(
    defaults: UserDefaults? = nil,
    now: @escaping @Sendable () -> Date = Date.init,
    listConversations: @escaping @MainActor @Sendable (UInt32) async throws -> [MLSConversationRow] = { _ in [] },
    cachedOrFetchMembers: @escaping @MainActor @Sendable ([MLSConversationRow]) async -> [String: [String]] = { _ in
      [:]
    },
    getCachedProfiles: @escaping @MainActor @Sendable ([String]) async -> ProfileMap = { _ in [:] },
    didsNeedingRefresh: @escaping @MainActor @Sendable ([String]) async -> [String] = { _ in [] },
    ensureProfiles: @escaping @MainActor @Sendable ([String], String) async -> ProfileMap = { _, _ in [:] }
  ) -> MLSShareConversationLoader.Dependencies {
    let storeDefaults = defaults ?? freshDefaults()
    return MLSShareConversationLoader.Dependencies(
      listConversations: listConversations,
      cachedOrFetchMembers: cachedOrFetchMembers,
      getCachedProfiles: getCachedProfiles,
      didsNeedingRefresh: didsNeedingRefresh,
      ensureProfiles: ensureProfiles,
      makeDeletedForMe: { MLSDeletedForMe(accountDID: $0, defaults: storeDefaults, now: now) }
    )
  }
}
