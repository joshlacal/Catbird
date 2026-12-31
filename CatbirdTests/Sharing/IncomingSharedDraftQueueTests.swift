import CatbirdShared
import Foundation
import Petrel
import SwiftData
import Testing
@testable import Catbird

@Suite("IncomingSharedDraftHandler pending share queue", .serialized)
@MainActor
struct IncomingSharedDraftQueueTests {
  private let accountA = "did:plc:queue-account-a"
  private let accountB = "did:plc:queue-account-b"

  @Test func twoSavesInARowBeforeAppOpensImportBothEntriesAndPreserveBothMedia() async throws {
    let fixture = try makeFixture()
    defer { fixture.cleanup() }

    let firstBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x11])
    let secondBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x02, 0x22])

    let firstCommitted = try stageShare(
      accountDID: accountA,
      text: "First queued share",
      imageName: "photo-1.jpg",
      imageBytes: firstBytes,
      in: fixture
    )
    let secondCommitted = try stageShare(
      accountDID: accountA,
      text: "Second queued share",
      imageName: "photo-2.jpg",
      imageBytes: secondBytes,
      in: fixture
    )

    #expect(PendingSharedDraftQueue.loadEntries(from: fixture.defaults).count == 2)

    let scene = try await makeSceneWithDraftStorage(accountDID: accountA)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: fixture.defaults,
      accountDID: accountA,
      coordinator: scene.coordinator,
      preferredSceneID: scene.sceneID,
      sharedDraftsDirectory: fixture.sharedDraftsDir
    )?.value

    #expect(PendingSharedDraftQueue.loadEntries(from: fixture.defaults).isEmpty)
    #expect(scene.context.postComposerRequest != nil)

    let activeDraft = try #require(scene.context.composerEditingSession.snapshot()?.draft)
    #expect(activeDraft.postText == "Second queued share")
    let secondManagedURLString = try #require(activeDraft.mediaItems.first?.rawImageURLString)
    let secondManagedURL = try #require(URL(string: secondManagedURLString))
    #expect(try Data(contentsOf: secondManagedURL) == secondBytes)

    await scene.appState.composerDraftManager.loadSavedDrafts()
    let archived = try #require(scene.appState.composerDraftManager.savedDrafts.first)
    let archivedDraft = try archived.decodeDraft()
    #expect(archivedDraft.postText == "First queued share")
    let firstManagedURLString = try #require(archivedDraft.mediaItems.first?.rawImageURLString)
    let firstManagedURL = try #require(URL(string: firstManagedURLString))
    #expect(try Data(contentsOf: firstManagedURL) == firstBytes)

    for url in firstCommitted.imageURLs + secondCommitted.imageURLs {
      #expect(!FileManager.default.fileExists(atPath: url.path))
    }
  }

  @Test func twoSavesForDifferentAccountsKeepBothMediaPresentAfterFirstImport() async throws {
    let fixture = try makeFixture()
    defer { fixture.cleanup() }
    fixture.defaults.set([accountA, accountB], forKey: IncomingSharedDraftHandler.knownAccountDIDsKey)

    let imageABytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0xAA, 0x01])
    let imageBBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0xBB, 0x02])
    let committedA = try stageShare(
      accountDID: accountA, text: "Draft for Account A",
      imageName: "photo-a.jpg", imageBytes: imageABytes, in: fixture
    )
    let committedB = try stageShare(
      accountDID: accountB, text: "Draft for Account B",
      imageName: "photo-b.jpg", imageBytes: imageBBytes, in: fixture
    )
    #expect(PendingSharedDraftQueue.loadEntries(from: fixture.defaults).count == 2)

    // First import: Account A opens Catbird.
    let sceneA = try await makeSceneWithDraftStorage(accountDID: accountA)
    await importPending(for: accountA, in: sceneA, fixture: fixture)

    let draftA = try #require(sceneA.context.composerEditingSession.snapshot()?.draft)
    #expect(draftA.postText == "Draft for Account A")
    let managedAURLString = try #require(draftA.mediaItems.first?.rawImageURLString)
    let managedAURL = try #require(URL(string: managedAURLString))
    #expect(try Data(contentsOf: managedAURL) == imageABytes)
    for url in committedA.imageURLs {
      #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    // After the first import, Account B's queued entry and staged media must still be present.
    let remainingAfterFirst = PendingSharedDraftQueue.loadEntries(from: fixture.defaults)
    #expect(remainingAfterFirst.count == 1)
    #expect(remainingAfterFirst.first?.payload.accountDID == accountB)
    let stagedBURL = try #require(committedB.imageURLs.first)
    #expect(try Data(contentsOf: stagedBURL) == imageBBytes)

    // Second import: Account B activates.
    let sceneB = try await makeSceneWithDraftStorage(accountDID: accountB)
    await importPending(for: accountB, in: sceneB, fixture: fixture)

    let draftB = try #require(sceneB.context.composerEditingSession.snapshot()?.draft)
    #expect(draftB.postText == "Draft for Account B")
    let managedBURLString = try #require(draftB.mediaItems.first?.rawImageURLString)
    let managedBURL = try #require(URL(string: managedBURLString))
    #expect(try Data(contentsOf: managedBURL) == imageBBytes)
    #expect(try Data(contentsOf: managedAURL) == imageABytes)
    #expect(PendingSharedDraftQueue.loadEntries(from: fixture.defaults).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: stagedBURL.path))
  }

  @Test func legacySingleSlotPayloadIsStillReadOnceAlongsidePendingQueue() async throws {
    let fixture = try makeFixture()
    defer { fixture.cleanup() }

    let legacyPayload = SharedIncomingPayload(
      accountDID: accountA,
      text: "Legacy single-slot share",
      urls: [],
      imageURLs: [],
      images: nil,
      videoURLs: []
    )
    fixture.defaults.set(
      try JSONEncoder().encode(legacyPayload),
      forKey: IncomingSharedDraftHandler.payloadKey
    )

    _ = try stageShare(
      accountDID: accountA,
      text: "Queued share",
      imageName: nil,
      imageBytes: nil,
      in: fixture
    )

    let scene = try await makeSceneWithDraftStorage(accountDID: accountA)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: fixture.defaults,
      accountDID: accountA,
      coordinator: scene.coordinator,
      preferredSceneID: scene.sceneID,
      sharedDraftsDirectory: fixture.sharedDraftsDir
    )?.value

    #expect(fixture.defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) == nil)
    #expect(PendingSharedDraftQueue.loadEntries(from: fixture.defaults).isEmpty)
    #expect(scene.context.composerEditingSession.snapshot()?.draft.postText == "Queued share")

    await scene.appState.composerDraftManager.loadSavedDrafts()
    let archived = try #require(scene.appState.composerDraftManager.savedDrafts.first)
    #expect(try archived.decodeDraft().postText == "Legacy single-slot share")
  }

  @Test func overLimitTextPassesThroughStagingAndImportUnchanged() async throws {
    let fixture = try makeFixture()
    defer { fixture.cleanup() }

    let overLimitText = String(repeating: "Over-limit thread text. ", count: 20)
    #expect(ShareComposerHelpers.remainingGraphemes(for: overLimitText) < 0)

    _ = try stageShare(
      accountDID: accountA,
      text: overLimitText,
      imageName: nil,
      imageBytes: nil,
      in: fixture
    )

    let scene = try await makeSceneWithDraftStorage(accountDID: accountA)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: fixture.defaults,
      accountDID: accountA,
      coordinator: scene.coordinator,
      preferredSceneID: scene.sceneID,
      sharedDraftsDirectory: fixture.sharedDraftsDir
    )?.value

    let importedDraft = try #require(scene.context.composerEditingSession.snapshot()?.draft)
    #expect(importedDraft.postText == overLimitText)
    #expect(PendingSharedDraftQueue.loadEntries(from: fixture.defaults).isEmpty)
  }
}

// MARK: - Helpers

extension IncomingSharedDraftQueueTests {
  private struct QueueFixture {
    let suiteName: String
    let defaults: UserDefaults
    let containerURL: URL
    let sharedDraftsDir: URL

    func cleanup() {
      defaults.removePersistentDomain(forName: suiteName)
      try? FileManager.default.removeItem(at: containerURL)
    }
  }

  private struct SceneWithStorage {
    let appState: AppState
    let context: SceneNavigationContext
    let coordinator: SceneRouteCoordinator
    let sceneID: UUID
    let modelContainer: ModelContainer
  }

  private func importPending(
    for accountDID: String,
    in scene: SceneWithStorage,
    fixture: QueueFixture
  ) async {
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: fixture.defaults,
      accountDID: accountDID,
      coordinator: scene.coordinator,
      preferredSceneID: scene.sceneID,
      sharedDraftsDirectory: fixture.sharedDraftsDir
    )?.value
  }

  private func makeFixture() throws -> QueueFixture {
    let suiteName = "test.incoming.queue.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    let containerURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("IncomingQueueTests-\(UUID().uuidString)", isDirectory: true)
    let sharedDraftsDir = containerURL.appendingPathComponent(
      AppGroupConstants.ContainerPaths.sharedDraftsDirectory,
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: sharedDraftsDir, withIntermediateDirectories: true)
    return QueueFixture(
      suiteName: suiteName,
      defaults: defaults,
      containerURL: containerURL,
      sharedDraftsDir: sharedDraftsDir
    )
  }

  private func stageShare(
    accountDID: String,
    text: String,
    imageName: String?,
    imageBytes: Data?,
    in fixture: QueueFixture
  ) throws -> ShareDraftCommitResult {
    let coordinator = ShareDraftStagingCoordinator(
      defaults: fixture.defaults,
      containerURL: fixture.containerURL,
      fileManager: .default
    )
    var imageURLs: [URL] = []
    if let imageName, let imageBytes {
      let sessionDir = try #require(coordinator.makeSessionStagingDirectory(for: accountDID))
      let fileURL = sessionDir.appendingPathComponent(imageName)
      try imageBytes.write(to: fileURL, options: .atomic)
      coordinator.trackTemporaryFiles([fileURL])
      imageURLs = [fileURL]
    }
    let result = coordinator.stageAndCommit(
      ShareDraftStagingRequest(
        accountDID: accountDID,
        text: text,
        urls: [],
        imageURLs: imageURLs,
        videoURLs: []
      )
    )
    switch result {
    case .success(let commit):
      return commit
    case .failure(let error):
      throw error
    }
  }

  private func makeSceneWithDraftStorage(accountDID: String) async throws -> SceneWithStorage {
    let client = await ATProtoClient(
      baseURL: URL(string: "https://incoming-queue-test.invalid")!
    )
    let appState = AppState(userDID: accountDID, client: client)
    retainedSharedDraftTestStates.append(appState)

    let modelContainer = try ModelContainer(
      for: DraftPost.self,
      configurations: .init(isStoredInMemoryOnly: true)
    )
    appState.composerDraftManager.configureForTesting(modelContext: modelContainer.mainContext)

    let sceneID = UUID()
    let context = SceneNavigationContext(appState: appState, sceneID: sceneID)
    let coordinator = SceneRouteCoordinator()
    coordinator.register(context)
    coordinator.setActive(sceneID: sceneID, isActive: true)

    return SceneWithStorage(
      appState: appState,
      context: context,
      coordinator: coordinator,
      sceneID: sceneID,
      modelContainer: modelContainer
    )
  }
}
