import CatbirdMLSCore
import Foundation
import Testing
@testable import Catbird

@MainActor
private final class SplitAddPauseHarness {
  var completedDirectAdditions: [[String]] = []
  var createInviteLinkCalls = 0
  var membersUpdatedCalls = 0

  private var pausedContinuation: CheckedContinuation<Void, Never>?
  private var enteredContinuation: CheckedContinuation<Void, Never>?

  func pauseStep() async {
    await withCheckedContinuation { continuation in
      pausedContinuation = continuation
      enteredContinuation?.resume()
      enteredContinuation = nil
    }
  }

  func waitUntilPaused() async {
    guard pausedContinuation == nil else { return }
    await withCheckedContinuation { continuation in
      enteredContinuation = continuation
    }
  }

  func resumePausedStep() {
    pausedContinuation?.resume()
    pausedContinuation = nil
  }
}

private struct SplitAddFixture {
  let split: MLSGroupSmartSplitResult
  let context: MLSAddGroupMembersSheet.SplitAddContext
  let directMember: MLSParticipantViewModel
  let scopedMember: MLSParticipantViewModel
}

@Suite("MLSAddGroupMembersSheet")
@MainActor
struct MLSAddGroupMembersSheetTests {
  private let convoID = "11111111-1111-4111-8111-111111111111"

  private func makeInviteLinkInfo(
    url: String = "https://catbird.blue/join#split-add-test"
  ) -> InviteLinkInfo {
    InviteLinkInfo(
      inviteLinkId: "invite-1",
      conversationId: convoID,
      sequencerDid: "did:web:chat.catbird.blue",
      generation: 0,
      createdSeq: 1,
      createdByDid: "did:plc:alice",
      createdByDeviceId: "device-1",
      inviteKeyId: "key-1",
      mode: .open,
      allowedDids: ["did:plc:carol"],
      maxUses: 1,
      useCount: 0,
      expiresAt: nil,
      status: "active",
      createdAt: "2026-12-30T00:00:00Z",
      revokedAt: nil,
      revokedByDid: nil,
      replacedByInviteLinkId: nil,
      inviteUrl: url
    )
  }

  private func makeMixedFixture() -> SplitAddFixture {
    let directMember = MLSParticipantViewModel(
      id: "did:plc:bob",
      handle: "bob.bsky.social",
      displayName: "Bob",
      avatarURL: nil
    )
    let scopedMember = MLSParticipantViewModel(
      id: "did:plc:carol",
      handle: "carol.bsky.social",
      displayName: "Carol",
      avatarURL: nil
    )
    let split = MLSGroupSmartSplitResult(
      directNativeInvite: [directMember.id],
      scopedInviteLink: [scopedMember.id],
      excludedAllowIncomingNone: [],
      excludedBlocked: [],
      bucketByDID: [:]
    )
    let context = MLSAddGroupMembersSheet.SplitAddContext(
      conversationId: convoID,
      groupTitle: "Test Group",
      inviterHandle: "alice.bsky.social",
      selectedProfiles: [
        directMember.id: directMember,
        scopedMember.id: scopedMember
      ]
    )
    return SplitAddFixture(
      split: split,
      context: context,
      directMember: directMember,
      scopedMember: scopedMember
    )
  }

  @Test("Cancelling during direct add keeps completed additions and skips invite link and routing")
  func cancellingDuringDirectAddSkipsInviteLinkAndRouting() async {
    let fixture = makeMixedFixture()
    let linkInfo = makeInviteLinkInfo()
    let harness = SplitAddPauseHarness()

    let task = Task { @MainActor in
      let operations = MLSAddGroupMembersSheet.SplitAddOperations(
        addGroupMembers: { _, memberDids in
          await harness.pauseStep()
          harness.completedDirectAdditions.append(memberDids)
        },
        createInviteLink: { _ in
          harness.createInviteLinkCalls += 1
          return linkInfo
        },
        onMembersUpdated: {
          harness.membersUpdatedCalls += 1
        }
      )
      return await MLSAddGroupMembersSheet.executeSplitAdd(
        fixture.split,
        context: fixture.context,
        operations: operations
      )
    }

    await harness.waitUntilPaused()
    task.cancel()
    harness.resumePausedStep()

    let outcome = await task.value
    #expect(outcome == .cancelled)
    #expect(harness.completedDirectAdditions == [[fixture.directMember.id]])
    #expect(harness.createInviteLinkCalls == 0)
    #expect(harness.membersUpdatedCalls == 0)
  }

  @Test("Cancelling during invite link creation suppresses routing, errors, and dismissal")
  func cancellingDuringInviteLinkCreationSkipsRouting() async {
    let fixture = makeMixedFixture()
    let scopedOnlySplit = MLSGroupSmartSplitResult(
      directNativeInvite: [],
      scopedInviteLink: [fixture.scopedMember.id],
      excludedAllowIncomingNone: [],
      excludedBlocked: [],
      bucketByDID: [:]
    )
    let linkInfo = makeInviteLinkInfo()
    let harness = SplitAddPauseHarness()

    let task = Task { @MainActor in
      let operations = MLSAddGroupMembersSheet.SplitAddOperations(
        addGroupMembers: { _, memberDids in
          harness.completedDirectAdditions.append(memberDids)
        },
        createInviteLink: { _ in
          harness.createInviteLinkCalls += 1
          await harness.pauseStep()
          return linkInfo
        },
        onMembersUpdated: {
          harness.membersUpdatedCalls += 1
        }
      )
      return await MLSAddGroupMembersSheet.executeSplitAdd(
        scopedOnlySplit,
        context: fixture.context,
        operations: operations
      )
    }

    await harness.waitUntilPaused()
    task.cancel()
    harness.resumePausedStep()

    let outcome = await task.value
    #expect(outcome == .cancelled)
    #expect(harness.completedDirectAdditions.isEmpty)
    #expect(harness.createInviteLinkCalls == 1)
    #expect(harness.membersUpdatedCalls == 0)
  }

  @Test("Uncancelled mixed split add completes direct add and produces scoped routing payload")
  func uncancelledMixedSplitAddProducesRoutingPayload() async throws {
    let fixture = makeMixedFixture()
    let linkInfo = makeInviteLinkInfo()
    let expectedLink = try #require(MLSInviteRoutingLink(linkInfo))
    let harness = SplitAddPauseHarness()

    let operations = MLSAddGroupMembersSheet.SplitAddOperations(
      addGroupMembers: { _, memberDids in
        harness.completedDirectAdditions.append(memberDids)
      },
      createInviteLink: { _ in
        harness.createInviteLinkCalls += 1
        return linkInfo
      },
      onMembersUpdated: {
        harness.membersUpdatedCalls += 1
      }
    )

    let outcome = await MLSAddGroupMembersSheet.executeSplitAdd(
      fixture.split,
      context: fixture.context,
      operations: operations
    )

    #expect(harness.completedDirectAdditions == [[fixture.directMember.id]])
    #expect(harness.createInviteLinkCalls == 1)
    #expect(harness.membersUpdatedCalls == 2)
    guard case .routing(let payload) = outcome else {
      Issue.record("Expected .routing outcome, got \(outcome)")
      return
    }
    #expect(payload.inviteLink == expectedLink)
    #expect(payload.directMembers == [fixture.directMember])
    #expect(payload.scopedRecipients == [fixture.scopedMember])
  }
}
