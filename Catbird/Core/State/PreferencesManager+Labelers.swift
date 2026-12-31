import CatbirdShared
import Petrel

extension PreferencesManager {
  /// ATProto `atproto-accept-labelers` maximum total service count (Bluesky Moderation + up to 19 others).
  nonisolated static let maxAcceptedLabelers = 20

  /// Count of unique active services sent in `atproto-accept-labelers`, capped at `maxAcceptedLabelers`.
  nonisolated static func effectiveActiveLabelerCount(
    subscribedDIDs: [String],
    includeCatbirdSpamLabeler: Bool
  ) -> Int {
    acceptLabelers(
      subscribedDIDs: subscribedDIDs,
      includeCatbirdSpamLabeler: includeCatbirdSpamLabeler
    ).count
  }

  /// Appends a labeler DID if adding it stays within the 20-service `atproto-accept-labelers` limit.
  nonisolated static func appendLabeler(
    _ did: DID,
    to labelers: inout [AppBskyActorDefs.LabelerPrefItem],
    includeCatbird: Bool
  ) throws {
    let reservesCatbirdSlot = includeCatbird && did.didString() != AutomatedFunnelLabelPolicy.primaryLabelerDID
    let alreadyHasCatbird = labelers.contains {
      $0.did.didString() == AutomatedFunnelLabelPolicy.primaryLabelerDID
    }
    let reservedSlots = reservesCatbirdSlot && !alreadyHasCatbird ? 2 : 1
    guard labelers.count < maxAcceptedLabelers - reservedSlots else {
      throw PreferencesManagerError.labelerLimitExceeded
    }
    labelers.append(.init(did: did))
  }

  /// Returns local preferences if available, otherwise confirmed feed-filter preferences for this account.
  @MainActor
  func resolvedPreferencesForAcceptLabelersHeader() -> Preferences? {
    if let local = try? getLocalPreferences() {
      return local
    }
    if let confirmed = try? confirmedFeedFilterPreferences(), confirmed.accountDID == accountDID {
      return confirmed
    }
    return nil
  }
}
