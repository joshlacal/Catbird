import CatbirdShared
import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("IncomingSharedDraftHandler off-main materialization", .serialized)
@MainActor
struct IncomingSharedDraftHandlerOffMainTests {
  private let accountA = "did:plc:offmain-shared-a"
  private let accountB = "did:plc:offmain-shared-b"

  @Test func importsFourImagesAndVideoOffMainAndCleansIncomingFiles() async throws {
    let suiteName = "test.offmain.four-images-video.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sharedDraftsDir = try makeTempSharedDraftsDir()
    defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

    let incomingImageURLs = try (1...4).map { index in
      try makeIncomingMediaFile(
        accountDID: accountA, name: "photo-\(index).jpg",
        contents: Data([0xFF, 0xD8, 0xFF, 0xE0, UInt8(index)]), sharedDraftsDir: sharedDraftsDir
      )
    }
    let incomingVideoURL = try makeIncomingMediaFile(
      accountDID: accountA, name: "clip.mov",
      contents: Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70]), sharedDraftsDir: sharedDraftsDir
    )
    let payload = SharedIncomingPayload(
      accountDID: accountA, text: "Four photos and a video", urls: [],
      imageURLs: incomingImageURLs.map(\.absoluteString), images: nil, videoURLs: [incomingVideoURL.absoluteString]
    )
    defaults.set(try JSONEncoder().encode(payload), forKey: IncomingSharedDraftHandler.payloadKey)

    let scene = await makeScene(accountDID: accountA)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: scene.coordinator,
      preferredSceneID: scene.sceneID, sharedDraftsDirectory: sharedDraftsDir
    )?.value

    let draft = try #require(scene.context.composerEditingSession.snapshot()?.draft)
    #expect(scene.context.postComposerRequest != nil)
    #expect(draft.mediaItems.count == 4)
    for item in draft.mediaItems {
      let managedURL = try #require(item.rawImageURLString.flatMap(URL.init(string:)))
      #expect(managedURL.lastPathComponent.hasPrefix("draft_image_"))
      #expect(FileManager.default.fileExists(atPath: managedURL.path))
    }
    let managedVideoURL = try #require(draft.videoItem?.rawVideoURLString.flatMap(URL.init(string:)))
    #expect(managedVideoURL.path.contains("/CapturedMedia/"))
    #expect(FileManager.default.fileExists(atPath: managedVideoURL.path))
    for sourceURL in incomingImageURLs {
      #expect(!FileManager.default.fileExists(atPath: sourceURL.path))
    }
    #expect(!FileManager.default.fileExists(atPath: incomingVideoURL.path))
    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) == nil)
  }

  @Test func repeatedTriggersDeduplicateInFlightMaterializationTask() async throws {
    let suiteName = "test.offmain.dedup.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sharedDraftsDir = try makeTempSharedDraftsDir()
    defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

    let incomingVideoURL = try makeIncomingMediaFile(
      accountDID: accountA, name: "dedup-clip.mov",
      contents: Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70]), sharedDraftsDir: sharedDraftsDir
    )
    let payload = SharedIncomingPayload(
      accountDID: accountA, text: "Deduplicated video share", urls: [],
      imageURLs: [], images: nil, videoURLs: [incomingVideoURL.absoluteString]
    )
    defaults.set(try JSONEncoder().encode(payload), forKey: IncomingSharedDraftHandler.payloadKey)

    let scene = await makeScene(accountDID: accountA)
    let firstTask = IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: scene.coordinator,
      preferredSceneID: scene.sceneID, now: 100, sharedDraftsDirectory: sharedDraftsDir
    )
    let secondTask = IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: scene.coordinator,
      preferredSceneID: scene.sceneID, now: 101, sharedDraftsDirectory: sharedDraftsDir
    )

    let first = try #require(firstTask)
    let second = try #require(secondTask)
    #expect(first == second)

    await first.value

    let capturedDir = sharedDraftsDir.appendingPathComponent("CapturedMedia", isDirectory: true)
    let copiedVideos = try FileManager.default.contentsOfDirectory(atPath: capturedDir.path)
    #expect(copiedVideos.count == 1)
    #expect(scene.context.postComposerRequest != nil)
    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) == nil)
  }

  @Test func clearStagedDraftsCancelsInFlightMaterializationWithoutPresenting() async throws {
    let suiteName = "test.offmain.cancel-clear.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sharedDraftsDir = try makeTempSharedDraftsDir()
    defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

    let incomingA = try makeIncomingMediaFile(
      accountDID: accountA, name: "cancel-a.jpg",
      contents: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x0A]), sharedDraftsDir: sharedDraftsDir
    )
    let incomingB = try makeIncomingMediaFile(
      accountDID: accountB, name: "keep-b.jpg",
      contents: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x0B]), sharedDraftsDir: sharedDraftsDir
    )
    let payload = SharedIncomingPayload(
      accountDID: accountA, text: "Should be cancelled", urls: [],
      imageURLs: [incomingA.absoluteString], images: nil, videoURLs: []
    )
    defaults.set(try JSONEncoder().encode(payload), forKey: IncomingSharedDraftHandler.payloadKey)

    let scene = await makeScene(accountDID: accountA)
    let importTask = IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: scene.coordinator,
      preferredSceneID: scene.sceneID, sharedDraftsDirectory: sharedDraftsDir
    )
    let clearTask = IncomingSharedDraftHandler.clearStagedDrafts(
      for: accountA, defaults: defaults, sharedDraftsDirectory: sharedDraftsDir
    )

    await importTask?.value
    await clearTask?.value

    #expect(scene.context.postComposerRequest == nil)
    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) == nil)
    #expect(!FileManager.default.fileExists(atPath: incomingA.path))
    #expect(FileManager.default.fileExists(atPath: incomingB.path))
  }

  @Test func accountSwitchWhileMaterializingCancelsPresentationAndPreservesPayload() async throws {
    let suiteName = "test.offmain.switch-inflight.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sharedDraftsDir = try makeTempSharedDraftsDir()
    defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

    defaults.set([accountA, accountB], forKey: IncomingSharedDraftHandler.knownAccountDIDsKey)
    let incomingA = try makeIncomingMediaFile(
      accountDID: accountA, name: "switch-a.jpg",
      contents: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x11]), sharedDraftsDir: sharedDraftsDir
    )
    let payload = SharedIncomingPayload(
      accountDID: accountA, text: "Preserved during account switch", urls: [],
      imageURLs: [incomingA.absoluteString], images: nil, videoURLs: []
    )
    defaults.set(try JSONEncoder().encode(payload), forKey: IncomingSharedDraftHandler.payloadKey)

    let sceneA = await makeScene(accountDID: accountA)
    let sceneB = await makeScene(accountDID: accountB)

    let importATask = IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: sceneA.coordinator,
      preferredSceneID: sceneA.sceneID, sharedDraftsDirectory: sharedDraftsDir
    )
    // Account B activates immediately while Account A's materialization is in flight.
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountB, coordinator: sceneB.coordinator,
      preferredSceneID: sceneB.sceneID, sharedDraftsDirectory: sharedDraftsDir
    )?.value
    await importATask?.value

    #expect(sceneA.context.postComposerRequest == nil)
    #expect(sceneB.context.postComposerRequest == nil)
    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) != nil)
    #expect(FileManager.default.fileExists(atPath: incomingA.path))
  }

  @Test func newerPayloadSupersedesInFlightMaterialization() async throws {
    let suiteName = "test.offmain.supersede.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sharedDraftsDir = try makeTempSharedDraftsDir()
    defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

    let firstPayload = SharedIncomingPayload(
      accountDID: accountA, text: "First share", urls: [], imageURLs: [], images: nil, videoURLs: []
    )
    let secondPayload = SharedIncomingPayload(
      accountDID: accountA, text: "Second share", urls: [], imageURLs: [], images: nil, videoURLs: []
    )
    defaults.set(try JSONEncoder().encode(firstPayload), forKey: IncomingSharedDraftHandler.payloadKey)

    let scene = await makeScene(accountDID: accountA)
    let firstTask = IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: scene.coordinator,
      preferredSceneID: scene.sceneID, sharedDraftsDirectory: sharedDraftsDir
    )

    defaults.set(try JSONEncoder().encode(secondPayload), forKey: IncomingSharedDraftHandler.payloadKey)
    let secondTask = IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: scene.coordinator,
      preferredSceneID: scene.sceneID, sharedDraftsDirectory: sharedDraftsDir
    )

    await firstTask?.value
    await secondTask?.value

    #expect(scene.context.postComposerRequest != nil)
    #expect(scene.context.composerEditingSession.snapshot()?.draft.postText == "Second share")
    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) == nil)
  }
}

extension IncomingSharedDraftHandlerOffMainTests {
  @Test func invalidatedSceneRetainsPayloadAndIncomingFileForRetry() async throws {
    let suiteName = "test.offmain.retain-invalidated.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sharedDraftsDir = try makeTempSharedDraftsDir()
    defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

    let incomingImageURL = try makeIncomingMediaFile(
      accountDID: accountA, name: "retry-photo.jpg",
      contents: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x22]), sharedDraftsDir: sharedDraftsDir
    )
    let payload = SharedIncomingPayload(
      accountDID: accountA, text: "Retry after invalidation", urls: [],
      imageURLs: [incomingImageURL.absoluteString], images: nil, videoURLs: []
    )
    defaults.set(try JSONEncoder().encode(payload), forKey: IncomingSharedDraftHandler.payloadKey)

    let disconnectedScene = await makeScene(accountDID: accountA)
    disconnectedScene.coordinator.disconnect(sceneID: disconnectedScene.sceneID)

    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: disconnectedScene.coordinator,
      preferredSceneID: disconnectedScene.sceneID, sharedDraftsDirectory: sharedDraftsDir
    )?.value

    #expect(disconnectedScene.context.postComposerRequest == nil)
    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) != nil)
    #expect(FileManager.default.fileExists(atPath: incomingImageURL.path))

    let retryScene = await makeScene(accountDID: accountA)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: retryScene.coordinator,
      preferredSceneID: retryScene.sceneID, sharedDraftsDirectory: sharedDraftsDir
    )?.value

    #expect(retryScene.context.postComposerRequest != nil)
    #expect(retryScene.context.composerEditingSession.snapshot()?.draft.postText == "Retry after invalidation")
    #expect(!FileManager.default.fileExists(atPath: incomingImageURL.path))
    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) == nil)
  }

  @Test func droppedQueuedRouteResubmitsWithinPendingTTL() async throws {
    let suiteName = "test.offmain.drop-after-queue.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sharedDraftsDir = try makeTempSharedDraftsDir()
    defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

    let incomingImageURL = try makeIncomingMediaFile(
      accountDID: accountA, name: "queued-drop.jpg",
      contents: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x33]), sharedDraftsDir: sharedDraftsDir
    )
    let payload = SharedIncomingPayload(
      accountDID: accountA, text: "Retry dropped queued route", urls: [],
      imageURLs: [incomingImageURL.absoluteString], images: nil, videoURLs: []
    )
    defaults.set(try JSONEncoder().encode(payload), forKey: IncomingSharedDraftHandler.payloadKey)

    let scene = await makeScene(accountDID: accountA, active: false)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: scene.coordinator,
      preferredSceneID: scene.sceneID, now: 100, sharedDraftsDirectory: sharedDraftsDir
    )?.value
    #expect(scene.coordinator.pendingRequestCount == 1)
    #expect(scene.context.postComposerRequest == nil)

    // Drop the queued route before the scene activates.
    scene.coordinator.discardPending(forAccountDID: accountA)
    #expect(scene.coordinator.pendingRequestCount == 0)

    scene.coordinator.setActive(sceneID: scene.sceneID, isActive: true)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: scene.coordinator,
      preferredSceneID: scene.sceneID, now: 110, sharedDraftsDirectory: sharedDraftsDir
    )?.value

    #expect(scene.context.postComposerRequest != nil)
    #expect(scene.context.composerEditingSession.snapshot()?.draft.postText == "Retry dropped queued route")
    #expect(!FileManager.default.fileExists(atPath: incomingImageURL.path))
    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) == nil)
    let managedImages = try FileManager.default.contentsOfDirectory(atPath: sharedDraftsDir.path)
      .filter { $0.hasPrefix("draft_image_") }
    #expect(managedImages.count == 1)
  }

  @Test func disconnectedQueuedSceneResubmitsToNewActiveSceneWithinPendingTTL() async throws {
    let suiteName = "test.offmain.disconnect-after-queue.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sharedDraftsDir = try makeTempSharedDraftsDir()
    defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

    let incomingImageURL = try makeIncomingMediaFile(
      accountDID: accountA, name: "queued-disconnect.jpg",
      contents: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x44]), sharedDraftsDir: sharedDraftsDir
    )
    let payload = SharedIncomingPayload(
      accountDID: accountA, text: "Retry after queued scene disconnect", urls: [],
      imageURLs: [incomingImageURL.absoluteString], images: nil, videoURLs: []
    )
    defaults.set(try JSONEncoder().encode(payload), forKey: IncomingSharedDraftHandler.payloadKey)

    let firstScene = await makeScene(accountDID: accountA, active: false)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: firstScene.coordinator,
      preferredSceneID: firstScene.sceneID, now: 100, sharedDraftsDirectory: sharedDraftsDir
    )?.value
    #expect(firstScene.coordinator.pendingRequestCount == 1)

    firstScene.coordinator.disconnect(sceneID: firstScene.sceneID)
    #expect(firstScene.coordinator.pendingRequestCount == 0)

    let secondScene = await makeScene(accountDID: accountA, active: true, coordinator: firstScene.coordinator)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: firstScene.coordinator,
      preferredSceneID: secondScene.sceneID, now: 110, sharedDraftsDirectory: sharedDraftsDir
    )?.value

    #expect(secondScene.context.postComposerRequest != nil)
    #expect(
      secondScene.context.composerEditingSession.snapshot()?.draft.postText == "Retry after queued scene disconnect"
    )
    #expect(!FileManager.default.fileExists(atPath: incomingImageURL.path))
    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) == nil)
    let managedImages = try FileManager.default.contentsOfDirectory(atPath: sharedDraftsDir.path)
      .filter { $0.hasPrefix("draft_image_") }
    #expect(managedImages.count == 1)
  }
}

extension IncomingSharedDraftHandlerOffMainTests {
  fileprivate struct SceneFixture {
    let context: SceneNavigationContext
    let coordinator: SceneRouteCoordinator
    let sceneID: UUID
  }

  fileprivate func makeScene(
    accountDID: String, active: Bool = true, coordinator: SceneRouteCoordinator? = nil
  ) async -> SceneFixture {
    let client = await ATProtoClient(baseURL: URL(string: "https://offmain-shared-draft-test.invalid")!)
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
      .appendingPathComponent("OffMainSharedDraftsTest-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  fileprivate func makeIncomingMediaFile(
    accountDID: String,
    name: String,
    contents: Data,
    sharedDraftsDir: URL
  ) throws -> URL {
    let accountDir = try #require(
      IncomingSharedDraftHandler.incomingMediaDirectory(
        for: accountDID,
        sharedDraftsDirectory: sharedDraftsDir
      )
    )
    try FileManager.default.createDirectory(at: accountDir, withIntermediateDirectories: true)
    let fileURL = accountDir.appendingPathComponent(name)
    try contents.write(to: fileURL, options: .atomic)
    return fileURL
  }
}
