import Foundation

/// How much of an account's on-device data a purge erases.
enum AccountLocalDataPurgeScope: Sendable {
  /// Caches the app can fetch again: the MLS image cache and the chat contact
  /// profiles cached for notification names. Used when a session ended on its
  /// own (a failed or revoked token refresh) and another account signs in: the
  /// ended account stays listed and can sign back in, so data only this device
  /// holds must survive.
  case rebuildableCachesOnly
  /// Everything in `rebuildableCachesOnly` plus Ask Catbird conversation
  /// history, which exists only on this device. Used when the user signs out,
  /// removes the account, or deletes it.
  case allLocalData
}

/// The one place that erases an account's private on-device caches when the
/// account leaves the device. Callers name the scope; see
/// `AccountLocalDataPurgeScope`. Every step is scoped to `accountDID`, so other
/// signed-in accounts keep their data. Add new per-account stores here, under
/// the scope that matches whether the network can rebuild them.
enum AccountLocalDataPurger {
  static func purge(
    accountDID: String,
    scope: AccountLocalDataPurgeScope,
    copilotHistory: CopilotHistoryStore = .shared,
    profileCache: ProfileCacheDatabase = .shared,
    imageCache: MLSImageCache = .shared
  ) async {
    guard !accountDID.isEmpty else { return }
    await imageCache.purge(for: accountDID)
    await profileCache.clear(accountDID: accountDID)
    if scope == .allLocalData {
      await copilotHistory.clear(accountDID: accountDID)
    }
  }
}
