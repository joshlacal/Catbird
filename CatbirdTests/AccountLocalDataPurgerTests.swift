import Foundation
import GRDB
import Testing
@testable import Catbird

/// Private Ask Catbird transcripts and cached chat contacts must leave the
/// device with their account, stay out of backups, and never cross accounts.
@Suite("Account local data purge", .serialized)
struct AccountLocalDataPurgerTests {
  private let accountA = "did:plc:purge-account-a"
  private let accountB = "did:plc:purge-account-b"
  private let contact = "did:plc:shared-contact"

  private final class Fixture {
    let directory: URL
    let suiteName: String
    let defaults: UserDefaults
    let copilot: CopilotHistoryStore
    let profiles: Catbird.ProfileCacheDatabase
    let profileURL: URL

    init() throws {
      directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("AccountLocalDataPurgerTests-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      suiteName = "AccountLocalDataPurgerTests.\(UUID().uuidString)"
      defaults = try #require(UserDefaults(suiteName: suiteName))
      copilot = CopilotHistoryStore(
        baseDirectory: directory.appendingPathComponent("CopilotHistory", isDirectory: true),
        defaults: defaults
      )
      profileURL = directory.appendingPathComponent("profile_cache.db")
      profiles = Catbird.ProfileCacheDatabase(databaseURL: profileURL)
    }

    deinit {
      defaults.removePersistentDomain(forName: suiteName)
      try? FileManager.default.removeItem(at: directory)
    }
  }

  private func conversation(for accountDID: String) -> CopilotConversation {
    CopilotConversation(
      id: UUID(),
      accountDID: accountDID,
      context: .search(query: "private question"),
      turns: [CopilotStoredTurn(role: .user, text: "private prompt", createdAt: Date())],
      updatedAt: Date()
    )
  }

  @Test("Two accounts caching the same contact stay isolated, and clearing one keeps the other")
  func profileCacheIsAccountScoped() async throws {
    let fixture = try Fixture()
    await fixture.profiles.write(accountDID: accountA, did: contact, handle: "a-view.test", displayName: "From A", avatarURL: nil)
    await fixture.profiles.write(accountDID: accountB, did: contact, handle: "b-view.test", displayName: "From B", avatarURL: nil)

    #expect(await fixture.profiles.read(accountDID: accountA, did: contact)?.displayName == "From A")
    #expect(await fixture.profiles.read(accountDID: accountB, did: contact)?.displayName == "From B")
    #expect(await fixture.profiles.read(accountDID: "", did: contact) == nil)

    await fixture.profiles.clear(accountDID: accountA)
    #expect(await fixture.profiles.read(accountDID: accountA, did: contact) == nil)
    #expect(await fixture.profiles.read(accountDID: accountB, did: contact)?.displayName == "From B")
  }

  @Test("A pre-scoping profile table is dropped and rebuilt without crashing")
  func legacyProfileTableIsRebuilt() async throws {
    let fixture = try Fixture()
    let legacy = try DatabaseQueue(path: fixture.profileURL.path)
    try await legacy.write { db in
      try db.execute(sql: """
        CREATE TABLE cached_profiles (did TEXT PRIMARY KEY, handle TEXT NOT NULL, displayName TEXT,
          avatarURL TEXT, updatedAt DATETIME NOT NULL);
        INSERT INTO cached_profiles VALUES ('did:plc:orphan', 'orphan.test', NULL, NULL, '2024-01-01 00:00:00');
        """)
    }
    try legacy.close()

    #expect(await fixture.profiles.read(accountDID: accountA, did: "did:plc:orphan") == nil)
    let pool = try await fixture.profiles.getPool()
    let (columns, rowCount) = try await pool.read { db in
      (try db.columns(in: "cached_profiles").map(\.name), try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM cached_profiles") ?? -1)
    }
    #expect(columns.contains("accountDID"))
    #expect(rowCount == 0)

    await fixture.profiles.write(accountDID: accountA, did: contact, handle: "after.test", displayName: nil, avatarURL: nil)
    #expect(await fixture.profiles.read(accountDID: accountA, did: contact)?.handle == "after.test")
  }

  @Test("Both caches are excluded from backups")
  func cachesAreExcludedFromBackup() async throws {
    let fixture = try Fixture()
    await fixture.profiles.write(accountDID: accountA, did: contact, handle: "a.test", displayName: nil, avatarURL: nil)
    #expect(LocalCacheFileProtection.isExcludedFromBackup(fixture.profileURL))

    try await fixture.copilot.save(conversation(for: accountA))
    let copilotURL = await fixture.copilot.databaseURL(for: accountA)
    #expect(LocalCacheFileProtection.isExcludedFromBackup(copilotURL))
    #expect(LocalCacheFileProtection.isExcludedFromBackup(copilotURL.deletingLastPathComponent()))
  }

  @Test("Purging an account removes only that account's transcripts and contacts")
  func purgeIsScopedToOneAccount() async throws {
    let fixture = try Fixture()
    try await fixture.copilot.save(conversation(for: accountA))
    try await fixture.copilot.save(conversation(for: accountB))
    await fixture.profiles.write(accountDID: accountA, did: contact, handle: "a.test", displayName: nil, avatarURL: nil)
    await fixture.profiles.write(accountDID: accountB, did: contact, handle: "b.test", displayName: nil, avatarURL: nil)
    let fileA = await fixture.copilot.databaseURL(for: accountA)
    let fileB = await fixture.copilot.databaseURL(for: accountB)

    await AccountLocalDataPurger.purge(
      accountDID: accountA,
      copilotHistory: fixture.copilot,
      profileCache: fixture.profiles
    )

    for suffix in ["", "-wal", "-shm"] {
      #expect(!FileManager.default.fileExists(atPath: fileA.path + suffix))
    }
    #expect(await fixture.profiles.read(accountDID: accountA, did: contact) == nil)
    #expect(FileManager.default.fileExists(atPath: fileB.path))
    #expect(try await fixture.copilot.conversations(for: accountB).count == 1)
    #expect(await fixture.profiles.read(accountDID: accountB, did: contact)?.handle == "b.test")
  }

  @Test("Sign-out, session end, removal and deletion all call the purger")
  func teardownPathsCallPurger() throws {
    let manager = try sourceFile("Catbird/Core/State/AppStateManager.swift")
    for signature in [
      "func logout(isManual: Bool = true) async",
      "private func retireSessionEndedAccount(_ did: String) async",
      "func removeAccount(_ userDID: String) async throws"
    ] {
      let body = try #require(functionBody(signature, in: manager), "Missing \(signature)")
      #expect(body.contains("AccountLocalDataPurger.purge(accountDID:"), "\(signature) must purge local account data")
    }
    let deletion = try sourceFile("Catbird/Features/Settings/Models/AccountDeletionFlow.swift")
    let purge = try #require(functionBody("private static func purgeFilesystemData(forDID did: String) async", in: deletion))
    #expect(purge.contains("AccountLocalDataPurger.purge(accountDID: did)"))
  }

  private func sourceFile(_ relativePath: String) throws -> String {
    let repositoryRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    return try String(contentsOf: repositoryRoot.appendingPathComponent(relativePath), encoding: .utf8)
  }

  private func functionBody(_ signature: String, in source: String) -> String? {
    guard let signatureRange = source.range(of: signature),
          let bodyStart = source[signatureRange.upperBound...].firstIndex(of: "{")
    else { return nil }
    var depth = 0
    var index = bodyStart
    while index < source.endIndex {
      switch source[index] {
      case "{": depth += 1
      case "}":
        depth -= 1
        if depth == 0 { return String(source[bodyStart...index]) }
      default: break
      }
      index = source.index(after: index)
    }
    return nil
  }
}
