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

  private final class SiriDeletionSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var deletedGroups: [String] = []
    var groups: [String] { lock.withLock { deletedGroups } }
    func record(_ groupIdentifier: String) { lock.withLock { deletedGroups.append(groupIdentifier) } }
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
    let outboxQueueURL: URL
    let siriSpy = SiriDeletionSpy()

    private static let samplePNG = Data(
      base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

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
      let samplePNG = Self.samplePNG
      avatars = ChatAvatarStore(container: directory) { _ in samplePNG }
      outboxQueueURL = directory.appendingPathComponent("composer_outbox.json")
    }

    func purge(
      _ accountDID: String,
      scope: AccountLocalDataPurgeScope,
      composerOutbox: ComposerOutbox? = nil,
      cleanupOutboxMedia: (@MainActor @Sendable (Set<String>) -> Void)? = nil,
      refreshBackgroundTasks: (@MainActor @Sendable () -> Void)? = nil
    ) async {
      let spy = siriSpy
      let outbox: ComposerOutbox
      if let composerOutbox {
        outbox = composerOutbox
      } else {
        outbox = await MainActor.run { ComposerOutbox(queueURL: outboxQueueURL) }
      }
      await AccountLocalDataPurger.purge(
        accountDID: accountDID,
        scope: scope,
        copilotHistory: copilot,
        profileCache: profiles,
        imageCache: images,
        chatAvatars: avatars,
        defaults: defaults,
        composerOutbox: outbox,
        cleanupOutboxMedia: cleanupOutboxMedia ?? { _ in },
        refreshBackgroundTasks: refreshBackgroundTasks ?? {},
        deleteSiriInteractions: { groupID in
          spy.record(groupID)
        }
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
    await fixture.profiles.write(
      accountDID: accountA, did: contact, handle: "a-view.test", displayName: "From A", avatarURL: nil)
    await fixture.profiles.write(
      accountDID: accountB, did: contact, handle: "b-view.test", displayName: "From B", avatarURL: nil)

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
      try db.execute(
        sql: """
          CREATE TABLE cached_profiles (did TEXT PRIMARY KEY, handle TEXT NOT NULL, displayName TEXT,
            avatarURL TEXT, updatedAt DATETIME NOT NULL);
          INSERT INTO cached_profiles VALUES ('did:plc:orphan', 'orphan.test', NULL, NULL, '2024-01-01 00:00:00');
          """)
    }
    try legacy.close()

    #expect(await fixture.profiles.read(accountDID: accountA, did: "did:plc:orphan") == nil)
    let pool = try await fixture.profiles.getPool()
    let (columns, rowCount) = try await pool.read { db in
      (
        try db.columns(in: "cached_profiles").map(\.name),
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM cached_profiles") ?? -1
      )
    }
    #expect(columns.contains("accountDID"))
    #expect(rowCount == 0)

    await fixture.profiles.write(
      accountDID: accountA, did: contact, handle: "after.test", displayName: nil, avatarURL: nil)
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

  @Test("A session-ended purge clears rebuildable caches and keeps Ask Catbird history")
  func sessionEndedPurgeKeepsCopilotHistory() async throws {
    let fixture = try Fixture()
    try await fixture.copilot.save(conversation(for: accountA))
    await fixture.profiles.write(accountDID: accountA, did: contact, handle: "a.test", displayName: nil, avatarURL: nil)
    let imageRevision = await fixture.images.revision(for: accountA)
    #expect(try await fixture.copilot.conversations(for: accountA).count == 1)
    #expect(await fixture.profiles.read(accountDID: accountA, did: contact) != nil)

    let avatarURL = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(contact)/a@jpeg")!
    await fixture.avatars.save([(did: contact, avatarURL: avatarURL)], accountDID: accountA)
    await fixture.avatars.save([(did: contact, avatarURL: avatarURL)], accountDID: accountB)
    let avatarFileA = try #require(
      ChatAvatarFiles.fileURL(forDID: contact, accountDID: accountA, container: fixture.directory))
    let avatarFileB = try #require(
      ChatAvatarFiles.fileURL(forDID: contact, accountDID: accountB, container: fixture.directory))
    #expect(FileManager.default.fileExists(atPath: avatarFileA.path))
    #expect(FileManager.default.fileExists(atPath: avatarFileB.path))

    await fixture.purge(accountA, scope: .rebuildableCachesOnly)

    #expect(await fixture.profiles.read(accountDID: accountA, did: contact) == nil)
    #expect(await fixture.images.revision(for: accountA) != imageRevision)
    #expect(!FileManager.default.fileExists(atPath: avatarFileA.path))
    #expect(FileManager.default.fileExists(atPath: avatarFileB.path))
    #expect(fixture.siriSpy.groups == [try #require(ChatAvatarFiles.accountDidHash(for: accountA))])
    #expect(try await fixture.copilot.conversations(for: accountA).count == 1)
    let copilotFile = await fixture.copilot.databaseURL(for: accountA)
    #expect(FileManager.default.fileExists(atPath: copilotFile.path))
  }

  @Test("A full purge clears rebuildable caches, chat avatars, Siri interactions, and Ask Catbird history")
  func fullPurgeClearsCopilotHistory() async throws {
    let fixture = try Fixture()
    try await fixture.copilot.save(conversation(for: accountA))
    await fixture.profiles.write(accountDID: accountA, did: contact, handle: "a.test", displayName: nil, avatarURL: nil)
    let avatarURL = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(contact)/a@jpeg")!
    await fixture.avatars.save([(did: contact, avatarURL: avatarURL)], accountDID: accountA)
    let avatarFileA = try #require(
      ChatAvatarFiles.fileURL(forDID: contact, accountDID: accountA, container: fixture.directory))
    let imageRevision = await fixture.images.revision(for: accountA)
    #expect(try await fixture.copilot.conversations(for: accountA).count == 1)
    #expect(FileManager.default.fileExists(atPath: avatarFileA.path))

    await fixture.purge(accountA, scope: .allLocalData)

    #expect(await fixture.profiles.read(accountDID: accountA, did: contact) == nil)
    #expect(await fixture.images.revision(for: accountA) != imageRevision)
    #expect(!FileManager.default.fileExists(atPath: avatarFileA.path))
    #expect(fixture.siriSpy.groups == [try #require(ChatAvatarFiles.accountDidHash(for: accountA))])
    #expect(try await fixture.copilot.conversations(for: accountA).isEmpty)
  }

  @Test("A full purge deletes only the departed account's Smart Reply and Ask Catbird preferences")
  @MainActor
  func fullPurgeClearsScopedPreferencesForDepartedAccountOnly() async throws {
    let fixture = try Fixture()
    ChatSmartReplyPreference.setAllowsEncryptedChats(true, for: accountA, in: fixture.defaults)
    ChatSmartReplyPreference.setAllowsEncryptedChats(true, for: accountB, in: fixture.defaults)

    let settings = AskCatbirdSettings(defaults: fixture.defaults)
    let visitDate = Date(timeIntervalSince1970: 1_750_000_000)
    for account in [accountA, accountB] {
      settings.setShowThreadSummarizePill(true, for: account)
      settings.setShowComposerWritingTools(false, for: account)
      settings.setOfferCatchUpAfterTimeAway(true, for: account)
      settings.recordFeedVisit(for: account, at: visitDate)
    }

    // rebuildableCachesOnly must keep user preferences intact.
    await fixture.purge(accountA, scope: .rebuildableCachesOnly)
    #expect(ChatSmartReplyPreference.allowsEncryptedChats(for: accountA, in: fixture.defaults))
    #expect(settings.showThreadSummarizePill(for: accountA))

    // allLocalData must delete Account A's preferences without affecting Account B.
    await fixture.purge(accountA, scope: .allLocalData)
    #expect(!ChatSmartReplyPreference.allowsEncryptedChats(for: accountA, in: fixture.defaults))
    #expect(ChatSmartReplyPreference.allowsEncryptedChats(for: accountB, in: fixture.defaults))
    #expect(!settings.showThreadSummarizePill(for: accountA))
    #expect(settings.showComposerWritingTools(for: accountA))
    #expect(!settings.offerCatchUpAfterTimeAway(for: accountA))
    #expect(settings.lastFeedVisitDate(for: accountA) == nil)
    #expect(settings.showThreadSummarizePill(for: accountB))
    #expect(!settings.showComposerWritingTools(for: accountB))
    #expect(settings.offerCatchUpAfterTimeAway(for: accountB))
    #expect(settings.lastFeedVisitDate(for: accountB) == visitDate)
  }

  @Test("One-time upgrade migration deletes legacy unscoped chat-avatars and clears ungrouped Siri donations once")
  func upgradeMigrationRunsOnce() async throws {
    let fixture = try Fixture()
    let legacyDir = ChatAvatarFiles.legacyDirectory(in: fixture.directory)
    try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
    let legacyFile = legacyDir.appendingPathComponent("legacy.jpg")
    try Data("legacy".utf8).write(to: legacyFile)

    let avatarURL = URL(string: "https://cdn.bsky.app/img/avatar/plain/\(contact)/a@jpeg")!
    await fixture.avatars.save([(did: contact, avatarURL: avatarURL)], accountDID: accountA)
    let scopedFile = try #require(
      ChatAvatarFiles.fileURL(forDID: contact, accountDID: accountA, container: fixture.directory))

    let deleteAllSpy = SiriDeletionSpy()
    await ChatAvatarPrivacyMigration.runIfNeeded(
      container: fixture.directory,
      defaults: fixture.defaults,
      deleteAllInteractions: { deleteAllSpy.record("all") }
    )

    #expect(!FileManager.default.fileExists(atPath: legacyDir.path))
    #expect(FileManager.default.fileExists(atPath: scopedFile.path))
    #expect(deleteAllSpy.groups.count == 1)
    #expect(fixture.defaults.bool(forKey: ChatAvatarPrivacyMigration.completedDefaultsKey))

    // Running again on later launches is a no-op.
    await ChatAvatarPrivacyMigration.runIfNeeded(
      container: fixture.directory,
      defaults: fixture.defaults,
      deleteAllInteractions: { deleteAllSpy.record("all") }
    )
    #expect(deleteAllSpy.groups.count == 1)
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

  @Test("Full purge clears the departing account's outbox and triggers media cleanup; rebuildableCachesOnly keeps it")
  @MainActor
  func purgeRespectsOutboxScopeAndIsolation() async throws {
    let fixture = try Fixture()
    let mediaA = "file:///tmp/SharedDrafts/draft_image_\(String(repeating: "a", count: 64)).jpg"
    let mediaB = "file:///tmp/SharedDrafts/draft_image_\(String(repeating: "b", count: 64)).jpg"
    let draftA = PostComposerDraft(
      postText: "Account A queued post",
      mediaItems: [
        CodableMediaItem(
          altText: "", aspectRatio: nil, isLoading: false, isAudioVisualizerVideo: false,
          rawVideoURLString: nil, rawImageURLString: mediaA
        )
      ],
      videoItem: nil, selectedGif: nil, selectedLanguages: [], selectedLabels: [],
      outlineTags: [], threadEntries: [], isThreadMode: false, currentThreadIndex: 0,
      parentPostURI: nil, quotedPostURI: nil
    )
    let draftB = PostComposerDraft(
      postText: "Account B queued post",
      mediaItems: [
        CodableMediaItem(
          altText: "", aspectRatio: nil, isLoading: false, isAudioVisualizerVideo: false,
          rawVideoURLString: nil, rawImageURLString: mediaB
        )
      ],
      videoItem: nil, selectedGif: nil, selectedLanguages: [], selectedLabels: [],
      outlineTags: [], threadEntries: [], isThreadMode: false, currentThreadIndex: 0,
      parentPostURI: nil, quotedPostURI: nil
    )

    let outbox = ComposerOutbox(queueURL: fixture.outboxQueueURL)
    _ = await outbox.enqueue(draft: draftA, accountDID: accountA, recordKeys: ["3lpurge0000001"])
    _ = await outbox.enqueue(draft: draftB, accountDID: accountB, recordKeys: ["3lpurge0000002"])

    final class PurgeSpy: @unchecked Sendable {
      private let lock = NSLock()
      private var cleanedURLs: Set<String> = []
      private var bgRefreshCount = 0
      var cleaned: Set<String> { lock.withLock { cleanedURLs } }
      var bgRefreshes: Int { lock.withLock { bgRefreshCount } }
      func recordCleaned(_ urls: Set<String>) { lock.withLock { cleanedURLs.formUnion(urls) } }
      func recordBGRefresh() { lock.withLock { bgRefreshCount += 1 } }
    }

    let spy = PurgeSpy()

    // Session-ended purge (.rebuildableCachesOnly) preserves outbox drafts and does not delete media.
    await fixture.purge(
      accountA,
      scope: .rebuildableCachesOnly,
      composerOutbox: outbox,
      cleanupOutboxMedia: { urls in spy.recordCleaned(urls) },
      refreshBackgroundTasks: { spy.recordBGRefresh() }
    )
    #expect(outbox.items(for: accountA).count == 1)
    #expect(outbox.items(for: accountB).count == 1)
    #expect(spy.cleaned.isEmpty)
    #expect(spy.bgRefreshes == 1)

    // Full purge (.allLocalData) removes only accountA's outbox items and passes its media to cleanup.
    await fixture.purge(
      accountA,
      scope: .allLocalData,
      composerOutbox: outbox,
      cleanupOutboxMedia: { urls in spy.recordCleaned(urls) },
      refreshBackgroundTasks: { spy.recordBGRefresh() }
    )
    #expect(outbox.items(for: accountA).isEmpty)
    #expect(outbox.items(for: accountB).count == 1)
    #expect(spy.cleaned == [mediaA])
    #expect(spy.bgRefreshes == 2)
  }

  @Test("Each teardown path names its purge scope; only a session that ended on its own keeps history")
  func teardownPathsCallPurgerWithScope() throws {
    let manager = try sourceFile("Catbird/Core/State/AppStateManager.swift")
    for (signature, scope) in [
      ("func logout(isManual: Bool = true, erasingChats: Bool = false) async", ".allLocalData"),
      ("private func retireSessionEndedAccount(_ did: String) async", ".rebuildableCachesOnly"),
      ("func removeAccount(_ userDID: String) async throws", ".allLocalData")
    ] {
      let body = try #require(functionBody(signature, in: manager), "Missing \(signature)")
      #expect(body.contains("AccountLocalDataPurger.purge(accountDID:"), "\(signature) must purge local account data")
      #expect(body.contains("scope: \(scope))"), "\(signature) must purge with \(scope)")
    }
    let deletion = try sourceFile("Catbird/Features/Settings/Models/AccountDeletionFlow.swift")
    let purge = try #require(
      functionBody("private static func purgeFilesystemData(forDID did: String) async", in: deletion))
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
