import CatbirdShared
import Foundation
import SQLite3
import Testing

@Suite("ProfileCacheSQLiteReader")
struct ProfileCacheSQLiteReaderTests {
  private let accountA = "did:plc:reader-account-a"
  private let accountB = "did:plc:reader-account-b"
  private let alice = "did:plc:reader-alice"
  private let bob = "did:plc:reader-bob"

  private func makeTempDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ProfileCacheSQLiteReaderTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func executeSQL(_ statements: [String], at databaseURL: URL) throws {
    var database: OpaquePointer?
    let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE
    let openResult = sqlite3_open_v2(databaseURL.path, &database, flags, nil)
    #expect(openResult == SQLITE_OK)
    guard let handle = database else {
      Issue.record("Failed to open temporary SQLite database")
      return
    }
    defer { sqlite3_close(handle) }

    for sql in statements {
      let execResult = sqlite3_exec(handle, sql, nil, nil, nil)
      if execResult != SQLITE_OK {
        let message = sqlite3_errmsg(handle).map { String(cString: $0) } ?? "unknown error"
        Issue.record("SQLite error (\(execResult)): \(message) for SQL: \(sql)")
      }
    }
  }

  private func createScopedTableSQL() -> String {
    let table = AppGroupConstants.ProfileCache.tableName
    let cols = AppGroupConstants.ProfileCache.Columns.self
    return """
      CREATE TABLE \(table) (
        \(cols.accountDID) TEXT NOT NULL,
        \(cols.did) TEXT NOT NULL,
        \(cols.handle) TEXT NOT NULL,
        \(cols.displayName) TEXT,
        \(cols.avatarURL) TEXT,
        \(cols.updatedAt) DATETIME NOT NULL,
        PRIMARY KEY (\(cols.accountDID), \(cols.did))
      );
      """
  }

  @Test("Reads full and nullable profile rows with GRDB UTC datetime updatedAt")
  func readsValidRowsAndDecodesUpdatedAt() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let databaseURL = directory.appendingPathComponent(AppGroupConstants.ProfileCache.databaseFilename)

    let table = AppGroupConstants.ProfileCache.tableName
    try executeSQL(
      [
        createScopedTableSQL(),
        """
        INSERT INTO \(table) (accountDID, did, handle, displayName, avatarURL, updatedAt)
        VALUES ('\(accountA)', '\(alice)', 'alice.bsky.social', 'Alice', 'https://cdn.example/alice.jpg',
          '2026-06-07 12:34:56.789');
        """,
        """
        INSERT INTO \(table) (accountDID, did, handle, displayName, avatarURL, updatedAt)
        VALUES ('\(accountA)', '\(bob)', 'bob.bsky.social', NULL, NULL, '2026-06-07 12:35:00');
        """
      ],
      at: databaseURL
    )

    let reader = ProfileCacheSQLiteReader(databaseURL: databaseURL)
    let aliceRow = try #require(await reader.read(accountDID: accountA, did: alice))
    #expect(aliceRow.did == alice)
    #expect(aliceRow.handle == "alice.bsky.social")
    #expect(aliceRow.displayName == "Alice")
    #expect(aliceRow.avatarURL == "https://cdn.example/alice.jpg")

    let aliceUpdatedAt = try #require(aliceRow.updatedAt)
    let expectedAlice = Date(timeIntervalSince1970: 1_780_835_696.789)
    #expect(abs(aliceUpdatedAt.timeIntervalSince(expectedAlice)) < 0.002)

    let bobRow = try #require(await reader.read(accountDID: accountA, did: bob))
    #expect(bobRow.did == bob)
    #expect(bobRow.handle == "bob.bsky.social")
    #expect(bobRow.displayName == nil)
    #expect(bobRow.avatarURL == nil)

    let bobUpdatedAt = try #require(bobRow.updatedAt)
    let expectedBob = Date(timeIntervalSince1970: 1_780_835_700)
    #expect(abs(bobUpdatedAt.timeIntervalSince(expectedBob)) < 0.002)
  }

  @Test("Decodes ISO-8601 and numeric Unix timestamp updatedAt values")
  func decodesAlternativeUpdatedAtFormats() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let databaseURL = directory.appendingPathComponent(AppGroupConstants.ProfileCache.databaseFilename)

    let table = AppGroupConstants.ProfileCache.tableName
    try executeSQL(
      [
        createScopedTableSQL(),
        """
        INSERT INTO \(table) (accountDID, did, handle, displayName, avatarURL, updatedAt)
        VALUES ('\(accountA)', '\(alice)', 'alice.iso', NULL, NULL, '2026-06-07T12:34:56.789Z');
        """,
        """
        INSERT INTO \(table) (accountDID, did, handle, displayName, avatarURL, updatedAt)
        VALUES ('\(accountA)', '\(bob)', 'bob.epoch', NULL, NULL, 1750000000.5);
        """
      ],
      at: databaseURL
    )

    let reader = ProfileCacheSQLiteReader(databaseURL: databaseURL)
    let isoRow = try #require(await reader.read(accountDID: accountA, did: alice))
    let isoDate = try #require(isoRow.updatedAt)
    #expect(abs(isoDate.timeIntervalSince(Date(timeIntervalSince1970: 1_780_835_696.789))) < 0.002)

    let epochRow = try #require(await reader.read(accountDID: accountA, did: bob))
    let epochDate = try #require(epochRow.updatedAt)
    #expect(abs(epochDate.timeIntervalSince(Date(timeIntervalSince1970: 1_750_000_000.5))) < 0.002)
  }

  @Test("Isolates cached rows per accountDID and rejects empty or nil inputs")
  func isolatesRowsByAccountDID() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let databaseURL = directory.appendingPathComponent(AppGroupConstants.ProfileCache.databaseFilename)

    let table = AppGroupConstants.ProfileCache.tableName
    try executeSQL(
      [
        createScopedTableSQL(),
        """
        INSERT INTO \(table) (accountDID, did, handle, displayName, avatarURL, updatedAt)
        VALUES ('\(accountA)', '\(alice)', 'alice-a.test', 'Alice A', NULL, '2026-06-07 12:00:00.000');
        """,
        """
        INSERT INTO \(table) (accountDID, did, handle, displayName, avatarURL, updatedAt)
        VALUES ('\(accountB)', '\(alice)', 'alice-b.test', 'Alice B', NULL, '2026-06-07 12:05:00.000');
        """
      ],
      at: databaseURL
    )

    let reader = ProfileCacheSQLiteReader(databaseURL: databaseURL)
    let fromA = try #require(await reader.read(accountDID: accountA, did: alice))
    let fromB = try #require(await reader.read(accountDID: accountB, did: alice))
    #expect(fromA.handle == "alice-a.test")
    #expect(fromA.displayName == "Alice A")
    #expect(fromB.handle == "alice-b.test")
    #expect(fromB.displayName == "Alice B")

    #expect(await reader.read(accountDID: "did:plc:unknown", did: alice) == nil)
    #expect(await reader.read(accountDID: nil, did: alice) == nil)
    #expect(await reader.read(accountDID: "", did: alice) == nil)
    #expect(await reader.read(accountDID: accountA, did: "") == nil)
  }

  @Test("Returns nil without creating a file when database does not exist")
  func missingDatabaseReturnsNilWithoutCreatingFile() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let missingURL = directory.appendingPathComponent("does-not-exist.db")

    let reader = ProfileCacheSQLiteReader(databaseURL: missingURL)
    let row = await reader.read(accountDID: accountA, did: alice)
    #expect(row == nil)
    #expect(!FileManager.default.fileExists(atPath: missingURL.path))
  }

  @Test("Fails closed on pre-scoping schema without accountDID column")
  func preScopingSchemaFailsClosed() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let databaseURL = directory.appendingPathComponent(AppGroupConstants.ProfileCache.databaseFilename)

    let table = AppGroupConstants.ProfileCache.tableName
    try executeSQL(
      [
        """
        CREATE TABLE \(table) (
          did TEXT PRIMARY KEY,
          handle TEXT NOT NULL,
          displayName TEXT,
          avatarURL TEXT,
          updatedAt DATETIME NOT NULL
        );
        """,
        """
        INSERT INTO \(table) (did, handle, displayName, avatarURL, updatedAt)
        VALUES ('\(alice)', 'orphan.test', 'Orphan', NULL, '2024-01-01 00:00:00');
        """
      ],
      at: databaseURL
    )

    let reader = ProfileCacheSQLiteReader(databaseURL: databaseURL)
    let row = await reader.read(accountDID: accountA, did: alice)
    #expect(row == nil)
  }

  @Test("Shared SQL statement builders reference canonical table and column names including updatedAt")
  func sharedSQLBuildersMatchCanonicalSchema() {
    let table = AppGroupConstants.ProfileCache.tableName
    let cols = AppGroupConstants.ProfileCache.Columns.self

    #expect(AppGroupConstants.ProfileCache.SQL.upsert.contains("INSERT INTO \(table)"))
    #expect(AppGroupConstants.ProfileCache.SQL.upsert.contains("ON CONFLICT (\(cols.accountDID), \(cols.did))"))
    #expect(AppGroupConstants.ProfileCache.SQL.upsert.contains(cols.updatedAt))

    #expect(AppGroupConstants.ProfileCache.SQL.selectSingle.contains(cols.did))
    #expect(AppGroupConstants.ProfileCache.SQL.selectSingle.contains(cols.handle))
    #expect(AppGroupConstants.ProfileCache.SQL.selectSingle.contains(cols.displayName))
    #expect(AppGroupConstants.ProfileCache.SQL.selectSingle.contains(cols.avatarURL))
    #expect(AppGroupConstants.ProfileCache.SQL.selectSingle.contains(cols.updatedAt))
    #expect(AppGroupConstants.ProfileCache.SQL.selectSingle.contains("FROM \(table)"))

    let batchSQL = AppGroupConstants.ProfileCache.SQL.selectBatch(didCount: 3)
    #expect(batchSQL.contains("IN (?, ?, ?)"))
    #expect(batchSQL.contains(cols.updatedAt))

    #expect(
      AppGroupConstants.ProfileCache.SQL.deleteByAccount
        == "DELETE FROM \(table) WHERE \(cols.accountDID) = ?"
    )
  }
}
