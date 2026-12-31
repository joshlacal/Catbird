import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Foundation-plus-`SQLite3` read-only reader for `<AppGroup>/profile_cache.db`.
///
/// Opens the database with `SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX` and closes
/// both the prepared statement and database handle before returning so extensions
/// such as `NotificationServiceExtension` link zero `GRDB` and zero `SwiftUI` symbols
/// and never hold SQLite locks.
public actor ProfileCacheSQLiteReader {
  public static let shared = ProfileCacheSQLiteReader()

  private let databaseURL: URL?

  public init(databaseURL: URL? = nil) {
    self.databaseURL = databaseURL
  }

  /// Reads `did` as cached by `accountDID`.
  ///
  /// Fails closed (`nil`) when `accountDID` or `did` is empty, the database file does not exist,
  /// or the table still uses the pre-scoping schema without `accountDID`.
  public func read(accountDID: String?, did: String) -> CachedProfileRow? {
    guard let accountDID, !accountDID.isEmpty, !did.isEmpty else {
      return nil
    }
    guard let resolvedURL = databaseURL ?? AppGroupConstants.ProfileCache.databaseURL else {
      return nil
    }

    let dbPath = resolvedURL.path
    guard FileManager.default.fileExists(atPath: dbPath) else {
      return nil
    }

    var database: OpaquePointer?
    let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
    guard sqlite3_open_v2(dbPath, &database, flags, nil) == SQLITE_OK, let handle = database else {
      if let database { sqlite3_close(database) }
      return nil
    }
    defer { sqlite3_close(handle) }

    sqlite3_busy_timeout(handle, 250)

    let sql = AppGroupConstants.ProfileCache.SQL.selectSingle
    var preparedStatement: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &preparedStatement, nil) == SQLITE_OK,
      let statement = preparedStatement
    else {
      if let preparedStatement { sqlite3_finalize(preparedStatement) }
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

    return Self.decodeProfileRow(from: statement)
  }

  private static func decodeProfileRow(from statement: OpaquePointer) -> CachedProfileRow? {
    guard
      let rawDID = sqlite3_column_text(statement, 0),
      let rawHandle = sqlite3_column_text(statement, 1)
    else {
      return nil
    }

    let rowDID = String(cString: rawDID)
    let handleStr = String(cString: rawHandle)
    let displayName: String? = sqlite3_column_text(statement, 2).map { String(cString: $0) }
    let avatarURL: String? = sqlite3_column_text(statement, 3).map { String(cString: $0) }
    let updatedAt = decodeSQLiteDate(from: statement, column: 4)

    return CachedProfileRow(
      did: rowDID,
      handle: handleStr,
      displayName: displayName,
      avatarURL: avatarURL,
      updatedAt: updatedAt
    )
  }

  private static func decodeSQLiteDate(from statement: OpaquePointer, column: Int32) -> Date? {
    switch sqlite3_column_type(statement, column) {
    case SQLITE_NULL:
      return nil
    case SQLITE_FLOAT, SQLITE_INTEGER:
      return Date(timeIntervalSince1970: sqlite3_column_double(statement, column))
    case SQLITE_TEXT:
      guard let rawText = sqlite3_column_text(statement, column) else { return nil }
      return parseSQLiteDateString(String(cString: rawText))
    default:
      return nil
    }
  }

  private static func parseSQLiteDateString(_ rawValue: String) -> Date? {
    let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    let utc = TimeZone(secondsFromGMT: 0)
    let posix = Locale(identifier: "en_US_POSIX")

    let fractionalFormatter = DateFormatter()
    fractionalFormatter.locale = posix
    fractionalFormatter.timeZone = utc
    fractionalFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    if let date = fractionalFormatter.date(from: trimmed) {
      return date
    }

    let wholeSecondFormatter = DateFormatter()
    wholeSecondFormatter.locale = posix
    wholeSecondFormatter.timeZone = utc
    wholeSecondFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    if let date = wholeSecondFormatter.date(from: trimmed) {
      return date
    }

    let isoFractional = ISO8601DateFormatter()
    isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = isoFractional.date(from: trimmed) {
      return date
    }

    let isoStandard = ISO8601DateFormatter()
    isoStandard.formatOptions = [.withInternetDateTime]
    if let date = isoStandard.date(from: trimmed) {
      return date
    }

    if let timestamp = Double(trimmed) {
      return Date(timeIntervalSince1970: timestamp)
    }

    return nil
  }
}
