import Foundation
import SwiftData
import Testing

@testable import Catbird

@Suite("Account SwiftData and CAR purge", .serialized)
struct AccountSwiftDataAndCarPurgeTests {
  private let accountA = "did:plc:swiftdata-purge-a"
  private let accountB = "did:plc:swiftdata-purge-b"

  @Test("Full purge removes all 12 account-scoped SwiftData models, CAR files, logs, and unreferenced draft photos")
  @MainActor
  func fullPurgeErasesTargetAccountAndPreservesOtherAccount() async throws {
    let fixture = try AccountSwiftDataPurgeFixture()
    let photoOnlyA = "draft_image_\(String(repeating: "a", count: 64)).jpg"
    let photoShared = "draft_image_\(String(repeating: "c", count: 64)).jpg"
    let photoOnlyB = "draft_image_\(String(repeating: "b", count: 64)).jpg"
    for name in [photoOnlyA, photoShared, photoOnlyB] {
      try Data("jpeg".utf8).write(to: fixture.draftImagesDir.appendingPathComponent(name))
    }

    let seededA = try fixture.seedAccount(
      accountA,
      handle: "alice",
      draftImageNames: [photoOnlyA, photoShared]
    )
    let seededB = try fixture.seedAccount(
      accountB,
      handle: "bob",
      draftImageNames: [photoShared, photoOnlyB]
    )

    await fixture.purge(accountA, scope: .allLocalData)

    let context = fixture.container.mainContext
    try expectModelCounts(for: accountA, repoID: seededA.repoID, expected: 0, in: context)
    try expectModelCounts(for: accountB, repoID: seededB.repoID, expected: 1, in: context)

    #expect(!FileManager.default.fileExists(atPath: seededA.carURL.path))
    #expect(!FileManager.default.fileExists(atPath: seededA.logURL.path))
    #expect(FileManager.default.fileExists(atPath: seededB.carURL.path))
    #expect(FileManager.default.fileExists(atPath: seededB.logURL.path))

    let onlyAURL = fixture.draftImagesDir.appendingPathComponent(photoOnlyA)
    let sharedURL = fixture.draftImagesDir.appendingPathComponent(photoShared)
    let onlyBURL = fixture.draftImagesDir.appendingPathComponent(photoOnlyB)
    #expect(!FileManager.default.fileExists(atPath: onlyAURL.path))
    #expect(FileManager.default.fileExists(atPath: sharedURL.path))
    #expect(FileManager.default.fileExists(atPath: onlyBURL.path))
  }

  @Test("Rebuildable-caches-only purge preserves SwiftData records, CAR backups, logs, and draft photos")
  @MainActor
  func rebuildableCachesOnlyPreservesSwiftDataAndCarBackups() async throws {
    let fixture = try AccountSwiftDataPurgeFixture()
    let photoA = "draft_image_\(String(repeating: "d", count: 64)).jpg"
    let photoURL = fixture.draftImagesDir.appendingPathComponent(photoA)
    try Data("jpeg".utf8).write(to: photoURL)

    let seededA = try fixture.seedAccount(accountA, handle: "alice", draftImageNames: [photoA])

    await fixture.purge(accountA, scope: .rebuildableCachesOnly)

    let context = fixture.container.mainContext
    try expectModelCounts(for: accountA, repoID: seededA.repoID, expected: 1, in: context)
    #expect(FileManager.default.fileExists(atPath: seededA.carURL.path))
    #expect(FileManager.default.fileExists(atPath: seededA.logURL.path))
    #expect(FileManager.default.fileExists(atPath: photoURL.path))
  }

  @Test("Missing CAR file on disk does not block SwiftData and parsing log cleanup")
  @MainActor
  func missingCarFileDoesNotBlockPurge() async throws {
    let fixture = try AccountSwiftDataPurgeFixture()
    let seededA = try fixture.seedAccount(
      accountA,
      handle: "missing-car",
      draftImageNames: [],
      createCarOnDisk: false
    )

    await fixture.purge(accountA, scope: .allLocalData)

    let context = fixture.container.mainContext
    try expectModelCounts(for: accountA, repoID: seededA.repoID, expected: 0, in: context)
    #expect(!FileManager.default.fileExists(atPath: seededA.logURL.path))
  }

  @Test("AccountDeletionFlow delegates SwiftData and CAR erasure to AccountLocalDataPurger")
  func accountDeletionFlowDelegatesToAccountLocalDataPurger() throws {
    let repositoryRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let source = try String(
      contentsOf: repositoryRoot.appendingPathComponent(
        "Catbird/Features/Settings/Models/AccountDeletionFlow.swift"
      ),
      encoding: .utf8
    )
    #expect(!source.contains("private static func purgeSwiftData("))
    #expect(source.contains("AccountLocalDataPurger.purge("))
  }

  @MainActor
  private func expectModelCounts(
    for did: String,
    repoID: UUID,
    expected: Int,
    in context: ModelContext
  ) throws {
    let settingsId = AppSettingsModel.settingsId(for: did)
    let settingsDesc = FetchDescriptor<AppSettingsModel>(predicate: #Predicate { $0.id == settingsId })
    let prefsDesc = FetchDescriptor<Preferences>(predicate: #Predicate { $0.accountDID == did })
    let draftsDesc = FetchDescriptor<DraftPost>(predicate: #Predicate { $0.accountDID == did })
    let backupsDesc = FetchDescriptor<BackupRecord>(predicate: #Predicate { $0.userDID == did })
    let configDesc = FetchDescriptor<BackupConfiguration>(predicate: #Predicate { $0.userDID == did })
    let repoDesc = FetchDescriptor<RepositoryRecord>(predicate: #Predicate { $0.userDID == did })

    #expect(try context.fetch(settingsDesc).count == expected)
    #expect(try context.fetch(prefsDesc).count == expected)
    #expect(try context.fetch(draftsDesc).count == expected)
    #expect(try context.fetch(backupsDesc).count == expected)
    #expect(try context.fetch(configDesc).count == expected)
    #expect(try context.fetch(repoDesc).count == expected)

    let atProtoDesc = FetchDescriptor<ParsedATProtocolRecord>(
      predicate: #Predicate { $0.repositoryRecordID == repoID }
    )
    let postDesc = FetchDescriptor<ParsedPost>(predicate: #Predicate { $0.repositoryRecordID == repoID })
    let profileDesc = FetchDescriptor<ParsedProfile>(predicate: #Predicate { $0.repositoryRecordID == repoID })
    let mediaDesc = FetchDescriptor<ParsedMedia>(predicate: #Predicate { $0.repositoryRecordID == repoID })
    let connDesc = FetchDescriptor<ParsedConnection>(predicate: #Predicate { $0.repositoryRecordID == repoID })
    let unkDesc = FetchDescriptor<ParsedUnknownRecord>(predicate: #Predicate { $0.repositoryRecordID == repoID })

    #expect(try context.fetch(atProtoDesc).count == expected)
    #expect(try context.fetch(postDesc).count == expected)
    #expect(try context.fetch(profileDesc).count == expected)
    #expect(try context.fetch(mediaDesc).count == expected)
    #expect(try context.fetch(connDesc).count == expected)
    #expect(try context.fetch(unkDesc).count == expected)
  }
}

private final class AccountSwiftDataPurgeFixture {
  let root: URL
  let suiteName: String
  let defaults: UserDefaults
  let container: ModelContainer
  let documentsDir: URL
  let backupsDir: URL
  let draftImagesDir: URL
  let copilot: CopilotHistoryStore
  let profiles: Catbird.ProfileCacheDatabase
  let images: MLSImageCache
  let avatars: ChatAvatarStore
  let outboxQueueURL: URL

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("AccountSwiftDataPurge-\(UUID().uuidString)", isDirectory: true)
    documentsDir = root.appendingPathComponent("Documents", isDirectory: true)
    backupsDir = documentsDir.appendingPathComponent("Backups", isDirectory: true)
    draftImagesDir = root.appendingPathComponent("SharedDrafts", isDirectory: true)
    for dir in [root, documentsDir, backupsDir, draftImagesDir] {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    suiteName = "AccountSwiftDataPurge.\(UUID().uuidString)"
    defaults = try #require(UserDefaults(suiteName: suiteName))
    container = try CatbirdSwiftDataStore.makeInMemoryContainer()
    copilot = CopilotHistoryStore(
      baseDirectory: root.appendingPathComponent("CopilotHistory", isDirectory: true),
      defaults: defaults
    )
    profiles = Catbird.ProfileCacheDatabase(
      databaseURL: root.appendingPathComponent("profile_cache.db")
    )
    images = MLSImageCache(
      baseCacheDir: root.appendingPathComponent("mls-images", isDirectory: true)
    )
    avatars = ChatAvatarStore(container: root) { _ in Data() }
    outboxQueueURL = root.appendingPathComponent("composer_outbox.json")
  }

  struct SeededAccount {
    let carURL: URL
    let logURL: URL
    let repoID: UUID
  }

  @MainActor
  func seedAccount(
    _ did: String,
    handle: String,
    draftImageNames: [String],
    createCarOnDisk: Bool = true
  ) throws -> SeededAccount {
    let context = container.mainContext
    context.insert(AppSettingsModel(accountDID: did))
    let prefs = Preferences()
    prefs.accountDID = did
    context.insert(prefs)
    try insertDraft(for: did, handle: handle, imageNames: draftImageNames, in: context)

    let carFilename = "backup-\(handle).car"
    let carURL = backupsDir.appendingPathComponent(carFilename)
    if createCarOnDisk {
      try Data("car-\(handle)".utf8).write(to: carURL)
    }
    let backupRecord = BackupRecord(
      userDID: did,
      userHandle: handle,
      filePath: "Backups/\(carFilename)",
      fileSize: 16,
      carDataHash: "hash-\(handle)",
      status: .completed
    )
    context.insert(backupRecord)
    context.insert(BackupConfiguration(userDID: did))

    let logURL = root.appendingPathComponent("parse-\(handle).log")
    try Data("log-\(handle)".utf8).write(to: logURL)
    let repoID = UUID()
    let repoRecord = RepositoryRecord(
      id: repoID,
      backupRecordID: backupRecord.id,
      userDID: did,
      userHandle: handle,
      parsingLogFileURL: logURL,
      originalCarSize: 16
    )
    context.insert(repoRecord)
    insertParsedRecords(for: repoID, in: context)

    try context.save()
    return SeededAccount(carURL: carURL, logURL: logURL, repoID: repoID)
  }

  @MainActor
  private func insertDraft(
    for did: String,
    handle: String,
    imageNames: [String],
    in context: ModelContext
  ) throws {
    let mediaItems = imageNames.map { name in
      CodableMediaItem(
        altText: "",
        aspectRatio: nil,
        isLoading: false,
        isAudioVisualizerVideo: false,
        rawVideoURLString: nil,
        rawImageURLString: draftImagesDir.appendingPathComponent(name).absoluteString
      )
    }
    let draft = PostComposerDraft(
      postText: "Draft for \(handle)",
      mediaItems: mediaItems,
      videoItem: nil,
      selectedGif: nil,
      selectedLanguages: [],
      selectedLabels: [],
      outlineTags: [],
      threadEntries: [],
      isThreadMode: false,
      currentThreadIndex: 0,
      parentPostURI: nil,
      quotedPostURI: nil
    )
    context.insert(try DraftPost.create(from: draft, accountDID: did))
  }

  @MainActor
  private func insertParsedRecords(for repoID: UUID, in context: ModelContext) {
    insertCoreParsedRecords(for: repoID, in: context)
    insertSecondaryParsedRecords(for: repoID, in: context)
  }

  @MainActor
  private func insertCoreParsedRecords(for repoID: UUID, in context: ModelContext) {
    context.insert(
      ParsedATProtocolRecord(
        repositoryRecordID: repoID,
        recordURI: "at://\(repoID)/app.bsky.feed.post/1",
        recordKey: "1",
        collectionType: "app.bsky.feed.post",
        recordData: Data("{}".utf8),
        recordCID: "cid-1",
        parseSuccessful: true,
        parseConfidence: 1.0
      )
    )
    context.insert(
      ParsedPost(
        repositoryRecordID: repoID,
        recordKey: "1",
        text: "hello",
        createdAt: Date(),
        rawCBORData: Data([0x01]),
        recordCID: "cid-post"
      )
    )
    context.insert(
      ParsedProfile(
        repositoryRecordID: repoID,
        recordKey: "self",
        displayName: "User",
        rawCBORData: Data([0x02]),
        recordCID: "cid-profile"
      )
    )
  }

  @MainActor
  private func insertSecondaryParsedRecords(for repoID: UUID, in context: ModelContext) {
    context.insert(
      ParsedMedia(
        repositoryRecordID: repoID,
        recordKey: "1",
        mediaType: "image",
        blobCID: "cid-blob",
        rawCBORData: Data([0x03])
      )
    )
    context.insert(
      ParsedConnection(
        repositoryRecordID: repoID,
        recordKey: "1",
        targetUserDID: "did:plc:other",
        connectionType: "follow",
        createdAt: Date(),
        rawCBORData: Data([0x04]),
        recordCID: "cid-conn"
      )
    )
    context.insert(
      ParsedUnknownRecord(
        repositoryRecordID: repoID,
        recordKey: "1",
        recordType: "app.unknown",
        rawCBORData: Data([0x05]),
        recordCID: "cid-unk"
      )
    )
  }

  func purge(_ did: String, scope: AccountLocalDataPurgeScope) async {
    let outbox = await MainActor.run { ComposerOutbox(queueURL: outboxQueueURL) }
    await AccountLocalDataPurger.purge(
      accountDID: did,
      scope: scope,
      copilotHistory: copilot,
      profileCache: profiles,
      imageCache: images,
      chatAvatars: avatars,
      defaults: defaults,
      composerOutbox: outbox,
      modelContainer: container,
      backupDocumentsDirectory: documentsDir,
      draftImagesDirectory: draftImagesDir,
      refreshBackgroundTasks: {},
      deleteSiriInteractions: { _ in }
    )
  }

  deinit {
    defaults.removePersistentDomain(forName: suiteName)
    try? FileManager.default.removeItem(at: root)
  }
}
