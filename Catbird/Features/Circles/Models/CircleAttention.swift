import CatbirdMLSCore
import Foundation
import PetrelCatbird

/// What one of the owner's encrypted Circles waits for them to decide.
struct CircleAttention: Sendable {
  let circle: CircleSummary
  let needsConfirmation: Bool
  let asksForNewKey: Bool
  /// Accounts the server lists that the owner did not add.
  let notAddedByOwner: [String]
  /// Those of them the owner has not been told about on this device.
  let newlyListed: [String]
  /// Members the server no longer lists.
  let missing: [String]

  init(circle: CircleSummary, roster: CircleRoster, newlyListed: [String] = []) {
    self.circle = circle
    needsConfirmation = roster.needsConfirmation != nil
    asksForNewKey = roster.askOwnerToReplaceKey
    notAddedByOwner = needsConfirmation ? [] : roster.accountsNotAddedByOwner.map(\.did)
    self.newlyListed = needsConfirmation ? [] : newlyListed
    missing = needsConfirmation ? [] : roster.settledMissing
  }

  var isNeeded: Bool {
    needsConfirmation || asksForNewKey || !notAddedByOwner.isEmpty || !missing.isEmpty
  }

  /// Nil unless an account appeared that the owner has not heard about yet.
  var alertMessage: String? {
    guard !newlyListed.isEmpty else { return nil }
    return String(
      localized: "\(circle.name) lists someone you didn't add. Check its members.",
      comment:
        "Alert when an account appears in a Circle's member list without the owner adding it. %@ is the Circle's name."
    )
  }
}

extension CircleRoster {
  /// Approved members the server dropped. Someone whose own grant has not
  /// reached the server yet is not in here.
  var settledMissing: [String] {
    let settled = Set(members.filter { $0.approved && $0.settled }.map(\.did))
    return missing.filter(settled.contains)
  }
}
