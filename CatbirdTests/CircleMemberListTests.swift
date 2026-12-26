//
//  CircleMemberListTests.swift
//  CatbirdTests
//
//  The owner's member list decides who gets a Circle key. The transport here
//  returns member lists and settings that differ from it; the wraps must not.
//

import CatbirdMLSCore
import Foundation
import Petrel
import PetrelCatbird
import Testing

@testable import Catbird

private let mallory = #did("did:plc:mallory")

@Suite("Circle member list")
struct CircleMemberListTests {
  /// bob and carol are members at v1; the server also lists mallory.
  private func harnessWithExtraAccount() async throws -> CircleKeyHarness {
    let harness = CircleKeyHarness()
    try await harness.seed(versions: 1...1)
    await harness.setMembers([KeyFixtures.bob, KeyFixtures.carol])
    await harness.transport.setRoster([KeyFixtures.bob, KeyFixtures.carol, mallory])
    return harness
  }

  private func wrapsNeverInclude(_ did: DID, _ harness: CircleKeyHarness) async -> Bool {
    await harness.crypto.wraps.allSatisfy { !$0.memberDIDs.contains(did.didString()) }
  }

  // MARK: Accounts only the server lists

  @Test("No wrap goes to an account only the server lists, whatever caused the wrap")
  func serverOnlyAccountNeverGetsAKey() async throws {
    let harness = try await harnessWithExtraAccount()
    try await harness.manager.rotate(circle: KeyFixtures.circle)
    try await harness.manager.addMember(circle: KeyFixtures.circle, did: KeyFixtures.dave)
    try await harness.manager.removeMember(circle: KeyFixtures.circle, did: KeyFixtures.carol)
    // Weekly and owner-epoch wraps, then a queued history wrap.
    try await harness.store.setLastRewrapAt(spaceURI: KeyFixtures.space, date: .distantPast)
    try await harness.manager.reconcileEpochs(circle: KeyFixtures.circle)
    await harness.crypto.setOwnerHead(Data(repeating: 0xB2, count: 32))
    try await harness.manager.reconcileEpochs(circle: KeyFixtures.circle)
    try await harness.store.setPendingRewrap(
      spaceURI: KeyFixtures.space, did: KeyFixtures.bob.didString(), reason: CircleKeyManager.historyPendingPrefix + "x"
    )
    try await harness.manager.retryPendingRewraps(circle: KeyFixtures.circle)

    #expect(await harness.crypto.wraps.count >= 7)
    #expect(await wrapsNeverInclude(mallory, harness))
    // Nor does the app drop them on its own: that is the owner's decision.
    #expect(await harness.transport.roster.contains(mallory))
  }

  @Test("An account the owner did not add is reported, announced once, and removed without a new key")
  func unapprovedAccountIsReportedAndRemoved() async throws {
    let harness = try await harnessWithExtraAccount()
    guard case .verified(let roster) = try await harness.manager.memberListState(circle: KeyFixtures.circle) else {
      Issue.record("expected a verified list")
      return
    }
    #expect(roster.accountsNotAddedByOwner.map(\.did) == [mallory.didString()])
    #expect(roster.accountsNotAddedByOwner.first?.previouslyRemoved == false)
    #expect(
      try await harness.manager.announceUnapproved(circle: KeyFixtures.circle, roster: roster) == [mallory.didString()])
    #expect(try await harness.manager.announceUnapproved(circle: KeyFixtures.circle, roster: roster).isEmpty)

    try await harness.manager.removeUnapproved(circle: KeyFixtures.circle, did: mallory)

    #expect(await harness.transport.events == ["removeMember:did:plc:mallory"])
    #expect(await harness.crypto.changes.isEmpty)
  }

  @Test("A member cannot be taken out through the unapproved path, which replaces no key")
  func removeUnapprovedRefusesMembers() async throws {
    let harness = try await harnessWithExtraAccount()
    await #expect(throws: CircleError.self) {
      try await harness.manager.removeUnapproved(circle: KeyFixtures.circle, did: KeyFixtures.bob)
    }
    #expect(await harness.transport.events.isEmpty)
  }

  // MARK: Removing

  @Test("A removed member the server lists again gets no key from any later wrap")
  func relistedMemberStaysOut() async throws {
    let harness = CircleKeyHarness()
    try await harness.seed(versions: 1...1)
    await harness.setMembers([KeyFixtures.bob, KeyFixtures.carol])
    try await harness.manager.removeMember(circle: KeyFixtures.circle, did: KeyFixtures.bob)
    let before = await harness.crypto.wraps.count

    await harness.transport.setRoster([KeyFixtures.bob, KeyFixtures.carol])
    try await harness.store.setLastRewrapAt(spaceURI: KeyFixtures.space, date: .distantPast)
    try await harness.manager.reconcileEpochs(circle: KeyFixtures.circle)
    try await harness.manager.addMember(circle: KeyFixtures.circle, did: KeyFixtures.dave)

    #expect(await harness.crypto.wraps.count > before)
    #expect(await wrapsNeverInclude(KeyFixtures.bob, harness))
    guard case .verified(let roster) = try await harness.manager.memberListState(circle: KeyFixtures.circle) else {
      Issue.record("expected a verified list")
      return
    }
    #expect(roster.accountsNotAddedByOwner.first?.previouslyRemoved == true)
  }

  @Test("The removal is stored even when nothing can be sent, and finished on the next run")
  func removalSurvivesOfflineStart() async throws {
    let harness = CircleKeyHarness()
    try await harness.seed(versions: 1...1)
    await harness.setMembers([KeyFixtures.bob, KeyFixtures.carol])
    await harness.transport.setGetKeysError(CircleError.upstreamUnavailable)

    await #expect(throws: CircleError.upstreamUnavailable) {
      try await harness.manager.removeMember(circle: KeyFixtures.circle, did: KeyFixtures.bob)
    }
    #expect(await harness.entry(KeyFixtures.bob)?.approved == false)
    #expect(await harness.transport.events.isEmpty)

    await harness.transport.setGetKeysError(nil)
    try await harness.manager.resume(circle: KeyFixtures.circle)
    #expect(await harness.transport.events == ["putKeyRecord:000002", "removeMember:did:plc:bob"])
    #expect(await harness.entry(KeyFixtures.bob)?.settled == true)
    #expect(await wrapsNeverInclude(KeyFixtures.bob, harness))
  }

  // MARK: Adding back

  @Test("Adding someone back starts at a new key unless the owner includes the missed posts", arguments: [false, true])
  func addBack(includeMissedPosts: Bool) async throws {
    let harness = CircleKeyHarness()
    try await harness.seed(versions: 1...1)
    await harness.setMembers([KeyFixtures.bob, KeyFixtures.carol])
    try await harness.manager.removeMember(circle: KeyFixtures.circle, did: KeyFixtures.bob)
    let before = await harness.crypto.wraps.count

    try await harness.manager.addMember(
      circle: KeyFixtures.circle, did: KeyFixtures.bob, includeMissedPosts: includeMissedPosts)

    let versions = await harness.crypto.wraps.dropFirst(before)
      .filter { $0.memberDIDs.contains(KeyFixtures.bob.didString()) }.map(\.keyVersion)
    #expect(Set(versions) == (includeMissedPosts ? [1, 2] : [3]))
    #expect(await harness.transport.roster.contains(KeyFixtures.bob))
  }

  // MARK: Missing members

  @Test("A member the server dropped is reported; restoring grants them and wraps their keys")
  func missingMemberIsRestored() async throws {
    let harness = CircleKeyHarness()
    try await harness.seed(versions: 1...2)
    await harness.setMembers([KeyFixtures.bob, KeyFixtures.carol])
    await harness.transport.setRoster([KeyFixtures.carol])
    guard case .verified(let roster) = try await harness.manager.memberListState(circle: KeyFixtures.circle) else {
      Issue.record("expected a verified list")
      return
    }
    #expect(roster.settledMissing == [KeyFixtures.bob.didString()])

    try await harness.manager.restoreMissing(circle: KeyFixtures.circle, did: KeyFixtures.bob)

    #expect(await harness.transport.roster.contains(KeyFixtures.bob))
    let versions = await harness.crypto.wraps.filter { $0.memberDIDs.contains(KeyFixtures.bob.didString()) }.map(
      \.keyVersion)
    #expect(versions == [2, 1])
  }

  // MARK: Confirmation

  @Test("Confirming replaces the key; everyone turned off leaves the server's list and gets no key")
  func confirmingRejectsAndRekeys() async throws {
    let harness = try await harnessWithExtraAccount()
    await harness.edit { $0.confirmation = .restored }

    try await harness.manager.confirmMembers(
      circle: KeyFixtures.circle,
      CircleMemberConfirmation(
        approved: [KeyFixtures.bob, KeyFixtures.carol], rejected: [mallory], newMembersSeeHistory: false))

    #expect(await harness.transport.events == ["putKeyRecord:000002", "removeMember:did:plc:mallory"])
    #expect(await wrapsNeverInclude(mallory, harness))
    #expect(await harness.crypto.wraps.last?.memberDIDs == [KeyFixtures.bob.didString(), KeyFixtures.carol.didString()])
    #expect(await harness.crypto.list(CircleKeyHarness.circleID).newMembersSeeHistory == false)
  }

  @Test("Accepting everyone still replaces the key")
  func confirmingEveryoneRekeys() async throws {
    let harness = CircleKeyHarness()
    try await harness.seed(versions: 1...1)
    await harness.setMembers([KeyFixtures.bob])
    await harness.edit { $0.confirmation = .noList }

    try await harness.manager.confirmMembers(
      circle: KeyFixtures.circle,
      CircleMemberConfirmation(approved: [KeyFixtures.bob], rejected: [], newMembersSeeHistory: false))

    #expect(await harness.transport.puts.map(\.rkey) == ["000002"])
  }

  @Test("Until the owner confirms, nothing is wrapped, changed on the server, or posted")
  func unconfirmedListStopsKeysAndPosts() async throws {
    let harness = CircleKeyHarness()
    try await harness.seed(versions: 1...1)
    await harness.setMembers([KeyFixtures.bob])
    await harness.edit { $0.confirmation = .restored }

    await #expect(throws: CircleError.memberListNeedsConfirmation) {
      _ = try await harness.manager.keyForPosting(circle: KeyFixtures.circle)
    }
    try await harness.manager.resume(circle: KeyFixtures.circle)
    try await harness.manager.reconcileEpochs(circle: KeyFixtures.circle)
    await #expect(throws: (any Error).self) {
      try await harness.manager.addMember(circle: KeyFixtures.circle, did: KeyFixtures.dave)
    }
    await #expect(throws: (any Error).self) { try await harness.manager.rotate(circle: KeyFixtures.circle) }

    #expect(await harness.crypto.wraps.isEmpty)
    #expect(await harness.transport.events.isEmpty)
    let shown = CircleService.postingKeyError(CircleCryptoError.needsConfirmation(.restored))
    #expect(shown == .memberListNeedsConfirmation)
  }

  // MARK: Unrecorded versions and unreadable lists

  @Test("An unexplained key version is waited for quietly, then the owner can replace it")
  func unrecordedVersionIsReplacedOnRequest() async throws {
    let harness = CircleKeyHarness()
    try await harness.seed(versions: 1...1)
    await harness.setMembers([KeyFixtures.bob])
    let record = try JSONDecoder().decode(
      BlueCatbirdCircleKey.self, from: Data(KeyFixtures.recordJSON(version: 2).utf8))
    await harness.transport.setKeyEntries([
      BlueCatbirdCircleGetKeys.KeyEntry(
        uri: try ATProtocolURI(uriString: "at://did:plc:alice/blue.catbird.circle.key/000002"),
        cid: CIDString(CID.fromDAGCBOR(Data("k2".utf8))), keyVersion: 2, record: record)
    ])

    var roster = try await harness.manager.resume(circle: KeyFixtures.circle)
    #expect(roster.unrecordedKeyVersion == 2)
    #expect(!roster.askOwnerToReplaceKey)
    #expect(await harness.transport.puts.isEmpty)
    await #expect(throws: CircleError.keyChangeUnrecorded) {
      try await harness.manager.addMember(circle: KeyFixtures.circle, did: KeyFixtures.dave)
    }

    await harness.edit { $0.asksToReplaceUnrecordedKey = true }
    try await harness.manager.replaceUnrecordedKey(circle: KeyFixtures.circle)
    roster = try await harness.manager.resume(circle: KeyFixtures.circle)

    #expect(roster.currentKeyVersion == 3)
    #expect(roster.unrecordedKeyVersion == nil)
    #expect(await harness.transport.puts.first?.rkey == "000003")
    #expect(await harness.transport.roster.contains(KeyFixtures.dave))
  }

  @Test("An unreadable list pauses changes but not posting, and never looks verified")
  func unreadableListPausesChangesOnly() async throws {
    let harness = try await harnessWithExtraAccount()
    await harness.crypto.setListError(CircleCryptoError.unavailable("mailbox unreachable"))

    guard case .unverifiable(let lastKnown) = try await harness.manager.memberListState(circle: KeyFixtures.circle)
    else {
      Issue.record("an unreadable list must not look verified")
      return
    }
    #expect(lastKnown.map(\.did) == [KeyFixtures.bob.didString(), KeyFixtures.carol.didString()])
    #expect(try await harness.manager.keyForPosting(circle: KeyFixtures.circle).version == 1)
    await #expect(throws: (any Error).self) {
      try await harness.manager.addMember(circle: KeyFixtures.circle, did: KeyFixtures.dave)
    }
    await #expect(throws: (any Error).self) {
      try await harness.manager.removeMember(circle: KeyFixtures.circle, did: KeyFixtures.bob)
    }
    #expect(await harness.transport.events.isEmpty)
  }

  @Test("A post is never sealed under a key a removed member still has")
  func postingCreatesTheOwedKeyFirst() async throws {
    let harness = CircleKeyHarness()
    try await harness.seed(versions: 1...1)
    await harness.setMembers([KeyFixtures.bob, KeyFixtures.carol])
    _ = try await harness.crypto.removeCircleMember(
      circleID: CircleKeyHarness.circleID, did: KeyFixtures.bob.didString())

    let key = try await harness.manager.keyForPosting(circle: KeyFixtures.circle)

    #expect(key.version == 2)
    #expect(await wrapsNeverInclude(KeyFixtures.bob, harness))
  }
}
