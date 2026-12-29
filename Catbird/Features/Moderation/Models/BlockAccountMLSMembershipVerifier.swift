import CatbirdMLSCore
import Foundation

enum BlockAccountMLSMembershipState: Equatable, Sendable {
  case verified(memberCount: Int)
  case verificationUnavailable
}

struct BlockAccountMLSReconciliationResult: Equatable, Sendable {
  let conversations: [MLSConversationModel]
  let membershipStates: [String: BlockAccountMLSMembershipState]
  let verifiedMemberCounts: [String: Int]
  let verifiedConversationIDs: Set<String>
  let unverifiedConversationIDs: Set<String>
  let preselectedConversationIDs: Set<String>
  let isVerificationUnavailable: Bool

  static let empty = BlockAccountMLSReconciliationResult(
    conversations: [],
    membershipStates: [:],
    verifiedMemberCounts: [:],
    verifiedConversationIDs: [],
    unverifiedConversationIDs: [],
    preselectedConversationIDs: [],
    isVerificationUnavailable: false
  )
}

enum BlockAccountMLSMembershipVerifier {
  /// Resolves candidate encrypted conversations from either the caller-supplied list or
  /// the fetched `affectedConversations` source, then verifies current membership against
  /// normalized account IDs returned by `listMembersBatch`.
  static func resolveAndVerify(
    suppliedConversations: [MLSConversationModel]?,
    providedCount: Int?,
    targetDID: String,
    fetchAffectedConversations: () async -> [MLSConversationModel]?,
    fetchMembersBatch: ([String]) async -> [String: [String]]?
  ) async -> BlockAccountMLSReconciliationResult {
    if let supplied = suppliedConversations {
      guard !supplied.isEmpty else { return .empty }
      let membersByID = await fetchMembersBatch(uniqueConversationIDs(from: supplied))
      return reconcile(
        candidates: supplied,
        targetDID: targetDID,
        membersByConversationID: membersByID
      )
    }

    if let providedCount, providedCount == 0 {
      return .empty
    }

    guard let fetched = await fetchAffectedConversations() else {
      return BlockAccountMLSReconciliationResult(
        conversations: [],
        membershipStates: [:],
        verifiedMemberCounts: [:],
        verifiedConversationIDs: [],
        unverifiedConversationIDs: [],
        preselectedConversationIDs: [],
        isVerificationUnavailable: (providedCount ?? 0) > 0
      )
    }

    guard !fetched.isEmpty else { return .empty }
    let membersByID = await fetchMembersBatch(uniqueConversationIDs(from: fetched))
    return reconcile(
      candidates: fetched,
      targetDID: targetDID,
      membersByConversationID: membersByID
    )
  }

  /// Verifies current membership for `candidates` using normalized root DIDs from `listMembersBatch`.
  /// - Confirmed non-members (e.g. former senders who left) are excluded.
  /// - Missing or failed membership lookups are kept unselected and marked `.verificationUnavailable`.
  static func reconcile(
    candidates: [MLSConversationModel],
    targetDID: String,
    membersByConversationID: [String: [String]]?
  ) -> BlockAccountMLSReconciliationResult {
    let normalizedTarget = MLSConversationMemberCache.normalizedRootDID(targetDID)
    var seenIDs = Set<String>()
    var keptConversations: [MLSConversationModel] = []
    var states: [String: BlockAccountMLSMembershipState] = [:]
    var memberCounts: [String: Int] = [:]
    var verifiedIDs = Set<String>()
    var unverifiedIDs = Set<String>()

    for convo in candidates {
      let convoID = convo.conversationID
      guard seenIDs.insert(convoID).inserted else { continue }

      guard let rawMembers = membersByConversationID?[convoID] else {
        keptConversations.append(convo)
        states[convoID] = .verificationUnavailable
        unverifiedIDs.insert(convoID)
        continue
      }

      let uniqueNormalizedMembers = normalizedMemberSet(from: rawMembers)
      if !normalizedTarget.isEmpty && uniqueNormalizedMembers.contains(normalizedTarget) {
        keptConversations.append(convo)
        states[convoID] = .verified(memberCount: uniqueNormalizedMembers.count)
        memberCounts[convoID] = uniqueNormalizedMembers.count
        verifiedIDs.insert(convoID)
      }
    }

    return BlockAccountMLSReconciliationResult(
      conversations: keptConversations,
      membershipStates: states,
      verifiedMemberCounts: memberCounts,
      verifiedConversationIDs: verifiedIDs,
      unverifiedConversationIDs: unverifiedIDs,
      preselectedConversationIDs: verifiedIDs,
      isVerificationUnavailable: !unverifiedIDs.isEmpty
    )
  }

  private static func normalizedMemberSet(from rawMembers: [String]) -> Set<String> {
    Set(
      rawMembers
        .map(MLSConversationMemberCache.normalizedRootDID)
        .filter { !$0.isEmpty }
    )
  }

  private static func uniqueConversationIDs(from conversations: [MLSConversationModel]) -> [String] {
    var seen = Set<String>()
    return conversations.compactMap { convo in
      seen.insert(convo.conversationID).inserted ? convo.conversationID : nil
    }
  }
}
