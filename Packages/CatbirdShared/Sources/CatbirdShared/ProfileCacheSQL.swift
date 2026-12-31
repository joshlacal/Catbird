import Foundation

/// Canonical SQLite statements for the shared `<AppGroup>/profile_cache.db` `cached_profiles` table.
///
/// Built solely from `AppGroupConstants.ProfileCache` constants so the main app GRDB writer
/// and the `NotificationServiceExtension` read-only `SQLite3` reader share one schema contract.
public enum ProfileCacheSQL: Sendable {
  private static let table = AppGroupConstants.ProfileCache.tableName
  private static let cols = AppGroupConstants.ProfileCache.Columns.self

  /// Inserts or updates a single account-scoped profile row.
  ///
  /// Bind order: `(accountDID, did, handle, displayName, avatarURL, updatedAt)`.
  public static let upsert: String = """
    INSERT INTO \(table) (
      \(cols.accountDID), \(cols.did), \(cols.handle),
      \(cols.displayName), \(cols.avatarURL), \(cols.updatedAt)
    )
    VALUES (?, ?, ?, ?, ?, ?)
    ON CONFLICT (\(cols.accountDID), \(cols.did)) DO UPDATE SET
      \(cols.handle) = excluded.\(cols.handle),
      \(cols.displayName) = excluded.\(cols.displayName),
      \(cols.avatarURL) = excluded.\(cols.avatarURL),
      \(cols.updatedAt) = excluded.\(cols.updatedAt)
    """

  /// Selects a single account-scoped profile row including `updatedAt`.
  ///
  /// Bind order: `(accountDID, did)`.
  /// Result columns: `(did, handle, displayName, avatarURL, updatedAt)`.
  public static let selectSingle: String = """
    SELECT \(cols.did), \(cols.handle), \(cols.displayName), \(cols.avatarURL), \(cols.updatedAt)
    FROM \(table)
    WHERE \(cols.accountDID) = ? AND \(cols.did) = ?
    LIMIT 1
    """

  /// Builds a batched `IN (...)` query for `didCount` DIDs scoped to one account.
  ///
  /// Bind order: `(accountDID, did_1, ..., did_N)`.
  /// Result columns: `(did, handle, displayName, avatarURL, updatedAt)`.
  public static func selectBatch(didCount: Int) -> String {
    precondition(didCount > 0, "selectBatch requires at least one DID placeholder")
    let placeholders = Array(repeating: "?", count: didCount).joined(separator: ", ")
    return """
      SELECT \(cols.did), \(cols.handle), \(cols.displayName), \(cols.avatarURL), \(cols.updatedAt)
      FROM \(table)
      WHERE \(cols.accountDID) = ? AND \(cols.did) IN (\(placeholders))
      """
  }

  /// Deletes all cached profile rows belonging to a single account.
  ///
  /// Bind order: `(accountDID)`.
  public static let deleteByAccount: String =
    "DELETE FROM \(table) WHERE \(cols.accountDID) = ?"
}
