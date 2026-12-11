import Foundation
import GRDB
import os

/// Shared GRDB profile cache in the App Group container.
/// Written by the main app (ChatManager, MLSProfileEnricher), read by the NSE for
/// notification enrichment.
///
/// Rows are scoped by the owning account: two signed-in accounts that both chat
/// with the same person each keep their own row, and `clear(accountDID:)`
/// removes one account's contacts without touching the others. The file is
/// excluded from device backups and protected until first unlock, so the NSE can
/// still read it while the device is locked.
actor ProfileCacheDatabase {
  static let shared = ProfileCacheDatabase()

  static let tableName = "cached_profiles"
  /// Maximum number of DIDs bound per `IN (...)` query, staying well below
  /// SQLite's `SQLITE_MAX_VARIABLE_NUMBER` (999 on older builds).
  static let readBatchChunkSize = 500

  private let logger = Logger(subsystem: "blue.catbird", category: "ProfileCache")
  private var dbPool: DatabasePool?
  private let databaseURL: URL?
  /// Bumped by `clear(accountDID:)`. A writer that fetched profiles before a
  /// purge passes the generation it saw, and its late write is dropped, so a
  /// purged account's contacts are not re-created.
  private var purgeGenerations: [String: UInt64] = [:]

  init(databaseURL: URL? = nil) {
    self.databaseURL = databaseURL
  }

  func getPool() throws -> DatabasePool {
    if let pool = dbPool { return pool }
    // Notifications are not replayed for pools opened after suspension. Serialize
    // lazy opening with lifecycle transitions and defer it until access resumes.
    return try GRDBSuspensionCoordinator.withResumedDatabaseAccess {
      let pool = try createPool()
      dbPool = pool
      return pool
    }
  }

  /// The database file and its WAL sidecars.
  func databaseFileURLs() throws -> [URL] {
    let base = try resolvedDatabaseURL()
    return ["", "-wal", "-shm"].map { URL(fileURLWithPath: base.path + $0) }
  }

  private func resolvedDatabaseURL() throws -> URL {
    if let databaseURL { return databaseURL }
    guard let containerURL = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: "group.blue.catbird.shared"
    ) else {
      throw ProfileCacheError.appGroupUnavailable
    }
    return containerURL.appendingPathComponent("profile_cache.db")
  }

  private func createPool() throws -> DatabasePool {
    let dbURL = try resolvedDatabaseURL()

    var config = Configuration()
    config.journalMode = .wal
    config.busyMode = .timeout(5)
    config.observesSuspensionNotifications = true

    let pool = try DatabasePool(path: dbURL.path, configuration: config)
    try pool.write { db in
      try Self.migrate(db)
    }
    protectFiles()
    return pool
  }

  /// Creates the account-scoped table. A table from before account scoping
  /// cannot say which account cached each row, so it is dropped and rebuilt:
  /// the cache refills from the next chat sync.
  static func migrate(_ db: Database) throws {
    if try db.tableExists(tableName) {
      let columns = try db.columns(in: tableName).map(\.name)
      if !columns.contains("accountDID") {
        try db.drop(table: tableName)
      }
    }
    try db.create(table: tableName, ifNotExists: true) { t in
      t.column("accountDID", .text).notNull()
      t.column("did", .text).notNull()
      t.column("handle", .text).notNull()
      t.column("displayName", .text)
      t.column("avatarURL", .text)
      t.column("updatedAt", .datetime).notNull()
      t.primaryKey(["accountDID", "did"])
    }
  }

  /// Keeps the cache out of iCloud and local backups and readable by the NSE
  /// only after first unlock. Re-applied on each open because SQLite recreates
  /// the WAL sidecars.
  private func protectFiles() {
    guard let urls = try? databaseFileURLs() else { return }
    for url in urls where FileManager.default.fileExists(atPath: url.path) {
      LocalCacheFileProtection.protect(url, logger: logger)
    }
  }

  func write(accountDID: String, did: String, handle: String, displayName: String?, avatarURL: String?) async {
    await write(accountDID: accountDID, profiles: [(did: did, handle: handle, displayName: displayName, avatarURL: avatarURL)])
  }

  /// The current purge generation for `accountDID`; capture it before a fetch
  /// whose results are written later.
  func purgeGeneration(accountDID: String) -> UInt64 {
    purgeGenerations[accountDID, default: 0]
  }

  /// Writes `profiles` for `accountDID`. When `ifPurgeGeneration` is set and
  /// the account was purged since that generation was read, nothing is written.
  func write(
    accountDID: String,
    profiles: [(did: String, handle: String, displayName: String?, avatarURL: String?)],
    ifPurgeGeneration expectedGeneration: UInt64? = nil
  ) async {
    guard !accountDID.isEmpty, !profiles.isEmpty else { return }
    if let expectedGeneration, expectedGeneration != purgeGeneration(accountDID: accountDID) {
      logger.debug("Dropped a profile cache write that started before the account was purged")
      return
    }
    do {
      let pool = try getPool()
      let now = Date()
      try await pool.write { db in
        for profile in profiles {
          try db.execute(
            sql: """
              INSERT INTO cached_profiles (accountDID, did, handle, displayName, avatarURL, updatedAt)
              VALUES (?, ?, ?, ?, ?, ?)
              ON CONFLICT (accountDID, did) DO UPDATE SET
                handle = excluded.handle,
                displayName = excluded.displayName,
                avatarURL = excluded.avatarURL,
                updatedAt = excluded.updatedAt
              """,
            arguments: [accountDID, profile.did, profile.handle, profile.displayName, profile.avatarURL, now]
          )
        }
      }
    } catch {
      logger.error("Failed to write profile cache: \(error.localizedDescription)")
    }
  }

  func read(accountDID: String, did: String) async -> CachedProfile? {
    guard !accountDID.isEmpty else { return nil }
    do {
      let pool = try getPool()
      return try await pool.read { db in
        try CachedProfile.fetchOne(
          db,
          sql: "SELECT did, handle, displayName, avatarURL, updatedAt FROM cached_profiles WHERE accountDID = ? AND did = ?",
          arguments: [accountDID, did]
        )
      }
    } catch {
      logger.error("Failed to read profile cache: \(error.localizedDescription)")
      return nil
    }
  }

  /// Fetches all cached profiles for `dids` scoped to `accountDID` in a single
  /// GRDB read transaction, chunking the `IN` clause below SQLite bind limits.
  func read(accountDID: String, dids: [String]) async -> [String: CachedProfile] {
    guard !accountDID.isEmpty else { return [:] }
    let uniqueDIDs: [String] = {
      var result: [String] = []
      result.reserveCapacity(dids.count)
      var seen = Set<String>()
      for did in dids where !did.isEmpty {
        if seen.insert(did).inserted {
          result.append(did)
        }
      }
      return result
    }()
    guard !uniqueDIDs.isEmpty else { return [:] }

    do {
      let pool = try getPool()
      return try await pool.read { db in
        var profiles: [String: CachedProfile] = [:]
        profiles.reserveCapacity(uniqueDIDs.count)

        for start in stride(from: 0, to: uniqueDIDs.count, by: Self.readBatchChunkSize) {
          let end = Swift.min(start + Self.readBatchChunkSize, uniqueDIDs.count)
          let chunk = uniqueDIDs[start..<end]
          let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ", ")
          var arguments: [(any DatabaseValueConvertible)?] = [accountDID]
          arguments.reserveCapacity(chunk.count + 1)
          for did in chunk {
            arguments.append(did)
          }
          let rows = try CachedProfile.fetchAll(
            db,
            sql: """
              SELECT did, handle, displayName, avatarURL, updatedAt
              FROM cached_profiles
              WHERE accountDID = ? AND did IN (\(placeholders))
              """,
            arguments: StatementArguments(arguments)
          )
          for row in rows {
            profiles[row.did] = row
          }
        }

        return profiles
      }
    } catch {
      logger.error("Failed to batch read profile cache: \(error.localizedDescription)")
      return [:]
    }
  }

  /// Deletes every contact cached for `accountDID`, then truncates the WAL so
  /// the deleted rows do not linger in the sidecar. Other accounts' rows stay.
  func clear(accountDID: String) async {
    guard !accountDID.isEmpty else { return }
    purgeGenerations[accountDID, default: 0] &+= 1
    do {
      let pool = try getPool()
      try await pool.write { db in
        try db.execute(sql: "DELETE FROM cached_profiles WHERE accountDID = ?", arguments: [accountDID])
      }
      try await pool.writeWithoutTransaction { db in
        try db.checkpoint(.truncate)
      }
    } catch {
      logger.error("Failed to clear profile cache for an account: \(error.localizedDescription)")
    }
  }
}

struct CachedProfile: Codable, FetchableRecord {
  let did: String
  let handle: String
  let displayName: String?
  let avatarURL: String?
  let updatedAt: Date
}

enum ProfileCacheError: Error {
  case appGroupUnavailable
}
