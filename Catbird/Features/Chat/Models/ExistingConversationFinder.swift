import CatbirdMLSCore
import Foundation
import Petrel

/// Reads, without creating anything, the conversations this account already has with a person.
@MainActor
enum ExistingConversationFinder {
  /// The most recently active one-to-one encrypted chat with `peerDID`, found by membership.
  static func encryptedDirect(with peerDID: String, appState: AppState) async -> ExistingDirectConversation? {
    guard appState.isMLSRuntimeAllowed,
          let coordinator = await appState.getOrOpenMLSCoordinator(),
          let rows = try? await coordinator.listConversations(limit: 100)
    else { return nil }

    return await resolveEncryptedDirect(
      with: peerDID,
      selfDID: appState.userDID,
      rows: rows,
      memberCache: coordinator.memberCache,
      fetchMembersBatch: { uncachedIDs in
        await coordinator.listMembersBatch(conversationIds: uncachedIDs)
      }
    )
  }

  /// Resolves the most recently active 1:1 encrypted conversation with `peerDID` by consulting
  /// `memberCache` (and its peer-DID lookup index) first and batch-fetching any uncached rows
  /// concurrently.
  static func resolveEncryptedDirect(
    with peerDID: String,
    selfDID: String,
    rows: [MLSConversationRow],
    memberCache: MLSConversationMemberCache,
    fetchMembersBatch: ([String]) async -> [String: [String]]
  ) async -> ExistingDirectConversation? {
    memberCache.resetIfNeeded(for: selfDID)
    guard MLSConversationMemberCache.normalizedRootDID(peerDID)
      != MLSConversationMemberCache.normalizedRootDID(selfDID)
    else {
      return nil
    }
    guard !rows.isEmpty, !Task.isCancelled else { return nil }

    var uncachedRows: [MLSConversationRow] = []
    for row in rows {
      let version = MLSConversationMemberCache.MemberVersion(row: row)
      if memberCache.members(for: row.conversationId, version: version) == nil {
        uncachedRows.append(row)
      }
    }

    if !uncachedRows.isEmpty {
      guard !Task.isCancelled else { return nil }
      let fetched = await fetchMembersBatch(uncachedRows.map(\.conversationId))
      guard !Task.isCancelled else { return nil }
      for row in uncachedRows {
        if let members = fetched[row.conversationId], !members.isEmpty {
          memberCache.setMembers(
            members,
            for: row.conversationId,
            version: MLSConversationMemberCache.MemberVersion(row: row)
          )
        }
      }
    }

    let indexedConvoIDs = memberCache.conversationIDs(forPeerDID: peerDID)
    guard !indexedConvoIDs.isEmpty else { return nil }

    var candidates: [MLSDirectConversationLookup.Candidate] = []
    candidates.reserveCapacity(indexedConvoIDs.count)
    for row in rows where indexedConvoIDs.contains(row.conversationId) {
      let version = MLSConversationMemberCache.MemberVersion(row: row)
      guard let members = memberCache.members(for: row.conversationId, version: version) else {
        continue
      }
      candidates.append(
        MLSDirectConversationLookup.Candidate(
          conversationID: row.conversationId,
          memberDIDs: members,
          lastActivity: Date(timeIntervalSince1970: TimeInterval(row.updatedAtMs) / 1000)
        )
      )
    }

    return MLSDirectConversationLookup.mostRecent(with: peerDID, selfDID: selfDID, in: candidates)
  }

  /// The Bluesky DM with `peerDID`, as a routing candidate.
  static func blueskyDirect(_ convo: ChatBskyConvoDefs.ConvoView?) -> ExistingDirectConversation? {
    guard let convo else { return nil }
    return ExistingDirectConversation(
      kind: .bluesky, id: convo.id, lastActivity: UnifiedConversation.bluesky(convo).lastActivityDate)
  }

  /// Shows an encrypted chat again if this account had deleted it for itself.
  static func revealIfHidden(_ conversationID: String, accountDID: String) {
    MLSDeletedForMe(accountDID: accountDID).reveal(conversationID)
  }
}
