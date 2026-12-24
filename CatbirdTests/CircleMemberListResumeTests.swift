//
//  CircleMemberListResumeTests.swift
//  CatbirdTests
//
//  A member change that stopped between two steps is finished by the next run.
//

import CatbirdMLSCore
import Foundation
import Petrel
import PetrelCatbird
import Testing

@testable import Catbird

@Suite("Circle member changes resume")
struct CircleMemberListResumeTests {
  @Test("A key that was written but not read back is recorded on the next run, not written twice")
  func writtenKeyIsRecordedOnResume() async throws {
    let harness = CircleKeyHarness()
    try await harness.seed(versions: 1...1)
    await harness.setMembers([KeyFixtures.bob])
    await harness.crypto.setRecordError(CircleCryptoError.unavailable("mailbox"))
    await #expect(throws: (any Error).self) { try await harness.manager.rotate(circle: KeyFixtures.circle) }
    #expect(await harness.crypto.list(CircleKeyHarness.circleID).currentKeyVersion == 1)

    await harness.crypto.setRecordError(nil)
    let roster = try await harness.manager.resume(circle: KeyFixtures.circle)

    #expect(roster.currentKeyVersion == 2)
    #expect(roster.uncommittedKeyVersion == nil)
    #expect(await harness.transport.puts.map(\.rkey) == ["000002"])
  }

  @Test("A key that never reached the server is created again under the same version")
  func unsentKeyIsCreatedAgain() async throws {
    let harness = CircleKeyHarness()
    try await harness.seed(versions: 1...1)
    await harness.setMembers([KeyFixtures.bob])
    await harness.transport.setPutKeyRecordError(CircleError.upstreamUnavailable)
    await #expect(throws: CircleError.upstreamUnavailable) {
      try await harness.manager.rotate(circle: KeyFixtures.circle)
    }

    await harness.transport.setPutKeyRecordError(nil)
    let roster = try await harness.manager.resume(circle: KeyFixtures.circle)

    #expect(roster.currentKeyVersion == 2)
    #expect(await harness.transport.puts.map(\.rkey) == ["000002"])
    #expect(try await harness.store.latestVersion(spaceURI: KeyFixtures.space) == 2)
  }

  @Test("An existing record at the next version is never overwritten")
  func takenVersionIsAConflict() async throws {
    let harness = CircleKeyHarness()
    try await harness.seed(versions: 1...1)
    await harness.setMembers([KeyFixtures.bob])
    // The key listing lags; the owner's own server already has version 2.
    let taken = FixedKeyRecordTransport(base: harness.transport, recordJSON: KeyFixtures.recordJSON(version: 2))
    let manager = CircleKeyManager(
      crypto: harness.crypto, store: harness.store, transport: taken, ownerDID: KeyFixtures.owner)

    await #expect(throws: CircleError.keyVersionConflict) { try await manager.rotate(circle: KeyFixtures.circle) }

    #expect(await harness.transport.puts.isEmpty)
    #expect(try await harness.store.latestVersion(spaceURI: KeyFixtures.space) == 1)
  }

  @Test("A grant that failed is repeated with its keys on the next run")
  func failedGrantIsResumed() async throws {
    let harness = CircleKeyHarness()
    try await harness.seed(versions: 1...2)
    await harness.setMembers([KeyFixtures.bob])
    await harness.transport.setAddMemberError(CircleError.upstreamUnavailable)
    await #expect(throws: CircleError.upstreamUnavailable) {
      try await harness.manager.addMember(circle: KeyFixtures.circle, did: KeyFixtures.dave)
    }
    #expect(await harness.transport.puts.isEmpty)

    await harness.transport.setAddMemberError(nil)
    let roster = try await harness.manager.resume(circle: KeyFixtures.circle)

    #expect(roster.members.allSatisfy { $0.settled })
    #expect(await harness.transport.roster.contains(KeyFixtures.dave))
    let versions = await harness.crypto.wraps.filter { $0.memberDIDs.contains(KeyFixtures.dave.didString()) }.map(
      \.keyVersion)
    #expect(Set(versions) == [1, 2])
  }

  @Test("A lost device's key is replaced on the next run without asking")
  func owedKeyIsCreatedOnResume() async throws {
    let harness = CircleKeyHarness()
    try await harness.seed(versions: 1...1)
    await harness.setMembers([KeyFixtures.bob])
    await harness.edit { $0.requiredKeyVersion = 2 }

    try await harness.manager.resume(circle: KeyFixtures.circle)

    #expect(await harness.transport.puts.map(\.rkey) == ["000002"])
    #expect(await harness.crypto.wraps.map(\.memberDIDs) == [[KeyFixtures.bob.didString()]])
  }

  // MARK: Writing an existing version again

  /// bob and carol have v1; bob's keys cannot be looked up now.
  private func harnessWithUnreachableMember() async throws -> CircleKeyHarness {
    let harness = CircleKeyHarness()
    try await harness.seed(versions: 1...1)
    await harness.setMembers([KeyFixtures.bob, KeyFixtures.carol])
    await harness.crypto.setExclusions([KeyFixtures.bob.didString(): "directory unreachable"])
    return harness
  }

  @Test("The weekly wrap is not written while it would drop a member, and is written once it would not")
  func weeklyWrapKeepsCoveredMembers() async throws {
    let harness = try await harnessWithUnreachableMember()
    try await harness.store.setLastRewrapAt(spaceURI: KeyFixtures.space, date: .distantPast)

    await #expect(throws: CircleError.upstreamUnavailable) {
      try await harness.manager.reconcileEpochs(circle: KeyFixtures.circle)
    }
    #expect(await harness.transport.puts.isEmpty)
    // Bob still has the version: nothing is queued for them.
    #expect(try await harness.store.pendingRewraps(spaceURI: KeyFixtures.space).isEmpty)

    await harness.crypto.setExclusions([:])
    try await harness.manager.reconcileEpochs(circle: KeyFixtures.circle)
    #expect(await harness.transport.puts.map(\.rkey) == ["000001"])
  }

  @Test("Adding someone waits rather than dropping another member from an existing version")
  func addWaitsForUnreachableMember() async throws {
    let harness = try await harnessWithUnreachableMember()

    await #expect(throws: CircleError.upstreamUnavailable) {
      try await harness.manager.addMember(circle: KeyFixtures.circle, did: KeyFixtures.dave)
    }
    #expect(await harness.transport.puts.isEmpty)
    #expect(await harness.entry(KeyFixtures.dave)?.settled == false)

    await harness.crypto.setExclusions([:])
    let roster = try await harness.manager.resume(circle: KeyFixtures.circle)
    #expect(roster.members.allSatisfy { $0.settled })
    #expect(await harness.transport.puts.map(\.rkey) == ["000001"])
  }

  @Test("A member without any encryption keys does not hold up the others")
  func memberWithoutKeysDoesNotBlock() async throws {
    let harness = try await harnessWithUnreachableMember()
    await harness.crypto.setExclusions([KeyFixtures.bob.didString(): CircleKeyManager.noPublishedEpoch])

    try await harness.manager.addMember(circle: KeyFixtures.circle, did: KeyFixtures.dave)

    #expect(await harness.transport.puts.map(\.rkey) == ["000001"])
  }

  @Test("A member an earlier wrap left out does not hold up the others")
  func memberLeftOutEarlierDoesNotBlock() async throws {
    let harness = try await harnessWithUnreachableMember()
    try await harness.manager.rotate(circle: KeyFixtures.circle)
    await harness.edit { $0.newMembersSeeHistory = true }
    try await harness.store.setLastRewrapAt(spaceURI: KeyFixtures.space, date: .distantPast)

    try await harness.manager.reconcileEpochs(circle: KeyFixtures.circle)

    #expect(await harness.transport.puts.map(\.rkey).allSatisfy { $0 == "000002" })
    #expect(await harness.transport.puts.count >= 2)
  }
}

/// `base`, except that the owner's server already holds `recordJSON` at every
/// key version asked for.
private struct FixedKeyRecordTransport: CircleTransport {
  let base: KeyRecordingCircleTransport
  let recordJSON: String

  func getKeyRecord(space: SpaceRef, rkey: String) async throws -> CircleStoredKeyRecord? {
    CircleStoredKeyRecord(recordJSON: recordJSON, cid: nil)
  }
  func getKeys(space: SpaceRef, sinceVersion: Int?) async throws -> CircleKeysResponse {
    try await base.getKeys(space: space, sinceVersion: sinceVersion)
  }
  func putKeyRecord(space: SpaceRef, rkey: String, recordJSON: String) async throws -> ATProtocolURI {
    try await base.putKeyRecord(space: space, rkey: rkey, recordJSON: recordJSON)
  }
  func listMembers(space: SpaceRef) async throws -> [CircleMember] { try await base.listMembers(space: space) }

  var publicEndpointCallCount: Int { get async { 0 } }
  func createSpace(skey: String, circleId: String, name: String, memberDIDs: [DID]) async throws -> CircleSummary {
    KeyFixtures.circle
  }
  func deleteSpace(space: SpaceRef) async throws {}
  func addMember(space: SpaceRef, did: DID) async throws {}
  func removeMember(space: SpaceRef, did: DID) async throws {}
  func capabilities() async throws -> CircleCapability { try await base.capabilities() }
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
