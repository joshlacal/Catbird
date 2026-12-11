import CatbirdMLSCore
import CoreGraphics
import Foundation
import GRDB
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Catbird

/// Private Ask Catbird transcripts and cached chat contacts must leave the
/// device with their account, stay out of backups, and never cross accounts.
@Suite("Account local data purge", .serialized)
struct AccountLocalDataPurgerTests {
  private let accountA = "did:plc:purge-account-a"
  private let accountB = "did:plc:purge-account-b"
  private let contact = "did:plc:shared-contact"

  private final class RevokedGroups: @unchecked Sendable {
    private let lock = NSLock()
    private var hashes: [String] = []
    var recorded: [String] { lock.withLock { hashes } }
    func record(_ hash: String) { lock.withLock { hashes.append(hash) } }
  }

  private static func samplePNGData() throws -> Data {
    let context = try #require(CGContext(
      data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    let image = try #require(context.makeImage())
    let output = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(
      output, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
  }

  private final class Fixture {
    let directory: URL
    let suiteName: String
    let defaults: UserDefaults
    let copilot: CopilotHistoryStore
    let profiles: Catbird.ProfileCacheDatabase
    let profileURL: URL
    let images: MLSImageCache
    let avatars: ChatAvatarStore
    let revokedInteractions = RevokedGroups()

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
      images = MLSImageCache(baseCacheDir: directory.appendingPathComponent("mls-images", isDirectory: true))
      let png = try AccountLocalDataPurgerTests.samplePNGData()
      avatars = ChatAvatarStore(container: directory) { _ in png }
    }

    func purge(_ accountDID: String, scope: AccountLocalDataPurgeScope) async {
      let recorder = revokedInteractions
      await AccountLocalDataPurger.purge(
        accountDID: accountDID,
        scope: scope,
        copilotHistory: copilot,
        profileCache: profiles,
        imageCache: images,
        chatAvatars: avatars,
        revokeInteractions: { recorder.record($0) }
      )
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

  @Test("A full purge removes only that account's transcripts and contacts")
  func purgeIsScopedToOneAccount() async throws {
    let fixture = try Fixture()
    try await fixture.copilot.save(conversation(for: accountA))
    try await fixture.copilot.save(conversation(for: accountB))
    await fixture.profiles.write(accountDID: accountA, did: contact, handle: "a.test", displayName: nil, avatarURL: nil)
    await fixture.profiles.write(accountDID: accountB, did: contact, handle: "b.test", displayName: nil, avatarURL: nil)
    let fileA = await fixture.copilot.databaseURL(for: accountA)
    let fileB = await fixture.copilot.databaseURL(for: accountB)

    #expect(FileManager.default.fileExists(atPath: fileA.path))
    #expect(await fixture.profiles.read(accountDID: accountA, did: contact) != nil)

    await fixture.purge(accountA, scope: .allLocalData)

    for suffix in ["", "-wal", "-shm"] {
      #expect(!FileManager.default.fileExists(atPath: fileA.path + suffix))
    }
    #expect(await fixture.profiles.read(accountDID: accountA, did: contact) == nil)
    #expect(FileManager.default.fileExists(atPath: fileB.path))
    #expect(try await fixture.copilot.conversations(for: accountB).count == 1)
    #expect(await fixture.profiles.read(accountDID: accountB, did: contact)?.handle == "b.test")
  }

  @Test("A session-ended purge clears rebuildable caches, chat avatars, and Siri interactions while keeping Ask Catbird history")
  func sessionEndedPurgeKeepsCopilotHistory() async throws {
    let fixture = try Fixture()
    let avatarURL = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(contact)/a@jpeg")!
    try await fixture.copilot.save(conversation(for: accountA))
    await fixture.profiles.write(accountDID: accountA, did: contact, handle: "a.test", displayName: nil, avatarURL: nil)
    await fixture.avatars.save([(did: contact, avatarURL: avatarURL)], accountDID: accountA)
    await fixture.avatars.save([(did: contact, avatarURL: avatarURL)], accountDID: accountB)
    let avatarFileA = try #require(ChatAvatarFiles.fileURL(forDID: contact, accountDID: accountA, container: fixture.directory))
    let avatarFileB = try #require(ChatAvatarFiles.fileURL(forDID: contact, accountDID: accountB, container: fixture.directory))
    let imageRevision = await fixture.images.revision(for: accountA)
    #expect(try await fixture.copilot.conversations(for: accountA).count == 1)
    #expect(await fixture.profiles.read(accountDID: accountA, did: contact) != nil)
    #expect(FileManager.default.fileExists(atPath: avatarFileA.path))
    #expect(FileManager.default.fileExists(atPath: avatarFileB.path))

    await fixture.purge(accountA, scope: .rebuildableCachesOnly)

    #expect(await fixture.profiles.read(accountDID: accountA, did: contact) == nil)
    #expect(await fixture.images.revision(for: accountA) != imageRevision)
    #expect(!FileManager.default.fileExists(atPath: avatarFileA.path))
    #expect(FileManager.default.fileExists(atPath: avatarFileB.path))
    #expect(fixture.revokedInteractions.recorded == [try MLSAppGroupStorage.accountDidHash(for: accountA)])
    #expect(try await fixture.copilot.conversations(for: accountA).count == 1)
    let copilotFile = await fixture.copilot.databaseURL(for: accountA)
    #expect(FileManager.default.fileExists(atPath: copilotFile.path))
  }

  @Test("A full purge clears rebuildable caches, chat avatars, Siri interactions, and Ask Catbird history")
  func fullPurgeClearsCopilotHistory() async throws {
    let fixture = try Fixture()
    let avatarURL = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(contact)/a@jpeg")!
    try await fixture.copilot.save(conversation(for: accountA))
    await fixture.profiles.write(accountDID: accountA, did: contact, handle: "a.test", displayName: nil, avatarURL: nil)
    await fixture.avatars.save([(did: contact, avatarURL: avatarURL)], accountDID: accountA)
    await fixture.avatars.save([(did: contact, avatarURL: avatarURL)], accountDID: accountB)
    let avatarFileA = try #require(ChatAvatarFiles.fileURL(forDID: contact, accountDID: accountA, container: fixture.directory))
    let avatarFileB = try #require(ChatAvatarFiles.fileURL(forDID: contact, accountDID: accountB, container: fixture.directory))
    let imageRevision = await fixture.images.revision(for: accountA)
    #expect(try await fixture.copilot.conversations(for: accountA).count == 1)
    #expect(FileManager.default.fileExists(atPath: avatarFileA.path))

    await fixture.purge(accountA, scope: .allLocalData)

    #expect(await fixture.profiles.read(accountDID: accountA, did: contact) == nil)
    #expect(await fixture.images.revision(for: accountA) != imageRevision)
    #expect(!FileManager.default.fileExists(atPath: avatarFileA.path))
    #expect(FileManager.default.fileExists(atPath: avatarFileB.path))
    #expect(fixture.revokedInteractions.recorded == [try MLSAppGroupStorage.accountDidHash(for: accountA)])
    #expect(try await fixture.copilot.conversations(for: accountA).isEmpty)
  }

  @Test("A profile write that started before a purge does not re-create the purged rows")
  func lateWriteAfterPurgeIsDropped() async throws {
    let fixture = try Fixture()
    let row = [(did: contact, handle: "a.test", displayName: String?.none, avatarURL: String?.none)]
    let staleGeneration = await fixture.profiles.purgeGeneration(accountDID: accountA)
    let otherGeneration = await fixture.profiles.purgeGeneration(accountDID: accountB)

    await fixture.profiles.clear(accountDID: accountA)
    await fixture.profiles.write(accountDID: accountA, profiles: row, ifPurgeGeneration: staleGeneration)
    #expect(await fixture.profiles.read(accountDID: accountA, did: contact) == nil)

    // Positive controls: a write that saw the current generation lands, and
    // another account's generation is unaffected by the purge.
    let freshGeneration = await fixture.profiles.purgeGeneration(accountDID: accountA)
    await fixture.profiles.write(accountDID: accountA, profiles: row, ifPurgeGeneration: freshGeneration)
    #expect(await fixture.profiles.read(accountDID: accountA, did: contact)?.handle == "a.test")
    await fixture.profiles.write(accountDID: accountB, profiles: row, ifPurgeGeneration: otherGeneration)
    #expect(await fixture.profiles.read(accountDID: accountB, did: contact)?.handle == "a.test")
  }

  @Test("Each teardown path names its purge scope; only a session that ended on its own keeps history")
  func teardownPathsCallPurgerWithScope() throws {
    let manager = try sourceFile("Catbird/Core/State/AppStateManager.swift")
    for (signature, scope) in [
      ("func logout(isManual: Bool = true) async", ".allLocalData"),
      ("private func retireSessionEndedAccount(_ did: String) async", ".rebuildableCachesOnly"),
      ("func removeAccount(_ userDID: String) async throws", ".allLocalData")
    ] {
      let body = try #require(functionBody(signature, in: manager), "Missing \(signature)")
      #expect(body.contains("AccountLocalDataPurger.purge(accountDID:"), "\(signature) must purge local account data")
      #expect(body.contains("scope: \(scope))"), "\(signature) must purge with \(scope)")
    }
    let deletion = try sourceFile("Catbird/Features/Settings/Models/AccountDeletionFlow.swift")
    let purge = try #require(functionBody("private static func purgeFilesystemData(forDID did: String) async", in: deletion))
    #expect(purge.contains("AccountLocalDataPurger.purge(accountDID: did, scope: .allLocalData)"))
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
