import CatbirdShared
import Foundation

/// Lightweight SQLite3 reader for `<AppGroup>/profile_cache.db` inside `NotificationServiceExtension` (`G1`).
///
/// Delegates to `CatbirdShared.ProfileCacheSQLiteReader`, which uses Apple's built-in `SQLite3`
/// C library with `SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX` and closes handles immediately
/// on return so the extension links zero `GRDB` and zero `SwiftUI` symbols and holds zero SQLite locks.
actor ProfileCacheDatabase {
  static let shared = ProfileCacheDatabase()

  private let reader: ProfileCacheSQLiteReader

  init(reader: ProfileCacheSQLiteReader = .shared) {
    self.reader = reader
  }

  /// Reads `did` as cached by `accountDID`. Fails closed (`nil`) when the
  /// account is unknown or the file still has the pre-scoping schema.
  func read(accountDID: String?, did: String) async -> CachedProfileRow? {
    await reader.read(accountDID: accountDID, did: did)
  }
}
