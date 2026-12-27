import CatbirdShared
import Foundation
import SwiftData
import Petrel
import Testing

@testable import Catbird

@Suite("IncomingSharedDraftHandler copied video cleanup", .serialized)
@MainActor
struct IncomingSharedDraftVideoCleanupTests {
  private let accountA = "did:plc:video-cleanup-a"
  private let accountB = "did:plc:video-cleanup-b"

  @Test func clearStagedDraftsRemovesCopiedVideoAfterQueuedMaterialization() async throws {
    let suiteName = "test.video-cleanup.clear.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sharedDraftsDir = try makeTempSharedDraftsDir()
    defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

    let incomingVideoURL = try makeIncomingVideoFile(
      accountDID: accountA, name: "cancel-queued.mov", sharedDraftsDir: sharedDraftsDir
    )
    let payload = SharedIncomingPayload(
      accountDID: accountA, text: "Queued video to clear", urls: [],
      imageURLs: [], images: nil, videoURLs: [incomingVideoURL.absoluteString]
    )
    defaults.set(try JSONEncoder().encode(payload), forKey: IncomingSharedDraftHandler.payloadKey)

    let scene = await makeScene(accountDID: accountA, active: false)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: scene.coordinator,
      preferredSceneID: scene.sceneID, now: 100, sharedDraftsDirectory: sharedDraftsDir
    )?.value
    #expect(try capturedMediaFiles(in: sharedDraftsDir).count == 1)

    await IncomingSharedDraftHandler.clearStagedDrafts(
      for: accountA, defaults: defaults, sharedDraftsDirectory: sharedDraftsDir
    )?.value

    #expect(try capturedMediaFiles(in: sharedDraftsDir).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: incomingVideoURL.path))
    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) == nil)
  }

  @Test func disconnectedSceneDropCleansCopiedVideoAndRetainsSourceForRetry() async throws {
    let suiteName = "test.video-cleanup.invalidated.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sharedDraftsDir = try makeTempSharedDraftsDir()
    defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

    let incomingVideoURL = try makeIncomingVideoFile(
      accountDID: accountA, name: "retry-clip.mov", sharedDraftsDir: sharedDraftsDir
    )
    let payload = SharedIncomingPayload(
      accountDID: accountA, text: "Retry video share", urls: [],
      imageURLs: [], images: nil, videoURLs: [incomingVideoURL.absoluteString]
    )
    defaults.set(try JSONEncoder().encode(payload), forKey: IncomingSharedDraftHandler.payloadKey)

    let disconnectedScene = await makeScene(accountDID: accountA)
    disconnectedScene.coordinator.disconnect(sceneID: disconnectedScene.sceneID)

    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: disconnectedScene.coordinator,
      preferredSceneID: disconnectedScene.sceneID, sharedDraftsDirectory: sharedDraftsDir
    )?.value

    #expect(disconnectedScene.context.postComposerRequest == nil)
    #expect(try capturedMediaFiles(in: sharedDraftsDir).isEmpty)
    #expect(FileManager.default.fileExists(atPath: incomingVideoURL.path))
    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) != nil)

    let retryScene = await makeScene(accountDID: accountA)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: retryScene.coordinator,
      preferredSceneID: retryScene.sceneID, sharedDraftsDirectory: sharedDraftsDir
    )?.value

    #expect(retryScene.context.postComposerRequest != nil)
    #expect(try capturedMediaFiles(in: sharedDraftsDir).count == 1)
    #expect(!FileManager.default.fileExists(atPath: incomingVideoURL.path))
  }

  @Test func supersedingPayloadCleansSupersededCopiedVideo() async throws {
    let suiteName = "test.video-cleanup.supersede.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sharedDraftsDir = try makeTempSharedDraftsDir()
    defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

    let firstVideoURL = try makeIncomingVideoFile(
      accountDID: accountA, name: "first.mov", sharedDraftsDir: sharedDraftsDir
    )
    let secondVideoURL = try makeIncomingVideoFile(
      accountDID: accountA, name: "second.mov", sharedDraftsDir: sharedDraftsDir
    )
    let firstPayload = SharedIncomingPayload(
      accountDID: accountA, text: "First video", urls: [],
      imageURLs: [], images: nil, videoURLs: [firstVideoURL.absoluteString]
    )
    let secondPayload = SharedIncomingPayload(
      accountDID: accountA, text: "Second video", urls: [],
      imageURLs: [], images: nil, videoURLs: [secondVideoURL.absoluteString]
    )
    defaults.set(try JSONEncoder().encode(firstPayload), forKey: IncomingSharedDraftHandler.payloadKey)

    let scene = await makeScene(accountDID: accountA, active: false)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: scene.coordinator,
      preferredSceneID: scene.sceneID, now: 100, sharedDraftsDirectory: sharedDraftsDir
    )?.value
    let firstCopied = try capturedMediaFiles(in: sharedDraftsDir)
    #expect(firstCopied.count == 1)

    defaults.set(try JSONEncoder().encode(secondPayload), forKey: IncomingSharedDraftHandler.payloadKey)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: scene.coordinator,
      preferredSceneID: scene.sceneID, now: 101, sharedDraftsDirectory: sharedDraftsDir
    )?.value

    scene.coordinator.setActive(sceneID: scene.sceneID, isActive: true)
    let remaining = try capturedMediaFiles(in: sharedDraftsDir)
    #expect(remaining.count == 1)
    #expect(remaining != firstCopied)
    #expect(scene.context.composerEditingSession.snapshot()?.draft.postText == "Second video")
  }

  @Test func replacingAnOpenSharedVideoKeepsItForTheArchivedDraft() async throws {
    let suiteName = "test.video-cleanup.replace.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sharedDraftsDir = try makeTempSharedDraftsDir()
    defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

    let scene = await makeScene(accountDID: accountA)
    // Replacing an open composer archives it first, which needs draft storage as in the app.
    let container = try ModelContainer(for: DraftPost.self, configurations: .init(isStoredInMemoryOnly: true))
    let appState = try #require(retainedSharedDraftTestStates.last)
    appState.composerDraftManager.configureForTesting(modelContext: container.mainContext)

    var firstCopied: [String] = []
    for (index, name) in ["first", "second"].enumerated() {
      let videoURL = try makeIncomingVideoFile(
        accountDID: accountA, name: "\(name).mov", sharedDraftsDir: sharedDraftsDir
      )
      let payload = SharedIncomingPayload(
        accountDID: accountA, text: "\(name) video", urls: [],
        imageURLs: [], images: nil, videoURLs: [videoURL.absoluteString]
      )
      defaults.set(try JSONEncoder().encode(payload), forKey: IncomingSharedDraftHandler.payloadKey)
      await IncomingSharedDraftHandler.importIfAvailable(
        defaults: defaults, accountDID: accountA, coordinator: scene.coordinator,
        preferredSceneID: scene.sceneID, now: 100 + Double(index), sharedDraftsDirectory: sharedDraftsDir
      )?.value
      if index == 0 { firstCopied = try capturedMediaFiles(in: sharedDraftsDir) }
    }

    let remaining = try capturedMediaFiles(in: sharedDraftsDir)
    #expect(remaining.count == 2)
    #expect(Set(firstCopied).isSubset(of: Set(remaining)))
    #expect(scene.context.composerEditingSession.snapshot()?.draft.postText == "second video")
  }

  @Test func accountMismatchRemovesQueuedCopiedVideoWhilePreservingSource() async throws {
    let suiteName = "test.video-cleanup.mismatch.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sharedDraftsDir = try makeTempSharedDraftsDir()
    defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

    defaults.set([accountA, accountB], forKey: IncomingSharedDraftHandler.knownAccountDIDsKey)
    let incomingVideoURL = try makeIncomingVideoFile(
      accountDID: accountA, name: "switch-clip.mov", sharedDraftsDir: sharedDraftsDir
    )
    let payload = SharedIncomingPayload(
      accountDID: accountA, text: "Account A video", urls: [],
      imageURLs: [], images: nil, videoURLs: [incomingVideoURL.absoluteString]
    )
    defaults.set(try JSONEncoder().encode(payload), forKey: IncomingSharedDraftHandler.payloadKey)

    let sceneA = await makeScene(accountDID: accountA, active: false)
    let sceneB = await makeScene(accountDID: accountB, active: true)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: sceneA.coordinator,
      preferredSceneID: sceneA.sceneID, now: 100, sharedDraftsDirectory: sharedDraftsDir
    )?.value
    #expect(try capturedMediaFiles(in: sharedDraftsDir).count == 1)

    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountB, coordinator: sceneB.coordinator,
      preferredSceneID: sceneB.sceneID, now: 101, sharedDraftsDirectory: sharedDraftsDir
    )?.value

    #expect(try capturedMediaFiles(in: sharedDraftsDir).isEmpty)
    #expect(FileManager.default.fileExists(atPath: incomingVideoURL.path))
    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) != nil)
  }
}

extension IncomingSharedDraftVideoCleanupTests {
  fileprivate struct SceneFixture {
    let context: SceneNavigationContext
    let coordinator: SceneRouteCoordinator
    let sceneID: UUID
  }

  fileprivate func makeScene(
    accountDID: String, active: Bool = true, coordinator: SceneRouteCoordinator? = nil
  ) async -> SceneFixture {
    let client = await ATProtoClient(baseURL: URL(string: "https://video-cleanup-test.invalid")!)
    let appState = AppState(userDID: accountDID, client: client)
    // SceneNavigationContext holds AppState weakly; the app keeps it alive elsewhere.
    retainedSharedDraftTestStates.append(appState)
    let sceneID = UUID()
    let context = SceneNavigationContext(appState: appState, sceneID: sceneID)
    let routeCoordinator = coordinator ?? SceneRouteCoordinator()
    routeCoordinator.register(context)
    if active { routeCoordinator.setActive(sceneID: sceneID, isActive: true) }
    return SceneFixture(context: context, coordinator: routeCoordinator, sceneID: sceneID)
  }

  fileprivate func makeTempSharedDraftsDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("VideoCleanupSharedDraftsTest-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  fileprivate func makeIncomingVideoFile(
    accountDID: String, name: String, sharedDraftsDir: URL
  ) throws -> URL {
    let accountDir = try #require(
      IncomingSharedDraftHandler.incomingMediaDirectory(
        for: accountDID, sharedDraftsDirectory: sharedDraftsDir
      )
    )
    try FileManager.default.createDirectory(at: accountDir, withIntermediateDirectories: true)
    let fileURL = accountDir.appendingPathComponent(name)
    try Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70]).write(to: fileURL, options: .atomic)
    return fileURL
  }

  fileprivate func capturedMediaFiles(in sharedDraftsDir: URL) throws -> [String] {
    let capturedDir = sharedDraftsDir.appendingPathComponent("CapturedMedia", isDirectory: true)
    guard FileManager.default.fileExists(atPath: capturedDir.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(atPath: capturedDir.path)
  }
}
