//
//  CircleMemberListScreenTests.swift
//  CatbirdTests
//
//  The owner's member list on the management screen and in the launch run.
//

import CatbirdMLSCore
import Foundation
import Petrel
import PetrelCatbird
import Testing

@testable import Catbird

@Suite("Circle member list on the management screen", .serialized)
@MainActor
struct CircleMemberListScreenTests {
  private func loaded(_ harness: EncryptedManagementHarness) async -> CircleManagementViewModel {
    let model = harness.model()
    await model.loadMembers()
    return model
  }

  @Test("Rows come from the owner's list; accounts only the server lists are notices, not rows")
  func rowsAndNotices() async throws {
    let harness = EncryptedManagementHarness()
    try await harness.seedV1()
    await harness.setMembers([EncryptedManagementHarness.bob, EncryptedManagementHarness.carol])
    await harness.transport.setRoster(
      EncryptedManagementHarness.encryptedCircle.uri,
      [EncryptedManagementHarness.carol, EncryptedManagementHarness.dave])

    let model = await loaded(harness)

    #expect(model.members == [EncryptedManagementHarness.bob, EncryptedManagementHarness.carol])
    #expect(model.accountsNotAdded.map(\.did) == [EncryptedManagementHarness.dave.didString()])
    #expect(model.missingMembers == [EncryptedManagementHarness.bob])
    let attention = CircleAttention(
      circle: EncryptedManagementHarness.encryptedCircle, roster: try #require(model.verifiedRoster))
    #expect(attention.isNeeded)
    #expect(attention.alertMessage == nil)

    await model.removeFromServerList(did: EncryptedManagementHarness.dave)
    await model.restoreMember(did: EncryptedManagementHarness.bob)

    #expect(model.accountsNotAdded.isEmpty)
    #expect(model.missingMembers.isEmpty)
    #expect(model.state == .complete)
  }

  @Test("The confirmation starts from the saved list; server-only accounts start turned off")
  func confirmationProposal() async throws {
    let harness = EncryptedManagementHarness()
    try await harness.seedV1()
    await harness.setMembers([EncryptedManagementHarness.bob, EncryptedManagementHarness.carol])
    await harness.transport.setRoster(
      EncryptedManagementHarness.encryptedCircle.uri,
      [EncryptedManagementHarness.carol, EncryptedManagementHarness.dave])
    await harness.edit { $0.confirmation = .restored }

    let model = await loaded(harness)
    let roster = try #require(model.rosterToConfirm)
    let entries = CircleConfirmationEntry.entries(for: roster)

    #expect(
      entries.map(\.did) == [
        EncryptedManagementHarness.bob, EncryptedManagementHarness.carol, EncryptedManagementHarness.dave
      ])
    #expect(entries.map(\.standing) == [.notOnServer, .onBothLists, .onlyOnServer])
    #expect(
      entries.filter(\.startsIncluded).map(\.did) == [EncryptedManagementHarness.bob, EncryptedManagementHarness.carol])
    #expect(!model.canChangeMembers)

    let included = Set(entries.filter(\.startsIncluded).map(\.id))
    #expect(await model.confirmMembers(including: included, newMembersSeeHistory: true))

    #expect(model.rosterToConfirm == nil)
    #expect(model.members == [EncryptedManagementHarness.bob, EncryptedManagementHarness.carol])
    #expect(
      Set(await harness.transport.roster(EncryptedManagementHarness.encryptedCircle.uri)) == [
        EncryptedManagementHarness.bob, EncryptedManagementHarness.carol
      ])
  }

  @Test("With only the server's list left, everyone on it is shown turned on")
  func confirmationWithoutSavedList() async throws {
    let harness = EncryptedManagementHarness()
    await harness.transport.setRoster(
      EncryptedManagementHarness.encryptedCircle.uri, [EncryptedManagementHarness.bob, EncryptedManagementHarness.dave])

    let model = await loaded(harness)
    let entries = CircleConfirmationEntry.entries(for: try #require(model.rosterToConfirm))

    #expect(entries.map(\.did) == [EncryptedManagementHarness.bob, EncryptedManagementHarness.dave])
    #expect(entries.allSatisfy { $0.standing == .nothingToCompare && $0.startsIncluded })
  }

  @Test("Nothing is said about the members before the list was read and confirmed")
  func membersAreKnownOnlyAfterConfirmation() async throws {
    let harness = EncryptedManagementHarness()
    await harness.transport.setRoster(
      EncryptedManagementHarness.encryptedCircle.uri, [EncryptedManagementHarness.bob])

    let model = harness.model()
    #expect(model.isLoadingMembers)
    #expect(!model.membersAreKnown)

    await model.loadMembers()
    #expect(!model.isLoadingMembers)
    #expect(model.members.isEmpty)
    #expect(!model.membersAreKnown)

    #expect(
      await model.confirmMembers(
        including: [EncryptedManagementHarness.bob.didString()], newMembersSeeHistory: false))
    #expect(model.membersAreKnown)
    #expect(model.members == [EncryptedManagementHarness.bob])
  }

  @Test("The owner is asked to re-key only once the wait is over")
  func rekeyPrompt() async throws {
    let harness = EncryptedManagementHarness()
    try await harness.seedV1()
    await harness.setMembers([EncryptedManagementHarness.bob])
    _ = try await harness.transport.putKeyRecord(
      space: EncryptedManagementHarness.encryptedCircle.uri, rkey: "000002",
      recordJSON: KeyFixtures.recordJSON(version: 2, circleID: EncryptedManagementHarness.circleID)
    )
    let model = await loaded(harness)
    #expect(!model.asksForNewKey)

    await harness.edit { $0.asksToReplaceUnrecordedKey = true }
    await model.loadMemberList()
    #expect(model.asksForNewKey)

    await model.replaceKeyNow()
    #expect(!model.asksForNewKey)
    #expect(await harness.crypto.list(EncryptedManagementHarness.circleID).currentKeyVersion == 3)
  }

  @Test("The launch run finishes open changes and announces a new account once")
  func launchRun() async throws {
    let harness = EncryptedManagementHarness()
    try await harness.seedV1()
    await harness.setMembers([EncryptedManagementHarness.bob, EncryptedManagementHarness.carol])
    _ = try await harness.crypto.removeCircleMember(
      circleID: EncryptedManagementHarness.circleID, did: EncryptedManagementHarness.carol.didString())
    await harness.transport.setRoster(
      EncryptedManagementHarness.encryptedCircle.uri,
      [EncryptedManagementHarness.bob, EncryptedManagementHarness.carol, EncryptedManagementHarness.dave])
    await harness.transport.setCircles([
      EncryptedManagementHarness.encryptedCircle, EncryptedManagementHarness.plaintextCircle
    ])

    let first = await harness.service.resumeOwnedCircles()
    let second = await harness.service.resumeOwnedCircles()

    #expect(first.map(\.notAddedByOwner) == [[EncryptedManagementHarness.dave.didString()]])
    #expect(first.first?.alertMessage != nil)
    #expect(second.first?.alertMessage == nil)
    #expect(second.first?.isNeeded == true)
    #expect(
      await harness.transport.roster(EncryptedManagementHarness.encryptedCircle.uri) == [
        EncryptedManagementHarness.bob, EncryptedManagementHarness.dave
      ])
    #expect(await harness.transport.keyReasons.count == 1)
  }

  @Test("The launch run also gives a member waiting for their keys access again, and reports the Circle if it can't")
  func launchRunRefreshesAccess() async throws {
    let harness = EncryptedManagementHarness()
    try await harness.seedV1()
    await harness.setMembers([EncryptedManagementHarness.bob])
    await harness.transport.setCircles([EncryptedManagementHarness.encryptedCircle])
    try await harness.store.setPendingRewrap(
      spaceURI: EncryptedManagementHarness.encryptedCircle.uri.uriString(),
      did: EncryptedManagementHarness.bob.didString(), reason: "epoch chain changed since last wrap")

    await harness.crypto.setWrapError(CircleCryptoError.unavailable("offline"))
    #expect(await harness.service.resumeOwnedCircles().count == 1)
    #expect(await harness.transport.keyReasons.isEmpty)

    await harness.crypto.setWrapError(nil)
    #expect(await harness.service.resumeOwnedCircles().count == 1)
    #expect(await harness.transport.keyReasons.count == 1)
    #expect(await harness.crypto.wraps.last?.memberDIDs == [EncryptedManagementHarness.bob.didString()])
  }
}
