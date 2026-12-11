import Foundation
#if os(iOS)
import Intents
#endif
import os

/// How much of an account's on-device data a purge erases.
enum AccountLocalDataPurgeScope: Sendable {
  /// Caches the app can fetch again: the MLS image cache, cached chat contact
  /// profiles and avatars, and donated Siri communication interactions. Used
  /// when a session ended on its own (a failed or revoked token refresh) and
  /// another account signs in: the ended account stays listed and can sign
  /// back in, so data only this device holds must survive.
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
  private static let logger = Logger(subsystem: "blue.catbird", category: "AccountLocalDataPurger")

  static func purge(
    accountDID: String,
    scope: AccountLocalDataPurgeScope,
    copilotHistory: CopilotHistoryStore = .shared,
    profileCache: ProfileCacheDatabase = .shared,
    imageCache: MLSImageCache = .shared,
    chatAvatars: ChatAvatarStore = .shared,
    revokeInteractions: @Sendable (String) async -> Void = AccountLocalDataPurger.deleteInteractions(forAccountHash:)
  ) async {
    guard !accountDID.isEmpty else { return }
    await imageCache.purge(for: accountDID)
    await profileCache.clear(accountDID: accountDID)
    await chatAvatars.clear(accountDID: accountDID)
    if let accountDidHash = ChatAvatarFiles.accountDidHash(for: accountDID) {
      await revokeInteractions(accountDidHash)
    }
    if scope == .allLocalData {
      await copilotHistory.clear(accountDID: accountDID)
    }
  }

  /// Deletes all Siri `INInteraction` records donated under `accountDidHash`.
  static func deleteInteractions(forAccountHash accountDidHash: String) async {
    #if os(iOS)
    guard let normalized = ChatAvatarFiles.normalizedAccountHash(accountDidHash) else { return }
    do {
      try await INInteraction.delete(with: normalized)
    } catch {
      logger.error("Failed to delete Siri interactions for account: \(error.localizedDescription)")
    }
    #endif
  }
}
