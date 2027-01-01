//
//  CircleMemberListBatchTests.swift
//  CatbirdTests
//
//  Tests for batched member grants/removals, fallback behavior, coalesced
//  parallel key re-wraps, and concurrent Circle launch recovery.
//

import CatbirdMLSCore
import Foundation
import Petrel
import PetrelCatbird
import Testing

@testable import Catbird

@Suite("Circle member list batching and rewrap")
struct CircleMemberListBatchTests {
  @Test(
    "Adding N members to a Circle with M versions runs 1 batch putMembers, M putKeyRecord calls, and 1 Keychain write"
  )
  func batchAddMembersCoalescesUploadsAndKeychainWrites() async throws {
    let harness = CircleKeyHarness()
    try await harness.seed(versions: 1...6)
    await harness.setMembers([KeyFixtures.bob])
    let eve = #did("did:plc:eve")
    let writesBefore = harness.keychain.writeCount

    try await harness.manager.addMembers(
      circle: KeyFixtures.circle,
      dids: [KeyFixtures.carol, KeyFixtures.dave, eve]
    )

    #expect(await harness.transport.addMembersCalls == [[KeyFixtures.carol, KeyFixtures.dave, eve]])
    #expect(await harness.transport.puts.count == 6)
    #expect(harness.keychain.writeCount == writesBefore + 1)
    let roster = await harness.transport.roster
    #expect(roster.contains(KeyFixtures.carol))
    #expect(roster.contains(KeyFixtures.dave))
    #expect(roster.contains(eve))
    #expect(await harness.entry(KeyFixtures.carol)?.settled == true)
    #expect(await harness.entry(KeyFixtures.dave)?.settled == true)
    #expect(await harness.entry(eve)?.settled == true)
  }

  @Test("settle falls back to per-member PDS grants when a batch addMembers call fails")
  func settleFallsBackOnBatchAddFailure() async throws {
    let harness = CircleKeyHarness()
    try await harness.seed(versions: 1...1)
    await harness.setMembers([KeyFixtures.bob])
    await harness.transport.setAddMembersError(CircleError.upstreamUnavailable)
    await harness.transport.setFailingAddMemberDIDs([KeyFixtures.dave.didString()])

    await #expect(throws: CircleError.upstreamUnavailable) {
      try await harness.manager.addMembers(
        circle: KeyFixtures.circle,
        dids: [KeyFixtures.carol, KeyFixtures.dave]
      )
    }

    #expect(await harness.transport.addMembersCalls.count == 1)
    #expect(await harness.transport.roster.contains(KeyFixtures.carol))
    #expect(await harness.entry(KeyFixtures.carol)?.settled == true)
    #expect(await !harness.transport.roster.contains(KeyFixtures.dave))
    #expect(await harness.entry(KeyFixtures.dave)?.settled == false)
  }

  @Test("settle falls back to per-member PDS removals when a batch removeMembers call fails")
  func settleFallsBackOnBatchRemoveFailure() async throws {
    let harness = CircleKeyHarness()
    try await harness.seed(versions: 1...1)
    await harness.setMembers([KeyFixtures.bob, KeyFixtures.carol, KeyFixtures.dave])
    _ = try await harness.crypto.removeCircleMember(
      circleID: CircleKeyHarness.circleID, did: KeyFixtures.bob.didString())
    _ = try await harness.crypto.removeCircleMember(
      circleID: CircleKeyHarness.circleID, did: KeyFixtures.carol.didString())
    await harness.transport.setRemoveMembersError(CircleError.upstreamUnavailable)
    await harness.transport.setFailingRemoveMemberDIDs([KeyFixtures.carol.didString()])

    _ = try await harness.manager.resume(circle: KeyFixtures.circle)

    #expect(await harness.transport.removeMembersCalls.count == 1)
    #expect(await !harness.transport.roster.contains(KeyFixtures.bob))
    #expect(await harness.entry(KeyFixtures.bob)?.settled == true)
    #expect(await harness.transport.roster.contains(KeyFixtures.carol))
    #expect(await harness.entry(KeyFixtures.carol)?.settled == false)
  }

  @Test("Mid-pass rewrap failure flushes completed outcomes to Keychain without clearing historyRewrapPending")
  func rewrapFlushesPartialOutcomesAndPreservesHistoryPendingOnError() async throws {
    let harness = CircleKeyHarness()
    // 5 versions with max concurrency 4 guarantees at least one version completes before version 1 starts and fails.
    try await harness.seed(versions: 1...5)
    await harness.setMembers([KeyFixtures.bob])
    try await harness.store.setPendingRewrap(
      spaceURI: KeyFixtures.space,
      did: KeyFixtures.bob.didString(),
      reason: CircleKeyManager.historyPendingPrefix + "transient"
    )
    let updatedHead = Data(repeating: 0xC3, count: 32)
    await harness.crypto.setOwnerHead(updatedHead)
    await harness.transport.setFailingPutRkeys(["000001"])

    await #expect(throws: CircleError.upstreamUnavailable) {
      try await harness.manager.addMember(circle: KeyFixtures.circle, did: KeyFixtures.dave)
    }

    // Completed versions had their updated owner epoch head flushed to CircleKeyStore.
    let flushedCount = try await (2...5).asyncFilter { version in
      try await harness.store.senderEpochHead(spaceURI: KeyFixtures.space, keyVersion: version) == updatedHead
    }.count
    #expect(flushedCount > 0)
    // History-pending marker remains intact for retry.
    let pending = try await harness.store.pendingRewraps(spaceURI: KeyFixtures.space)
    #expect(
      pending.contains {
        $0.did == KeyFixtures.bob.didString()
          && $0.reason.hasPrefix(CircleKeyManager.historyPendingPrefix)
      }
    )
    #expect(await harness.entry(KeyFixtures.dave)?.settled == false)
  }

  @Test("resumeOwnedCircles resumes multiple owned Circles concurrently while isolating per-Circle errors")
  func resumeOwnedCirclesRunsConcurrentlyAndIsolatesErrors() async throws {
    let circleA = BlueCatbirdCircleDefs.CircleSummary(
      uri: try SpaceRef(uriString: "at:space/did:plc:alice/blue.catbird.circle.encrypted/3resA"),
      circleId: try TID(tidString: "3l7resumecira"),
      name: "Circle A",
      owner: KeyFixtures.owner,
      memberCount: 1,
      muted: nil
    )
    let circleB = BlueCatbirdCircleDefs.CircleSummary(
      uri: try SpaceRef(uriString: "at:space/did:plc:alice/blue.catbird.circle.encrypted/3resB"),
      circleId: try TID(tidString: "3l7resumecirb"),
      name: "Circle B",
      owner: KeyFixtures.owner,
      memberCount: 1,
      muted: nil
    )
    let circleFailing = BlueCatbirdCircleDefs.CircleSummary(
      uri: try SpaceRef(uriString: "at:space/did:plc:alice/blue.catbird.circle.encrypted/3resC"),
      circleId: try TID(tidString: "3l7resumecirc"),
      name: "Circle Failing",
      owner: KeyFixtures.owner,
      memberCount: 1,
      muted: nil
    )

    let crypto = ScriptedCircleCrypto()
    for circle in [circleA, circleB, circleFailing] {
      await crypto.setMembers(circle.circleId.description, [KeyFixtures.bob.didString()])
      await crypto.setCurrentVersion(circle.circleId.description, 1)
    }

    let barrier = RendezvousBarrier(expected: 2)
    let transport = ConcurrentResumeTransport(
      circles: [circleA, circleFailing, circleB],
      failingSpaces: [circleFailing.uri.uriString()],
      barrier: barrier
    )
    let store = CircleKeyStore(accountDID: KeyFixtures.owner.didString(), keychain: InMemoryCircleKeychain())
    let manager = CircleKeyManager(crypto: crypto, store: store, transport: transport, ownerDID: KeyFixtures.owner)
    let service = CircleService(transport: transport, keyManager: manager, crypto: crypto)

    let attention = await service.resumeOwnedCircles()

    #expect(await barrier.peakConcurrent == 2)
    #expect(attention.map(\.circle.uri) == [circleA.uri, circleB.uri])
  }
}

extension Sequence {
  fileprivate func asyncFilter(_ predicate: (Element) async throws -> Bool) async rethrows -> [Element] {
    var result: [Element] = []
    for element in self where try await predicate(element) {
      result.append(element)
    }
    return result
  }
}

private actor ConcurrentResumeTransport: CircleTransport {
  let publicEndpointCallCount: Int = 0
  let circles: [CircleSummary]
  let failingSpaces: Set<String>
  let barrier: RendezvousBarrier
  /// Spaces whose first key read has met the others; later reads don't wait.
  private var metSpaces: Set<String> = []

  init(circles: [CircleSummary], failingSpaces: Set<String>, barrier: RendezvousBarrier) {
    self.circles = circles
    self.failingSpaces = failingSpaces
    self.barrier = barrier
  }

  func listCircles(cursor: String?) async throws -> CircleListPage {
    CircleListPage(circles: circles, cursor: nil)
  }

  func getKeys(space: SpaceRef, sinceVersion: Int?) async throws -> CircleKeysResponse {
    if failingSpaces.contains(space.uriString()) {
      throw CircleError.upstreamUnavailable
    }
    if metSpaces.insert(space.uriString()).inserted { await barrier.arrive() }
    return .testing([], latest: 1, raw: [:])
  }

  func listMembers(space: SpaceRef) async throws -> [CircleMember] {
    if failingSpaces.contains(space.uriString()) {
      throw CircleError.upstreamUnavailable
    }
    return [CircleMember(did: KeyFixtures.bob, read: true, write: true)]
  }

  func createSpace(skey: String, circleId: String, name: String, memberDIDs: [DID]) async throws -> CircleSummary {
    KeyFixtures.circle
  }
  func deleteSpace(space: SpaceRef) async throws {}
  func addMember(space: SpaceRef, did: DID) async throws {}
  func removeMember(space: SpaceRef, did: DID) async throws {}
  func capabilities() async throws -> CircleCapability {
    CircleCapability(enabled: true, protocolRevision: CircleConfiguration.protocolRevision, supportsImages: true)
  }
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
  func activateCircle(space: SpaceRef) async throws -> CircleSummary { KeyFixtures.circle }
  func publishPost(destination: CircleSummary, draft: CirclePostDraft) async throws -> ATProtocolURI {
    throw CircleError.invalidResponse
  }
  func like(post: AppBskyFeedDefs.PostView, circle: CircleSummary) async throws -> ATProtocolURI {
    throw CircleError.invalidResponse
  }
  func deletePost(uri: ATProtocolURI, circle: CircleSummary) async throws {}
  func deleteLike(uri: ATProtocolURI, circle: CircleSummary) async throws {}
}

extension CircleManagementViewModel {
  func addMember(did: DID, includeMissedPosts: Bool = false) async throws {
    let skipped = try await addMembers(dids: [did], includeMissedPosts: includeMissedPosts)
    if let reason = skipped.first {
      throw CircleError.ineligibleMember(reason: reason)
    }
  }
}

extension CircleService {
  func addMember(space: SpaceRef, did: DID) async throws {
    try await addMembers(space: space, dids: [did])
  }

  func addMember(circle: CircleSummary, did: DID, includeMissedPosts: Bool = false) async throws {
    try await addMembers(circle: circle, dids: [did], includeMissedPosts: includeMissedPosts)
  }
}

extension CircleKeyManager {
  func addMember(circle: CircleSummary, did: DID, includeMissedPosts: Bool = false) async throws {
    try await addMembers(circle: circle, dids: [did], includeMissedPosts: includeMissedPosts)
  }
}
