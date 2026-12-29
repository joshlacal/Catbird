import CatbirdMLSCore
import Foundation
import OSLog
import Petrel
import PetrelCatbird

/// What the owner's device knows about who is in one of their Circles.
enum CircleMemberListState: Sendable {
  /// The list was read, verified and compared with the server's.
  case verified(CircleRoster)
  /// The owner has to confirm who is in the Circle; `members` is the proposal.
  case needsConfirmation(CircleRoster)
  /// The list could not be read now. `lastKnown` is for display only: it says
  /// nothing about the server's list.
  case unverifiable(lastKnown: [CircleRosterMember])
}

/// The owner's answer to "who is in this Circle?".
struct CircleMemberConfirmation: Equatable, Sendable {
  let approved: [DID]
  /// Accounts the owner was shown and turned off.
  let rejected: [DID]
  let newMembersSeeHistory: Bool
}

/// The owner's member flows. Each one records the decision first and then runs
/// `finish`, which does whatever the approved list still needs: a new key
/// version, a grant or removal on the server, older versions for someone who
/// was just added. A step that fails is picked up by the next `finish`, on this
/// device or another one.
extension CircleKeyManager {
  /// The server's side of a Circle, read under the manager's queue. It is only
  /// ever compared with, or narrowed by, the approved list.
  struct ServerView: Sendable {
    /// Without the owner.
    var members: [DID]
    var highestKeyVersion: UInt64

    var memberDIDs: [String] { members.map { $0.didString() } }

    mutating func noteKeyVersion(_ version: UInt64) { highestKeyVersion = max(highestKeyVersion, version) }
  }

  /// The list after `finish`, and the members whose server change failed.
  struct Finished: Sendable {
    let roster: CircleRoster
    var failures: [String: any Error] = [:]
    /// The key version `finish` created, if one was owed.
    var createdKeyVersion: UInt64?

    /// Throws when the change about `did` did not get through.
    func throwFailure(of did: DID) throws {
      if let error = failures[did.didString()] { throw error }
      if roster.unrecordedKeyVersion != nil,
        roster.members.contains(where: { $0.did == did.didString() && !$0.settled })
      {
        throw CircleError.keyChangeUnrecorded
      }
    }
  }

  // MARK: - Reading

  /// Reads the member list and what differs on the server. Changes nothing.
  func memberListState(circle: CircleSummary) async throws -> CircleMemberListState {
    try await serialized(circle: circle) {
      try self.requireOwner(circle)
      do {
        let roster = try await self.roster(circle: circle, view: try await self.serverView(circle))
        return roster.needsConfirmation == nil ? .verified(roster) : .needsConfirmation(roster)
      } catch {
        self.logger.notice(
          "Circles: member list unavailable (\(String(describing: type(of: error)), privacy: .public))")
        let known = try? await self.crypto.cachedCircleMembers(circleID: circle.circleId.description)
        return .unverifiable(lastKnown: known ?? [])
      }
    }
  }

  /// Whether the owner still has to confirm the list. Reads the list only, not
  /// the server's keys or members. Throws when it cannot be read.
  func needsMemberConfirmation(circle: CircleSummary) async throws -> Bool {
    do {
      return try await roster(circle: circle, view: ServerView(members: [], highestKeyVersion: 0))
        .needsConfirmation != nil
    } catch CircleCryptoError.needsConfirmation {
      return true
    }
  }

  /// Accounts the server lists that the owner did not add and has not been told
  /// about on this device.
  func announceUnapproved(circle: CircleSummary, roster: CircleRoster) async throws -> [String] {
    try await store.announceUnapproved(
      spaceURI: circle.uri.uriString(), dids: roster.accountsNotAddedByOwner.map(\.did))
  }

  // MARK: - Changing

  /// The first key of a Circle this device just created: `members` become the
  /// approved list, `v1` is wrapped to them, then each is granted on the server.
  /// Repeated after a failure it finishes what the stored list still needs.
  func createCircle(_ circle: CircleSummary, members: [DID]) async throws {
    try await serialized(circle: circle) {
      try self.requireOwner(circle)
      let view = ServerView(members: [], highestKeyVersion: 0)
      if try await self.roster(circle: circle, view: view).needsConfirmation == nil {
        try await self.finishAll(
          circle: circle, view: try await self.serverView(circle), reason: "created", for: members)
        return
      }
      try await self.confirm(
        circle: circle, view: view,
        CircleMemberConfirmation(approved: members, rejected: [], newMembersSeeHistory: true))
      try await self.finishAll(circle: circle, view: view, reason: "created", for: members)
    }
  }

  /// Stores the owner's confirmed list, replaces the key, and takes everyone
  /// they turned off out of the server's list.
  func confirmMembers(circle: CircleSummary, _ confirmation: CircleMemberConfirmation) async throws {
    try await serialized(circle: circle) {
      try self.requireOwner(circle)
      let view = try await self.serverView(circle)
      try await self.confirm(circle: circle, view: view, confirmation)
      try await self.finishAll(
        circle: circle, view: view, reason: view.highestKeyVersion == 0 ? "created" : "manualRotation",
        for: confirmation.approved + confirmation.rejected)
    }
  }

  /// Adds `did`, or adds them back. `includeMissedPosts` matters only for
  /// someone removed earlier: it also lets them read what was posted meanwhile.
  /// Whether earlier posts are visible otherwise follows the Circle's setting.
  func addMember(circle: CircleSummary, did: DID, includeMissedPosts: Bool = false) async throws {
    try await addMembers(circle: circle, dids: [did], includeMissedPosts: includeMissedPosts)
  }

  /// Adds everyone in `dids` in a single serialized roster + key re-wrap pass.
  /// When `verifiedEligible` is `true`, the caller has already verified
  /// recipient eligibility for `dids` in a batch check.
  func addMembers(
    circle: CircleSummary, dids: [DID], includeMissedPosts: Bool = false, verifiedEligible: Bool = false
  ) async throws {
    var seen: Set<String> = []
    let unique = dids.filter { seen.insert($0.didString()).inserted }
    guard !unique.isEmpty else { return }
    try await serialized(circle: circle) {
      try self.requireOwner(circle)
      if !verifiedEligible {
        let ineligible = try await self.firstIneligibleRecipient(in: unique)
        if let ineligible {
          throw CircleError.ineligibleMember(
            reason: CircleManagementCopy.ineligibleMember(handle: ineligible.didString()))
        }
      }
      for did in unique {
        _ = try await self.crypto.approveCircleMember(
          circleID: circle.circleId.description, did: did.didString(), includeMissedPosts: includeMissedPosts)
      }
      let finished = try await self.finish(circle: circle, reason: "memberAdded")
      for did in unique { try finished.throwFailure(of: did) }
    }
  }

  /// Checks `dids` with bounded concurrency (max 4) and returns the first
  /// ineligible DID in input order, if any.
  private func firstIneligibleRecipient(in dids: [DID]) async throws -> DID? {
    let maxConcurrent = Self.maxConcurrentOperations
    var results = Array<(did: DID, canReceiveKey: Bool)?>(repeating: nil, count: dids.count)
    try await withThrowingTaskGroup(of: (Int, DID, Bool).self) { group in
      var nextIndex = 0
      while nextIndex < min(maxConcurrent, dids.count) {
        let index = nextIndex
        let did = dids[index]
        group.addTask {
          let check = try await self.crypto.checkCircleKeyRecipient(did: did.didString())
          return (index, did, check.canReceiveKey)
        }
        nextIndex += 1
      }
      while let (index, did, canReceiveKey) = try await group.next() {
        results[index] = (did, canReceiveKey)
        if nextIndex < dids.count {
          let idx = nextIndex
          let nextDID = dids[idx]
          group.addTask {
            let check = try await self.crypto.checkCircleKeyRecipient(did: nextDID.didString())
            return (idx, nextDID, check.canReceiveKey)
          }
          nextIndex += 1
        }
      }
    }
    return results.compactMap { $0 }.first { !$0.canReceiveKey }?.did
  }

  /// Removes `did`. The decision is stored before any network call, so from
  /// then on no device of the owner wraps a key to them, whatever the server
  /// lists. Then a new key version, then the removal on the server.
  func removeMember(circle: CircleSummary, did: DID) async throws {
    try await serialized(circle: circle) {
      try self.requireOwner(circle)
      _ = try await self.crypto.removeCircleMember(circleID: circle.circleId.description, did: did.didString())
      try await self.finish(circle: circle, reason: "memberRemoved").throwFailure(of: did)
    }
  }

  /// Takes an account the owner never added out of the server's list. It never
  /// had a key, so none is replaced.
  func removeUnapproved(circle: CircleSummary, did: DID) async throws {
    try await serialized(circle: circle) {
      try self.requireOwner(circle)
      let members = try await self.crypto.cachedCircleMembers(circleID: circle.circleId.description) ?? []
      guard !members.contains(where: { $0.did == did.didString() && $0.approved }) else {
        throw CircleError.invalidParameter("This account is a member of the Circle.")
      }
      try await self.transport.removeMember(space: circle.uri, did: did)
    }
  }

  /// Puts an approved member the server no longer lists back on its list, and
  /// wraps the versions they may read to them again.
  func restoreMissing(circle: CircleSummary, did: DID) async throws {
    try await serialized(circle: circle) {
      try self.requireOwner(circle)
      let finished = try await self.finish(circle: circle, reason: "manualRotation")
      guard let member = finished.roster.members.first(where: { $0.did == did.didString() && $0.approved }) else {
        throw CircleError.invalidParameter("This account is not a member of the Circle.")
      }
      var view = try await self.serverView(circle)
      if !view.members.contains(did) {
        try await self.transport.addMember(space: circle.uri, did: did)
        view.members.append(did)
      }
      try await self.rewrap(
        circle: circle, from: member.historyFrom, current: finished.roster.currentKeyVersion, skipping: nil, view: view)
    }
  }

  /// Whether accounts added from now on see earlier posts.
  func setNewMembersSeeHistory(circle: CircleSummary, _ value: Bool) async throws {
    try await serialized(circle: circle) {
      try self.requireOwner(circle)
      try await self.crypto.setCircleHistoryPolicy(
        circleID: circle.circleId.description, newMembersSeeHistory: value)
    }
  }

  /// Owner-triggered new key version (reason `manualRotation`).
  func rotate(circle: CircleSummary) async throws {
    try await serialized(circle: circle) {
      try self.requireOwner(circle)
      var view = try await self.serverView(circle)
      let finished = try await self.finish(circle: circle, view: view, reason: "manualRotation")
      if finished.roster.needsConfirmation != nil { throw CircleError.memberListNeedsConfirmation }
      if finished.createdKeyVersion != nil { return }
      view.noteKeyVersion(finished.roster.currentKeyVersion)
      _ = try await self.newKey(circle: circle, reason: "manualRotation", view: view)
    }
  }

  /// "Re-key now": replaces a key version that no device recorded.
  func replaceUnrecordedKey(circle: CircleSummary) async throws {
    try await serialized(circle: circle) {
      try self.requireOwner(circle)
      let view = try await self.serverView(circle)
      try await self.crypto.replaceCircleKey(
        circleID: circle.circleId.description, serverHighestKeyVersion: view.highestKeyVersion)
      let finished = try await self.finish(circle: circle, view: view, reason: "manualRotation")
      guard !finished.roster.needsNewKeyVersion else { throw CircleError.keyChangeUnrecorded }
    }
  }

  // MARK: - Resuming

  /// Finishes whatever an earlier change of this Circle left open. Run on
  /// launch and after the account's encryption keys were replaced (a device or
  /// recovery method was removed). Never asks and never throws for one member's
  /// failed server change; those stay open for the next run.
  @discardableResult
  func resume(circle: CircleSummary) async throws -> CircleRoster {
    try await serialized(circle: circle) {
      try self.requireOwner(circle)
      return try await self.finish(circle: circle, reason: "manualRotation").roster
    }
  }

  /// `resume`, then spec §6 rules 5–6:
  /// - Rule 5: wrap the current version again (reason `ownerEpochRotated`) when
  ///   the fresh record's `sender.senderEpochHead` differs from the stored one.
  /// - Rule 6: member epoch heads are not visible here, so the current version
  ///   is wrapped again (reason `memberEpochRotated`) when the last wrap is
  ///   older than `weeklyRewrapInterval`. That bounds how long a member with new
  ///   keys stays unable to open new posts. Members a wrap left out are retried
  ///   through the pending list.
  func reconcileEpochs(circle: CircleSummary) async throws {
    guard try Self.trustedOwner(circle) == ownerDID else { return }
    try await serialized(circle: circle) {
      let roster = try await self.finish(circle: circle, reason: "manualRotation").roster
      guard roster.isSettledForWrapping else { return }
      let view = try await self.serverView(circle)
      if try await self.rewrapAfterEpochChange(circle: circle, roster: roster, view: view) { return }
      try await self.rewrapPending(circle: circle, roster: roster, view: view)
    }
  }

  /// Wraps again for the members an earlier wrap had to leave out: the versions
  /// they may read if one asked for older ones, otherwise the current version.
  func retryPendingRewraps(circle: CircleSummary) async throws {
    try await serialized(circle: circle) {
      try self.requireOwner(circle)
      let roster = try await self.finish(circle: circle, reason: "manualRotation").roster
      guard roster.isSettledForWrapping else { return }
      try await self.rewrapPending(circle: circle, roster: roster, view: try await self.serverView(circle))
    }
  }

  /// The owner's side of `keyForPosting`: refuses while the member list waits
  /// for confirmation, and first creates a key version the list owes (someone
  /// was removed, or a device lost access), so a post is never sealed under the
  /// key they still have. A list that cannot be read does not stop a post: its
  /// readers were fixed when the current key was wrapped. Returns the newest
  /// key version.
  func prepareOwnerPosting(circle: CircleSummary, serverLatest: Int) async throws -> Int {
    let highest = UInt64(max(serverLatest, 0))
    let known: CircleRoster
    do {
      known = try await roster(circle: circle, view: ServerView(members: [], highestKeyVersion: highest))
    } catch CircleCryptoError.needsConfirmation {
      throw CircleError.memberListNeedsConfirmation
    } catch {
      logger.notice(
        "Circles: posting without a fresh member list (\(String(describing: type(of: error)), privacy: .public))")
      return serverLatest
    }
    guard known.needsConfirmation == nil else { throw CircleError.memberListNeedsConfirmation }
    guard known.needsNewKeyVersion else {
      // The list may know a newer version than the server's key listing.
      try await requireKey(circle: circle, version: known.currentKeyVersion)
      return max(serverLatest, Int(clamping: known.currentKeyVersion))
    }
    let view = ServerView(members: try await serverMembers(circle), highestKeyVersion: highest)
    let finished = try await finish(circle: circle, view: view, reason: "manualRotation")
    guard !finished.roster.needsNewKeyVersion else { throw CircleError.keyChangeUnrecorded }
    return max(serverLatest, Int(clamping: finished.roster.currentKeyVersion))
  }
}

extension CircleRoster {
  /// The current version may be wrapped again: the list is confirmed and no
  /// key version is owed or unexplained.
  var isSettledForWrapping: Bool {
    needsConfirmation == nil && unrecordedKeyVersion == nil && !needsNewKeyVersion && currentKeyVersion > 0
  }

  /// Listed by the server without the owner's approval. Someone whose removal
  /// has not reached the server yet is not in here: that is still our own work.
  var accountsNotAddedByOwner: [CircleUnapprovedAccount] {
    let removing = Set(members.filter { !$0.approved && !$0.settled }.map(\.did))
    return unapproved.filter { !removing.contains($0.did) }
  }
}
