import CatbirdMLSCore
import Foundation
import OSLog
import Petrel

// MARK: - New Member Keys

extension CircleKeyManager {
  /// Rule 6 for one member at a time: wraps every version a member may read
  /// again once the keys they publish differ from the ones they had at the last
  /// such wrap, or when that wrap is not on record. A head is remembered only
  /// after it was read, and only for members the wrap then reached, so a member
  /// whose keys change meanwhile, or could not be looked up, is tried again.
  func rewrapForChangedMembers(circle: CircleSummary, roster: CircleRoster, view: ServerView) async throws {
    guard memberHead != nil else { return }
    let space = circle.uri.uriString()
    let members = roster.members.filter { $0.approved && $0.settled && $0.did != ownerDID.didString() }
    let known = try await store.memberHeads(spaceURI: space)
    let current = Set(members.map(\.did))
    if known.keys.contains(where: { !current.contains($0) }) {
      try await store.update(spaceURI: space) { $0.keepMemberHeads(of: current) }
    }
    let heads = await publishedHeads(of: members.map(\.did))
    let changed = members.filter { member in heads[member.did].map { $0 != known[member.did] } ?? false }
    guard let from = changed.map(\.historyFrom).min() else { return }
    logger.info("Circles: wrapping again for \(changed.count) members with new keys")
    let reached = try await rewrap(
      circle: circle, from: from, current: roster.currentKeyVersion, skipping: nil, view: view,
      reason: from == roster.currentKeyVersion ? "memberEpochRotated" : nil)
    let settled = heads.filter { reached.contains($0.key) }
    try await store.update(spaceURI: space) { batch in
      for (did, head) in settled { batch.setMemberHead(did: did, head: head) }
    }
  }

  /// The epoch heads `dids` publish now. Accounts that publish none, or whose
  /// record can't be read at the moment, are left out.
  private func publishedHeads(of dids: [String]) async -> [String: Data] {
    guard let memberHead else { return [:] }
    let logger = self.logger
    return await withTaskGroup(of: (String, Data?).self) { group in
      for did in dids {
        group.addTask {
          do {
            return (did, try await memberHead(try DID(didString: did)))
          } catch {
            logger.info("Circles: could not check a member's published keys: \(error.localizedDescription)")
            return (did, nil)
          }
        }
      }
      var heads: [String: Data] = [:]
      for await (did, head) in group {
        if let head { heads[did] = head }
      }
      return heads
    }
  }
}
