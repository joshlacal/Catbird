import Foundation
import Testing

@testable import Catbird

@Suite("BlockAccountBatchExecutor")
struct BlockAccountBatchExecutorTests {
  private struct SampleError: LocalizedError {
    let errorDescription: String?
  }

  @Test func primaryActionTitleLeaveVariants() {
    #expect(
      BlockAccountBatchExecutor.primaryActionTitle(
        handle: "alice.bsky.social",
        selection: BlockAccountSelectionSummary(
          selectedMLSCount: 0,
          selectedMutualOwnerRemovalCount: 0,
          selectedMutualLeaveCount: 0
        )
      ) == "Block @alice.bsky.social"
    )

    #expect(
      BlockAccountBatchExecutor.primaryActionTitle(
        handle: "alice.bsky.social",
        selection: BlockAccountSelectionSummary(
          selectedMLSCount: 1,
          selectedMutualOwnerRemovalCount: 0,
          selectedMutualLeaveCount: 0
        )
      ) == "Leave 1 Chat & Block @alice.bsky.social"
    )

    #expect(
      BlockAccountBatchExecutor.primaryActionTitle(
        handle: "alice.bsky.social",
        selection: BlockAccountSelectionSummary(
          selectedMLSCount: 2,
          selectedMutualOwnerRemovalCount: 0,
          selectedMutualLeaveCount: 1
        )
      ) == "Leave 3 Chats & Block @alice.bsky.social"
    )
  }

  @Test func primaryActionTitleOwnerRemovalVariants() {
    #expect(
      BlockAccountBatchExecutor.primaryActionTitle(
        handle: "alice.bsky.social",
        selection: BlockAccountSelectionSummary(
          selectedMLSCount: 0,
          selectedMutualOwnerRemovalCount: 1,
          selectedMutualLeaveCount: 0
        )
      ) == "Remove from 1 Group & Block @alice.bsky.social"
    )

    #expect(
      BlockAccountBatchExecutor.primaryActionTitle(
        handle: "alice.bsky.social",
        selection: BlockAccountSelectionSummary(
          selectedMLSCount: 0,
          selectedMutualOwnerRemovalCount: 2,
          selectedMutualLeaveCount: 0
        )
      ) == "Remove from 2 Groups & Block @alice.bsky.social"
    )
  }

  @Test func primaryActionTitleMixedOwnerRemovalAndLeaveVariants() {
    let oneGroupOneChat = BlockAccountSelectionSummary(
      selectedMLSCount: 1,
      selectedMutualOwnerRemovalCount: 1,
      selectedMutualLeaveCount: 0
    )
    let oneGroupTwoChats = BlockAccountSelectionSummary(
      selectedMLSCount: 1,
      selectedMutualOwnerRemovalCount: 1,
      selectedMutualLeaveCount: 1
    )
    let twoGroupsOneChat = BlockAccountSelectionSummary(
      selectedMLSCount: 0,
      selectedMutualOwnerRemovalCount: 2,
      selectedMutualLeaveCount: 1
    )
    let twoGroupsThreeChats = BlockAccountSelectionSummary(
      selectedMLSCount: 2,
      selectedMutualOwnerRemovalCount: 2,
      selectedMutualLeaveCount: 1
    )

    #expect(
      BlockAccountBatchExecutor.primaryActionTitle(handle: "alice.bsky.social", selection: oneGroupOneChat)
        == "Remove from 1 Group, Leave 1 Chat & Block @alice.bsky.social"
    )
    #expect(
      BlockAccountBatchExecutor.primaryActionTitle(handle: "alice.bsky.social", selection: oneGroupTwoChats)
        == "Remove from 1 Group, Leave 2 Chats & Block @alice.bsky.social"
    )
    #expect(
      BlockAccountBatchExecutor.primaryActionTitle(handle: "alice.bsky.social", selection: twoGroupsOneChat)
        == "Remove from 2 Groups, Leave 1 Chat & Block @alice.bsky.social"
    )
    #expect(
      BlockAccountBatchExecutor.primaryActionTitle(handle: "alice.bsky.social", selection: twoGroupsThreeChats)
        == "Remove from 2 Groups, Leave 3 Chats & Block @alice.bsky.social"
    )
  }

  @Test func deduplicatedMemberCountsCollapsesDeviceCredentials() {
    let membersByConversationID = [
      "mls-1": [
        "did:plc:alice#device-1",
        "did:plc:alice#device-2",
        "did:plc:bob#device-1"
      ],
      "mls-2": [
        "did:plc:carol",
        "did:plc:carol"
      ]
    ]
    let counts = membersByConversationID.mapValues {
      BlockAccountMLSMembershipVerifier.normalizedMemberSet(from: $0).count
    }
    #expect(counts["mls-1"] == 2)
    #expect(counts["mls-2"] == 1)
  }

  @Test func mlsTitleAndSubtitleFormatting() {
    #expect(BlockAccountBatchExecutor.mlsConversationTitle("  Design Team  ") == "Design Team")
    #expect(BlockAccountBatchExecutor.mlsConversationTitle("   ") == "Secure Chat")
    #expect(BlockAccountBatchExecutor.mlsConversationTitle(nil) == "Secure Chat")

    #expect(BlockAccountBatchExecutor.mlsConversationSubtitle(memberCount: 1) == "1 member · Encrypted")
    #expect(BlockAccountBatchExecutor.mlsConversationSubtitle(memberCount: 4) == "4 members · Encrypted")
    #expect(BlockAccountBatchExecutor.mlsConversationSubtitle(memberCount: 0) == "Encrypted")
    #expect(BlockAccountBatchExecutor.mlsConversationSubtitle(memberCount: nil) == "Encrypted")
    #expect(
      BlockAccountBatchExecutor.mlsConversationSubtitle(
        memberCount: nil,
        isVerificationUnavailable: true
      ) == "Encrypted · Membership couldn’t be verified"
    )
  }
}

extension BlockAccountBatchExecutorTests {
  @Test func executeSucceedsAcrossMLSAndMutualGroupsAndCallsConfirmBlock() async {
    var leftMLS: [String] = []
    var removedGroups: [String] = []
    var leftGroups: [String] = []
    var confirmCalls = 0

    let result = await BlockAccountBatchExecutor.execute(
      mlsTargets: [
        BlockAccountMLSTarget(conversationID: "mls-1", title: "Encrypted DM")
      ],
      mutualGroupTargets: [
        BlockAccountMutualGroupTarget(convoID: "grp-owned", title: "Owned Group", isViewerOwner: true),
        BlockAccountMutualGroupTarget(convoID: "grp-member", title: "Member Group", isViewerOwner: false)
      ],
      actions: BlockAccountBatchActions(
        hasMLSCoordinator: true,
        leaveMLS: { id in leftMLS.append(id) },
        removeGroupMember: { id in removedGroups.append(id) },
        leaveMutualGroup: { id in
          leftGroups.append(id)
          return .success
        },
        confirmBlock: {
          confirmCalls += 1
          return true
        }
      )
    )

    #expect(leftMLS == ["mls-1"])
    #expect(removedGroups == ["grp-owned"])
    #expect(leftGroups == ["grp-member"])
    #expect(confirmCalls == 1)
    #expect(result.succeededMLSIDs == ["mls-1"])
    #expect(result.succeededGroupIDs == ["grp-owned", "grp-member"])
    #expect(result.failures.isEmpty)
    #expect(result.didBlock)
  }

  @Test func executeStopsBeforeBlockOnPartialFailureAndPreservesSucceededIDs() async {
    var confirmCalls = 0

    let result = await BlockAccountBatchExecutor.execute(
      mlsTargets: [
        BlockAccountMLSTarget(conversationID: "mls-ok", title: "Good Chat"),
        BlockAccountMLSTarget(conversationID: "mls-fail", title: "Broken Chat")
      ],
      mutualGroupTargets: [
        BlockAccountMutualGroupTarget(convoID: "grp-ok", title: "OK Group", isViewerOwner: false),
        BlockAccountMutualGroupTarget(convoID: "grp-lock", title: "Locked Group", isViewerOwner: false),
        BlockAccountMutualGroupTarget(convoID: "grp-err", title: "Owned Err", isViewerOwner: true)
      ],
      actions: BlockAccountBatchActions(
        hasMLSCoordinator: true,
        leaveMLS: { id in
          if id == "mls-fail" {
            throw SampleError(errorDescription: "network timeout")
          }
        },
        removeGroupMember: { _ in
          throw SampleError(errorDescription: "permission denied")
        },
        leaveMutualGroup: { id in
          id == "grp-lock" ? .ownerMustLockFirst : .success
        },
        confirmBlock: {
          confirmCalls += 1
          return true
        }
      )
    )

    #expect(confirmCalls == 0)
    #expect(!result.didBlock)
    #expect(result.succeededMLSIDs == ["mls-ok"])
    #expect(result.succeededGroupIDs == ["grp-ok"])
    #expect(result.failures.count == 3)
    #expect(result.failures[0].hasPrefix("Broken Chat:"))
    #expect(result.failures[1].hasPrefix("Locked Group:"))
    #expect(result.failures[2].hasPrefix("Owned Err:"))
  }

  @Test func executeReportsMissingMLSCoordinatorWithoutBlocking() async {
    var confirmCalls = 0

    let result = await BlockAccountBatchExecutor.execute(
      mlsTargets: [
        BlockAccountMLSTarget(conversationID: "mls-1", title: "Secret Chat")
      ],
      mutualGroupTargets: [],
      actions: BlockAccountBatchActions(
        hasMLSCoordinator: false,
        leaveMLS: { _ in },
        removeGroupMember: { _ in },
        leaveMutualGroup: { _ in .success },
        confirmBlock: {
          confirmCalls += 1
          return true
        }
      )
    )

    #expect(confirmCalls == 0)
    #expect(!result.didBlock)
    #expect(result.succeededMLSIDs.isEmpty)
    #expect(result.failures.count == 1)
    #expect(result.failures[0].hasPrefix("Secret Chat:"))
  }

  @Test func executeWithEmptyTargetsCallsConfirmBlockDirectly() async {
    var confirmCalls = 0

    let result = await BlockAccountBatchExecutor.execute(
      mlsTargets: [],
      mutualGroupTargets: [],
      actions: BlockAccountBatchActions(
        hasMLSCoordinator: false,
        leaveMLS: { _ in },
        removeGroupMember: { _ in },
        leaveMutualGroup: { _ in .failure },
        confirmBlock: {
          confirmCalls += 1
          return true
        }
      )
    )

    #expect(confirmCalls == 1)
    #expect(result.didBlock)
    #expect(result.failures.isEmpty)
  }

  @Test func executeBlockOnlyIssuesNoChatActions() async {
    var leftMLS: [String] = []
    var removedGroups: [String] = []
    var leftGroups: [String] = []
    var confirmCalls = 0

    let result = await BlockAccountBatchExecutor.executeBlockOnly(
      actions: BlockAccountBatchActions(
        hasMLSCoordinator: true,
        leaveMLS: { id in leftMLS.append(id) },
        removeGroupMember: { id in removedGroups.append(id) },
        leaveMutualGroup: { id in
          leftGroups.append(id)
          return .success
        },
        confirmBlock: {
          confirmCalls += 1
          return true
        }
      )
    )

    #expect(leftMLS.isEmpty)
    #expect(removedGroups.isEmpty)
    #expect(leftGroups.isEmpty)
    #expect(confirmCalls == 1)
    #expect(result.didBlock)
    #expect(result.succeededMLSIDs.isEmpty)
    #expect(result.succeededGroupIDs.isEmpty)
    #expect(result.failures.isEmpty)
  }

  @Test func executePropagatesBlockFailureWhileKeepingLeftChatIDs() async {
    let result = await BlockAccountBatchExecutor.execute(
      mlsTargets: [
        BlockAccountMLSTarget(conversationID: "mls-1", title: "Encrypted DM")
      ],
      mutualGroupTargets: [],
      actions: BlockAccountBatchActions(
        hasMLSCoordinator: true,
        leaveMLS: { _ in },
        removeGroupMember: { _ in },
        leaveMutualGroup: { _ in .success },
        confirmBlock: { false }
      )
    )

    #expect(result.succeededMLSIDs == ["mls-1"])
    #expect(result.failures.isEmpty)
    #expect(!result.didBlock)
  }
}
