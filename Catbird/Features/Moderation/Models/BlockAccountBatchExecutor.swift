import CatbirdMLS
import CatbirdMLSCore
import Foundation
import Petrel

struct BlockAccountSelectionSummary: Equatable, Sendable {
  let selectedMLSCount: Int
  let selectedMutualOwnerRemovalCount: Int
  let selectedMutualLeaveCount: Int

  var totalSelectedLeaveCount: Int {
    selectedMLSCount + selectedMutualLeaveCount
  }

  var totalSelectedActionCount: Int {
    selectedMLSCount + selectedMutualOwnerRemovalCount + selectedMutualLeaveCount
  }
}

struct BlockAccountMLSTarget: Equatable, Sendable {
  let conversationID: String
  let title: String
}

struct BlockAccountMutualGroupTarget: Equatable, Sendable {
  let convoID: String
  let title: String
  let isViewerOwner: Bool
}

struct BlockAccountBatchActions {
  let hasMLSCoordinator: Bool
  let leaveMLS: (String) async throws -> Void
  let removeGroupMember: (String) async throws -> Void
  let leaveMutualGroup: (String) async -> ChatManager.LeaveConversationResult
  let confirmBlock: () async -> Bool
}

struct BlockAccountBatchResult: Equatable, Sendable {
  let succeededMLSIDs: Set<String>
  let succeededGroupIDs: Set<String>
  let failures: [String]
  let didBlock: Bool
}

enum BlockAccountBatchExecutor {
  static func executeBlockOnly(actions: BlockAccountBatchActions) async -> BlockAccountBatchResult {
    let didBlock = await actions.confirmBlock()
    return BlockAccountBatchResult(
      succeededMLSIDs: [],
      succeededGroupIDs: [],
      failures: [],
      didBlock: didBlock
    )
  }

  static func execute(
    mlsTargets: [BlockAccountMLSTarget],
    mutualGroupTargets: [BlockAccountMutualGroupTarget],
    actions: BlockAccountBatchActions
  ) async -> BlockAccountBatchResult {
    let mlsOutcome = await executeMLSLeaves(targets: mlsTargets, actions: actions)
    let groupOutcome = await executeMutualGroupUpdates(targets: mutualGroupTargets, actions: actions)
    let failures = mlsOutcome.failures + groupOutcome.failures

    guard failures.isEmpty else {
      return BlockAccountBatchResult(
        succeededMLSIDs: mlsOutcome.succeededIDs,
        succeededGroupIDs: groupOutcome.succeededIDs,
        failures: failures,
        didBlock: false
      )
    }

    let didBlock = await actions.confirmBlock()
    return BlockAccountBatchResult(
      succeededMLSIDs: mlsOutcome.succeededIDs,
      succeededGroupIDs: groupOutcome.succeededIDs,
      failures: [],
      didBlock: didBlock
    )
  }

  private static func executeMLSLeaves(
    targets: [BlockAccountMLSTarget],
    actions: BlockAccountBatchActions
  ) async -> (succeededIDs: Set<String>, failures: [String]) {
    guard !targets.isEmpty else { return ([], []) }

    guard actions.hasMLSCoordinator else {
      let reason = ChatFailureMessage.text(
        for: MlsError.ContextNotInitialized(message: ""),
        context: .leaveChat
      )
      return ([], targets.map { "\($0.title): \(reason)" })
    }

    var succeededIDs = Set<String>()
    var failures: [String] = []
    for target in targets {
      do {
        try await actions.leaveMLS(target.conversationID)
        succeededIDs.insert(target.conversationID)
      } catch {
        let reason = ChatFailureMessage.text(for: error, context: .leaveChat)
        failures.append("\(target.title): \(reason)")
      }
    }
    return (succeededIDs, failures)
  }

  private static func executeMutualGroupUpdates(
    targets: [BlockAccountMutualGroupTarget],
    actions: BlockAccountBatchActions
  ) async -> (succeededIDs: Set<String>, failures: [String]) {
    guard !targets.isEmpty else { return ([], []) }

    var succeededIDs = Set<String>()
    var failures: [String] = []
    for target in targets {
      if target.isViewerOwner {
        do {
          try await actions.removeGroupMember(target.convoID)
          succeededIDs.insert(target.convoID)
        } catch {
          let reason = UserFacingError.message(for: error, action: "remove this member")
          failures.append("\(target.title): \(reason)")
        }
      } else {
        let result = await actions.leaveMutualGroup(target.convoID)
        if let failureMessage = mutualGroupLeaveFailureMessage(for: result, title: target.title) {
          failures.append(failureMessage)
        } else {
          succeededIDs.insert(target.convoID)
        }
      }
    }
    return (succeededIDs, failures)
  }

  private static func mutualGroupLeaveFailureMessage(
    for result: ChatManager.LeaveConversationResult,
    title: String
  ) -> String? {
    switch result {
    case .success:
      return nil
    case .ownerMustLockFirst:
      let reason = String(
        localized: "You must lock this group before leaving because you are the owner.",
        comment: "Error when group owner attempts to leave without locking the group."
      )
      return "\(title): \(reason)"
    case .failure:
      let reason = String(
        localized: "Couldn’t leave this group. Try again.",
        comment: "Error when leaving a mutual group chat fails."
      )
      return "\(title): \(reason)"
    }
  }
}

extension BlockAccountBatchExecutor {
  static func primaryActionTitle(handle: String, selection: BlockAccountSelectionSummary) -> String {
    if selection.totalSelectedActionCount == 0 {
      return String(
        localized: "Block @\(handle)",
        comment: "Destructive button to block an account without leaving chats — variable is the user's handle."
      )
    }
    if selection.selectedMutualOwnerRemovalCount > 0 && selection.totalSelectedLeaveCount > 0 {
      return mixedActionTitle(
        handle: handle,
        ownerRemovalCount: selection.selectedMutualOwnerRemovalCount,
        leaveCount: selection.totalSelectedLeaveCount
      )
    }
    if selection.selectedMutualOwnerRemovalCount > 0 {
      return ownerRemovalActionTitle(handle: handle, count: selection.selectedMutualOwnerRemovalCount)
    }
    return leaveChatsActionTitle(handle: handle, count: selection.totalSelectedLeaveCount)
  }

  private static func mixedActionTitle(
    handle: String,
    ownerRemovalCount: Int,
    leaveCount: Int
  ) -> String {
    switch (ownerRemovalCount, leaveCount) {
    case (1, 1):
      return String(
        localized: "Remove from 1 Group, Leave 1 Chat & Block @\(handle)",
        comment:
          "Destructive batch button removing from 1 owned group, leaving 1 chat, and blocking — variable is handle."
      )
    case (1, _):
      return String(
        localized: "Remove from 1 Group, Leave \(leaveCount) Chats & Block @\(handle)",
        comment:
          "Destructive batch button removing from 1 owned group, leaving multiple chats, and blocking — variables are leave count and handle."
      )
    case (_, 1):
      return String(
        localized: "Remove from \(ownerRemovalCount) Groups, Leave 1 Chat & Block @\(handle)",
        comment:
          "Destructive batch button removing from multiple owned groups, leaving 1 chat, and blocking — variables are removal count and handle."
      )
    default:
      return String(
        localized: "Remove from \(ownerRemovalCount) Groups, Leave \(leaveCount) Chats & Block @\(handle)",
        comment:
          "Destructive batch button removing from multiple owned groups, leaving multiple chats, and blocking — variables are counts and handle."
      )
    }
  }

  private static func ownerRemovalActionTitle(handle: String, count: Int) -> String {
    if count == 1 {
      return String(
        localized: "Remove from 1 Group & Block @\(handle)",
        comment: "Destructive batch button removing from 1 group and blocking — variable is the user's handle."
      )
    }
    return String(
      localized: "Remove from \(count) Groups & Block @\(handle)",
      comment: "Destructive batch button removing from multiple groups and blocking — variables are count and handle."
    )
  }

  private static func leaveChatsActionTitle(handle: String, count: Int) -> String {
    if count == 1 {
      return String(
        localized: "Leave 1 Chat & Block @\(handle)",
        comment: "Destructive batch button leaving 1 chat and blocking — variable is the user's handle."
      )
    }
    return String(
      localized: "Leave \(count) Chats & Block @\(handle)",
      comment: "Destructive batch button leaving multiple chats and blocking — variables are count and handle."
    )
  }

  static func mlsConversationTitle(_ rawTitle: String?) -> String {
    if let title = rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
      return title
    }
    return String(localized: "Secure Chat", comment: "Fallback title for an unnamed encrypted chat")
  }

  static func mlsConversationSubtitle(
    memberCount: Int?,
    isVerificationUnavailable: Bool = false
  ) -> String {
    if isVerificationUnavailable {
      return String(
        localized: "Encrypted · Membership couldn’t be verified",
        comment: "Encrypted conversation subtitle when current membership verification is unavailable."
      )
    }
    if let count = memberCount, count > 0 {
      if count == 1 {
        return String(
          localized: "1 member · Encrypted",
          comment: "Encrypted conversation subtitle for 1 member."
        )
      }
      return String(
        localized: "\(count) members · Encrypted",
        comment: "Encrypted conversation subtitle — variable is member count."
      )
    }
    return String(
      localized: "Encrypted",
      comment: "Encrypted conversation subtitle when member count is unavailable."
    )
  }

  static func deduplicatedMemberCounts(membersByConversationID: [String: [String]]) -> [String: Int] {
    var counts: [String: Int] = [:]
    for (convoID, memberDIDs) in membersByConversationID {
      let uniqueRoots = Set(
        memberDIDs
          .map(MLSConversationMemberCache.normalizedRootDID)
          .filter { !$0.isEmpty }
      )
      counts[convoID] = uniqueRoots.count
    }
    return counts
  }
}
