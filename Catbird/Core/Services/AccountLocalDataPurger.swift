import Foundation

/// The one place that erases an account's private on-device caches when the
/// account leaves the device: sign-out, a session that ended before another
/// account signs in, account removal, and account deletion all call
/// `purge(accountDID:)`. Every step is scoped to `accountDID`, so other
/// signed-in accounts keep their data.
///
/// Covers the MLS image cache, Ask Catbird conversation history (database files
/// and legacy preference keys), and the chat contact profiles cached for
/// notification names. Add new per-account caches here instead of at each
/// call site.
enum AccountLocalDataPurger {
  static func purge(
    accountDID: String,
    copilotHistory: CopilotHistoryStore = .shared,
    profileCache: ProfileCacheDatabase = .shared,
    imageCache: MLSImageCache = .shared
  ) async {
    guard !accountDID.isEmpty else { return }
    await imageCache.purge(for: accountDID)
    await copilotHistory.clear(accountDID: accountDID)
    await profileCache.clear(accountDID: accountDID)
  }
}
