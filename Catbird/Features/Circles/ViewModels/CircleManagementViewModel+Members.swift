import CatbirdMLSCore
import Foundation
import OSLog
import Petrel
import PetrelCatbird

/// Copy for the owner's member list of an encrypted Circle.
enum CircleMemberListCopy {
  static var notAddedTitle: String {
    String(
      localized: "Not added by you",
      comment: "Title of a notice about an account in a Circle's member list that the owner never added.")
  }
  static func notAdded(name: String) -> String {
    String(
      localized:
        "Your account's server lists \(name) as a member of this Circle, but none of your devices added them. They cannot read any posts.",
      comment: "Notice about an account the server lists in a Circle without the owner adding it. %@ is a handle."
    )
  }
  static func removedEarlier(name: String, date: String) -> String {
    String(
      localized:
        "You removed \(name) on \(date), but your account's server lists them again. They cannot read any new posts.",
      comment: "Notice about a removed Circle member the server lists again. %1$@ is a handle, %2$@ a date."
    )
  }
  static func removedEarlier(name: String) -> String {
    String(
      localized: "You removed \(name), but your account's server lists them again. They cannot read any new posts.",
      comment: "Notice about a removed Circle member the server lists again. %@ is a handle."
    )
  }
  static var removeFromServerList: String {
    String(
      localized: "Remove from server list",
      comment: "Button that takes an account the owner never added out of a Circle's server-side member list.")
  }
  static var addToCircle: String {
    String(
      localized: "Add to Circle",
      comment: "Button that adds an account the server already lists to an encrypted Circle.")
  }
  static var addBack: String {
    String(localized: "Add back", comment: "Button that adds a member the owner removed earlier to a Circle again.")
  }
  static func missingTitle(name: String) -> String {
    String(
      localized: "\(name) is no longer on your server's list",
      comment: "Title of a notice about a Circle member the server dropped. %@ is a handle.")
  }
  static var missing: String {
    String(
      localized: "They can't open this Circle until you restore them.",
      comment: "Notice about a Circle member the server no longer lists.")
  }
  static var restore: String {
    String(localized: "Restore", comment: "Button that puts a Circle member back on the server's list.")
  }
  static var remove: String {
    String(localized: "Remove", comment: "Button that removes a Circle member the server no longer lists.")
  }
  static var rekeyTitle: String {
    String(
      localized: "This Circle needs a new key", comment: "Title of a notice asking the owner to replace a Circle's key."
    )
  }
  static var rekey: String {
    String(
      localized:
        "This Circle's key was changed by a device that didn't record the change. Re-key now to make sure only your members can read new posts.",
      comment: "Notice asking the owner to replace a Circle key version that none of their devices recorded."
    )
  }
  static var rekeyNow: String {
    String(localized: "Re-key now", comment: "Button that replaces a Circle's key.")
  }
  static var unverifiable: String {
    String(
      localized:
        "Catbird can't verify this Circle's member list right now. Posts still work; adding and removing members is paused.",
      comment: "Notice shown when an encrypted Circle's member list cannot be read or verified."
    )
  }
  static var tryAgain: String {
    String(localized: "Try again", comment: "Button that reads a Circle's member list again.")
  }
  static var confirmNeededTitle: String {
    String(
      localized: "Confirm who's in this Circle",
      comment: "Title of a notice asking the owner to confirm a Circle's member list.")
  }
  static var confirmNeeded: String {
    String(
      localized: "You can post again once you've checked the member list on this device.",
      comment: "Notice explaining that posting to a Circle waits for the owner to confirm its member list."
    )
  }
  static var checkList: String {
    String(localized: "Check list", comment: "Button that opens the sheet to confirm a Circle's member list.")
  }
  static func confirmTitle(circle: String) -> String {
    String(
      localized: "Confirm who's in \(circle)",
      comment: "Heading of the sheet to confirm a Circle's member list. %@ is the Circle's name.")
  }
  static func confirmExplanation(_ reason: CircleConfirmationReason) -> String {
    switch reason {
    case .noList:
      return String(
        localized: "Catbird couldn't restore your member list. This list comes from your server. Check every name.",
        comment: "Explanation in the Circle member confirmation sheet when only the server's list is available."
      )
    case .restored:
      return String(
        localized:
          "You restored your encrypted data on this device. Check your member list against your server's, and turn off anyone you don't recognise.",
        comment: "Explanation in the Circle member confirmation sheet after a restore."
      )
    case .removedDevice:
      return String(
        localized:
          "A device you removed made the last change to this list. Check it once, and turn off anyone you don't recognise.",
        comment: "Explanation in the Circle member confirmation sheet when a removed device changed the list last."
      )
    case .missingChanges:
      return String(
        localized:
          "Your server returned an older member list than the one this device knows. Check it once, and turn off anyone you don't recognise.",
        comment: "Explanation in the Circle member confirmation sheet when newer changes are missing."
      )
    }
  }
  static var onlyOnServer: String {
    String(
      localized: "Only on your server's list",
      comment: "Label of a person in the Circle member confirmation sheet who is not in the owner's saved list.")
  }
  static var notOnServer: String {
    String(
      localized: "Not on your server's list",
      comment: "Label of a person in the Circle member confirmation sheet whom the server does not list.")
  }
  static var includeMissedPosts: String {
    String(
      localized: "Also show them posts from while they were removed",
      comment: "Switch shown when adding a person back to a Circle; off by default."
    )
  }
  static var seesEarlierPosts: String {
    String(
      localized: "They'll see earlier posts.",
      comment: "Confirmation detail when adding a person to a Circle whose new members see earlier posts.")
  }
  static var seesNewPosts: String {
    String(
      localized: "They'll only see new posts.",
      comment: "Confirmation detail when adding a person to a Circle whose new members only see new posts.")
  }
}

/// One account in the sheet that confirms a Circle's members.
struct CircleConfirmationEntry: Identifiable, Equatable, Sendable {
  enum Standing: Equatable, Sendable {
    case onBothLists
    /// The server lists it; the owner's saved list does not (or says removed).
    case onlyOnServer
    case notOnServer
    /// There is no saved list to compare with.
    case nothingToCompare
  }

  let did: DID
  let standing: Standing

  var id: String { did.didString() }
  /// Someone only the server names stays out unless the owner turns them on.
  var startsIncluded: Bool { standing != .onlyOnServer }

  static func entries(for roster: CircleRoster) -> [CircleConfirmationEntry] {
    let missing = Set(roster.missing)
    let hasList = roster.needsConfirmation != .noList
    let saved = roster.members.filter(\.approved).compactMap { member in
      (try? DID(didString: member.did)).map {
        CircleConfirmationEntry(did: $0, standing: missing.contains(member.did) ? .notOnServer : .onBothLists)
      }
    }
    let listed = roster.unapproved.compactMap { account in
      (try? DID(didString: account.did)).map {
        CircleConfirmationEntry(did: $0, standing: hasList ? .onlyOnServer : .nothingToCompare)
      }
    }
    return saved + listed
  }
}

extension CircleManagementViewModel {
  /// The verified list, or nil while it is unread, unverifiable or waits for
  /// the owner's confirmation. Only from here may the view conclude that the
  /// server's list agrees.
  var verifiedRoster: CircleRoster? {
    if case .verified(let roster) = memberList { return roster }
    return nil
  }

  var rosterToConfirm: CircleRoster? {
    if case .needsConfirmation(let roster) = memberList { return roster }
    return nil
  }

  var isMemberListUnverifiable: Bool {
    if case .unverifiable = memberList { return true }
    return false
  }

  /// Members may be added and removed: a plaintext Circle always, an encrypted
  /// one only from a verified list.
  var canChangeMembers: Bool { !circle.isEncrypted || verifiedRoster != nil }

  /// The first read is still running, so nothing may be said about the members.
  var isLoadingMembers: Bool { canManageMembers && !isCreating && !hasLoadedMembers }

  /// `members` is the whole answer: read, and not waiting for the owner to
  /// confirm it or for a list that cannot be verified.
  var membersAreKnown: Bool { !isLoadingMembers && rosterToConfirm == nil && !isMemberListUnverifiable }

  var accountsNotAdded: [CircleUnapprovedAccount] { verifiedRoster?.accountsNotAddedByOwner ?? [] }

  var missingMembers: [DID] {
    (verifiedRoster?.settledMissing ?? []).compactMap { try? DID(didString: $0) }
  }

  var asksForNewKey: Bool { verifiedRoster?.askOwnerToReplaceKey ?? false }

  /// Whether the owner removed `did` from this Circle earlier.
  func wasRemoved(_ did: DID) -> Bool {
    verifiedRoster?.members.contains { $0.did == did.didString() && !$0.approved } ?? false
  }

  /// Every account a notice, row or sheet of this screen may name.
  var displayedDIDs: [DID] {
    var dids = members + accountsNotAdded.compactMap { try? DID(didString: $0.did) }
    if let roster = rosterToConfirm { dids += CircleConfirmationEntry.entries(for: roster).map(\.did) }
    return dids
  }

  /// Reads and verifies the owner's list of an encrypted Circle.
  func loadMemberList() async {
    guard circle.isEncrypted, canManageMembers, !isCreating else { return }
    let loaded: CircleMemberListState
    do {
      loaded = try await service.memberListState(circle: circle)
    } catch {
      Logger(subsystem: "blue.catbird", category: "CircleKeys")
        .notice("Circles: member list not loaded: \(String(describing: type(of: error)), privacy: .public)")
      loaded = .unverifiable(lastKnown: [])
    }
    apply(memberList: loaded)
  }

  /// Runs one owner change and reads the list again, also after a failure: the
  /// decision may be stored although a later step failed.
  private func change(_ action: String, _ operation: () async throws -> Void) async -> Bool {
    guard canManageMembers, circle.isEncrypted, state != .submitting else { return false }
    state = .submitting
    do {
      try await operation()
      state = .complete
    } catch {
      Logger(subsystem: "blue.catbird", category: "CircleKeys")
        .error("Circles: member change failed: \(error.localizedDescription, privacy: .public)")
      state = .failed(message: circleError(from: error).userFacingMessage(action: action))
    }
    await loadMemberList()
    return state == .complete
  }

  /// Stores the owner's answer to the confirmation sheet. Everyone shown and
  /// not included is turned away.
  @discardableResult
  func confirmMembers(including included: Set<String>, newMembersSeeHistory: Bool) async -> Bool {
    guard let roster = rosterToConfirm else { return false }
    let shown = CircleConfirmationEntry.entries(for: roster).map(\.did)
    let confirmation = CircleMemberConfirmation(
      approved: shown.filter { included.contains($0.didString()) },
      rejected: shown.filter { !included.contains($0.didString()) },
      newMembersSeeHistory: newMembersSeeHistory
    )
    return await change(
      String(
        localized: "confirm this member list", comment: "Action phrase when confirming a Circle's member list fails")
    ) {
      try await service.confirmMembers(circle: circle, confirmation)
    }
  }

  func removeFromServerList(did: DID) async {
    _ = await change(
      String(
        localized: "remove this account from the server list",
        comment: "Action phrase when removing an unapproved account from a Circle fails")
    ) {
      try await service.removeUnapproved(circle: circle, did: did)
    }
  }

  func restoreMember(did: DID) async {
    _ = await change(
      String(localized: "restore this member", comment: "Action phrase when restoring a Circle member fails")
    ) {
      try await service.restoreMissing(circle: circle, did: did)
    }
  }

  func replaceKeyNow() async {
    _ = await change(
      String(localized: "re-key this Circle", comment: "Action phrase when replacing a Circle's key fails")
    ) {
      try await service.replaceUnrecordedKey(circle: circle)
    }
  }
}
