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
    guard let defaults else {
      return nil
    }

    let ownerDIDs = pendingOwnerDIDs(in: defaults)
    guard let latestOwnerDID = ownerDIDs.last else {
      return nil
    }

    let knownAccountDIDs = Set(defaults.stringArray(forKey: knownAccountDIDsKey) ?? [])

    if let requested = ShareComposerHelpers.normalizedAccountDID(requestedAccountDID),
      ownerDIDs.contains(requested)
    {
      guard knownAccountDIDs.contains(requested), requested != activeAccountDID else {
        return nil
      }
      return requested
    }

    guard knownAccountDIDs.contains(latestOwnerDID), latestOwnerDID != activeAccountDID else {
      return nil
    }
    return latestOwnerDID
  }
}
