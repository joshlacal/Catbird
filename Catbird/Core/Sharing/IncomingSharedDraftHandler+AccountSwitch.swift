import CatbirdShared
import Foundation

// MARK: - Share Handoff Account Switching

extension IncomingSharedDraftHandler {
  /// Returns the staged payload's `ownerDID` when an explicit `blue.catbird://share` handoff
  /// targets a known signed-in account that differs from `activeAccountDID`.
  ///
  /// Returns `nil` when:
  /// - No payload is staged or it cannot be decoded,
  /// - The payload is legacy/unscoped (no `ownerDID`),
  /// - `ownerDID` already matches `activeAccountDID`, or
  /// - `ownerDID` is not in `knownAccountDIDs` (signed-out account; left to `importIfAvailable` for cleanup).
  static func pendingShareAccountSwitchTarget(
    requestedAccountDID: String? = nil,
    activeAccountDID: String,
    defaults: UserDefaults? = AppGroupConstants.sharedDefaults
  ) -> String? {
    guard let defaults,
      let data = defaults.data(forKey: payloadKey),
      let decoded = decodePayload(data),
      let ownerDID = decoded.ownerDID
    else {
      return nil
    }

    let knownAccountDIDs = Set(defaults.stringArray(forKey: knownAccountDIDsKey) ?? [])
    guard knownAccountDIDs.contains(ownerDID), ownerDID != activeAccountDID else {
      return nil
    }

    if let requested = ShareComposerHelpers.normalizedAccountDID(requestedAccountDID),
      requested != ownerDID
    {
      // Staged payload ownership is authoritative; never switch to an account that does not own the payload.
      return ownerDID
    }

    return ownerDID
  }
}
