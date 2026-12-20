import CatbirdShared
import Foundation
import SQLite3
import os

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Lightweight SQLite3 reader for `<AppGroup>/profile_cache.db` inside `NotificationServiceExtension` (`G1`).
///
/// Uses Apple's built-in `SQLite3` C library with `SQLITE_OPEN_READONLY` and closes the descriptor
/// immediately on return so the extension links zero `GRDB` symbols and holds zero SQLite locks.
actor ProfileCacheDatabase {
  static let shared = ProfileCacheDatabase()

  private let logger = Logger(subsystem: "blue.catbird", category: "NSEProfileCache")

  private init() {}

  /// Reads `did` as cached by `accountDID`. Fails closed (nil) when the
  /// account is unknown or the file still has the pre-scoping schema.
  func read(accountDID: String?, did: String) -> CachedProfileRow? {
    guard let accountDID, !accountDID.isEmpty else { return nil }
    guard let containerURL = AppGroupConstants.containerURL else {
      return nil
    }

    let dbPath = containerURL
      .appendingPathComponent(AppGroupConstants.ProfileCache.databaseFilename)
      .path
    guard FileManager.default.fileExists(atPath: dbPath) else {
      return nil
    }

    var db: OpaquePointer?
    let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
    guard sqlite3_open_v2(dbPath, &db, flags, nil) == SQLITE_OK, let handle = db else {
      if let db { sqlite3_close(db) }
      return nil
    }
    defer { sqlite3_close(handle) }

    sqlite3_busy_timeout(handle, 250)

    let cols = AppGroupConstants.ProfileCache.Columns.self
    let table = AppGroupConstants.ProfileCache.tableName
    let sql = "SELECT \(cols.handle), \(cols.displayName), \(cols.avatarURL) FROM \(table) WHERE \(cols.accountDID) = ?1 AND \(cols.did) = ?2 LIMIT 1;"
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let statement = stmt else {
      if let stmt { sqlite3_finalize(stmt) }
      return nil
    }
    defer { sqlite3_finalize(statement) }

    _ = accountDID.withCString { cStr in
      sqlite3_bind_text(statement, 1, cStr, -1, sqliteTransient)
    }
    _ = did.withCString { cStr in
      sqlite3_bind_text(statement, 2, cStr, -1, sqliteTransient)
    }

    guard sqlite3_step(statement) == SQLITE_ROW else {
      return nil
    }

    guard let rawHandle = sqlite3_column_text(statement, 0) else {
      return nil
    }
    let handleStr = String(cString: rawHandle)
    let displayName: String? = sqlite3_column_text(statement, 1).map { String(cString: $0) }
    let avatarURL: String? = sqlite3_column_text(statement, 2).map { String(cString: $0) }

    return CachedProfileRow(
      did: did,
      handle: handleStr,
      displayName: displayName,
      avatarURL: avatarURL
    )
  }
}
