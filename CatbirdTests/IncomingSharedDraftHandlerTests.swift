import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Account-scoped incoming shared draft handoff", .serialized)
struct IncomingSharedDraftHandlerTests {
  private let accountA = "did:plc:shared-draft-account-a"
  private let accountB = "did:plc:shared-draft-account-b"
  private let draftKey = ComposeDraftStasher.draftKey

  private final class Fixture {
    let containerURL: URL
    let sharedDraftsURL: URL
    let capturedVideosURL: URL
    let suiteName: String
    let defaults: UserDefaults

    init() throws {
      containerURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("IncomingSharedDraftHandlerTests-\(UUID().uuidString)", isDirectory: true)
      sharedDraftsURL = containerURL.appendingPathComponent("SharedDrafts", isDirectory: true)
      capturedVideosURL = sharedDraftsURL.appendingPathComponent("CapturedMedia", isDirectory: true)
      try FileManager.default.createDirectory(at: sharedDraftsURL, withIntermediateDirectories: true)
      suiteName = "IncomingSharedDraftHandlerTests.\(UUID().uuidString)"
      defaults = try #require(UserDefaults(suiteName: suiteName))
    }

    func makeIncomingFile(accountDID: String, filename: String, bytes: Data = Data([0xFF, 0xD8, 0xFF, 0xD9])) throws -> URL {
      let dir = try #require(IncomingSharedDraftHandler.incomingDirectory(for: accountDID, in: containerURL))
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let fileURL = dir.appendingPathComponent(filename)
      try bytes.write(to: fileURL)
      return fileURL
    }

    func makeManagedDraftPhoto(digest: String = String(repeating: "a", count: 64)) throws -> URL {
      let url = sharedDraftsURL.appendingPathComponent("draft_image_\(digest).jpg")
      try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: url)
      return url
    }

    deinit {
      defaults.removePersistentDomain(forName: suiteName)
      try? FileManager.default.removeItem(at: containerURL)
    }
  }

  @MainActor
  private func makeActiveScene(for did: String) async -> (SceneNavigationContext, SceneRouteCoordinator) {
    let client = await ATProtoClient(baseURL: URL(string: "https://fixture.invalid")!)
    let appState = AppState(userDID: did, client: client)
    let scene = SceneNavigationContext(appState: appState, sceneID: UUID())
    let coordinator = SceneRouteCoordinator()
    coordinator.register(scene)
    coordinator.setActive(sceneID: scene.sceneID, isActive: true)
    return (scene, coordinator)
  }

  private func makeDraft(text: String) -> PostComposerDraft {
    PostComposerDraft(
      postText: text,
      mediaItems: [],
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
  }

  @Test("Matching account imports staged payload and cleans up incoming media after copying")
  @MainActor
  func matchingAccountImportsAndCleansUpIncomingMedia() async throws {
    let fixture = try Fixture()
    let incomingPhoto = try fixture.makeIncomingFile(accountDID: accountA, filename: "photo.jpg")
    let payload = SharedIncomingPayload(
      accountDID: accountA,
      text: "Hello from Share Extension",
      urls: ["https://catbird.blue"],
      imageURLs: [incomingPhoto.absoluteString],
      images: nil,
      videoURLs: []
    )
    fixture.defaults.set(try JSONEncoder().encode(payload), forKey: draftKey)

    let (sceneA, coordinator) = await makeActiveScene(for: accountA)
    IncomingSharedDraftHandler.importIfAvailable(
      defaults: fixture.defaults,
      accountDID: accountA,
      coordinator: coordinator,
      preferredSceneID: sceneA.sceneID,
      containerURL: fixture.containerURL,
      draftImagesDirectory: fixture.sharedDraftsURL,
      capturedVideosDirectory: fixture.capturedVideosURL
    )

    #expect(sceneA.postComposerRequest != nil)
    let importedDraft = try #require(sceneA.composerEditingSession.snapshot()?.draft)
    #expect(importedDraft.postText == "Hello from Share Extension https://catbird.blue")
    #expect(importedDraft.mediaItems.count == 1)
    let managedImageURL = try #require(importedDraft.mediaItems.first?.rawImageURLString.flatMap(URL.init(string:)))
    #expect(FileManager.default.fileExists(atPath: managedImageURL.path))
    #expect(DraftImageFileJanitor.isManagedFileName(managedImageURL.lastPathComponent))

    // Payload and incoming source file are cleaned up once import succeeds.
    #expect(fixture.defaults.data(forKey: draftKey) == nil)
    #expect(!FileManager.default.fileExists(atPath: incomingPhoto.path))
  }

  @Test("Switching accounts without logging out keeps Account A's draft untouched until Account A returns")
  @MainActor
  func accountMismatchPreservesDraftForKnownAccount() async throws {
    let fixture = try Fixture()
    let incomingPhoto = try fixture.makeIncomingFile(accountDID: accountA, filename: "staged.jpg")
    let payload = SharedIncomingPayload(
      accountDID: accountA,
      text: "For Account A only",
      urls: [],
      imageURLs: [incomingPhoto.absoluteString],
      images: nil,
      videoURLs: []
    )
    fixture.defaults.set(try JSONEncoder().encode(payload), forKey: draftKey)
    fixture.defaults.set([accountA, accountB], forKey: "knownAccountDIDs")

    let (sceneB, coordinatorB) = await makeActiveScene(for: accountB)
    IncomingSharedDraftHandler.importIfAvailable(
      defaults: fixture.defaults,
      accountDID: accountB,
      coordinator: coordinatorB,
      preferredSceneID: sceneB.sceneID,
      containerURL: fixture.containerURL,
      draftImagesDirectory: fixture.sharedDraftsURL,
      capturedVideosDirectory: fixture.capturedVideosURL
    )

    // Account B must not receive Account A's draft, and Account A's draft + file stay intact.
    #expect(sceneB.postComposerRequest == nil)
    #expect(fixture.defaults.data(forKey: draftKey) != nil)
    #expect(FileManager.default.fileExists(atPath: incomingPhoto.path))

    // Switching back to Account A imports the preserved draft.
    let (sceneA, coordinatorA) = await makeActiveScene(for: accountA)
    IncomingSharedDraftHandler.importIfAvailable(
      defaults: fixture.defaults,
      accountDID: accountA,
      coordinator: coordinatorA,
      preferredSceneID: sceneA.sceneID,
      containerURL: fixture.containerURL,
      draftImagesDirectory: fixture.sharedDraftsURL,
      capturedVideosDirectory: fixture.capturedVideosURL
    )

    #expect(sceneA.postComposerRequest != nil)
    #expect(sceneA.composerEditingSession.snapshot()?.draft.postText == "For Account A only")
    #expect(fixture.defaults.data(forKey: draftKey) == nil)
  }

  @Test("Draft owned by a signed-out account is discarded along with its incoming media")
  @MainActor
  func signedOutOwnerDraftIsDiscarded() async throws {
    let fixture = try Fixture()
    let incomingPhoto = try fixture.makeIncomingFile(accountDID: accountA, filename: "signedout.jpg")
    let payload = SharedIncomingPayload(
      accountDID: accountA,
      text: "From signed-out account A",
      urls: [],
      imageURLs: [incomingPhoto.absoluteString],
      images: nil,
      videoURLs: []
    )
    fixture.defaults.set(try JSONEncoder().encode(payload), forKey: draftKey)
    // Only Account B is known (Account A has signed out).
    fixture.defaults.set([accountB], forKey: "knownAccountDIDs")

    let (sceneB, coordinatorB) = await makeActiveScene(for: accountB)
    IncomingSharedDraftHandler.importIfAvailable(
      defaults: fixture.defaults,
      accountDID: accountB,
      coordinator: coordinatorB,
      preferredSceneID: sceneB.sceneID,
      containerURL: fixture.containerURL,
      draftImagesDirectory: fixture.sharedDraftsURL,
      capturedVideosDirectory: fixture.capturedVideosURL
    )

    #expect(sceneB.postComposerRequest == nil)
    #expect(fixture.defaults.data(forKey: draftKey) == nil)
    #expect(!FileManager.default.fileExists(atPath: incomingPhoto.path))
    let incomingDirA = try #require(IncomingSharedDraftHandler.incomingDirectory(for: accountA, in: fixture.containerURL))
    #expect(!FileManager.default.fileExists(atPath: incomingDirA.path))
  }

  @Test("Legacy unscoped payloads are safely discarded without crashing or importing")
  @MainActor
  func legacyUnscopedPayloadsAreDiscarded() async throws {
    let fixture = try Fixture()
    let managedPhoto = try fixture.makeManagedDraftPhoto()

    // 1. Legacy unscoped SharedIncomingPayload (no accountDID key in JSON)
    let legacySharedJSON = Data("""
      {"text":"Legacy share","urls":[],"imageURLs":["\(managedPhoto.absoluteString)"],"videoURLs":[]}
      """.utf8)
    fixture.defaults.set(legacySharedJSON, forKey: draftKey)

    let (sceneB, coordinatorB) = await makeActiveScene(for: accountB)
    IncomingSharedDraftHandler.importIfAvailable(
      defaults: fixture.defaults,
      accountDID: accountB,
      coordinator: coordinatorB,
      preferredSceneID: sceneB.sceneID,
      containerURL: fixture.containerURL,
      draftImagesDirectory: fixture.sharedDraftsURL,
      capturedVideosDirectory: fixture.capturedVideosURL
    )

    #expect(sceneB.postComposerRequest == nil)
    #expect(fixture.defaults.data(forKey: draftKey) == nil)
    // Managed composer photo in SharedDrafts/ must never be deleted.
    #expect(FileManager.default.fileExists(atPath: managedPhoto.path))

    // 2. Legacy unscoped PostComposerDraft (pre-envelope ComposeDraftStasher format)
    let legacyDraftData = try JSONEncoder().encode(makeDraft(text: "Legacy intent draft"))
    fixture.defaults.set(legacyDraftData, forKey: draftKey)

    IncomingSharedDraftHandler.importIfAvailable(
      defaults: fixture.defaults,
      accountDID: accountB,
      coordinator: coordinatorB,
      preferredSceneID: sceneB.sceneID,
      containerURL: fixture.containerURL,
      draftImagesDirectory: fixture.sharedDraftsURL,
      capturedVideosDirectory: fixture.capturedVideosURL
    )

    #expect(sceneB.postComposerRequest == nil)
    #expect(fixture.defaults.data(forKey: draftKey) == nil)
  }

  @Test("clearAccount removes departing account's staged draft and incoming folder while preserving SharedDrafts and other accounts")
  @MainActor
  func clearAccountPreservesSharedDraftsAndOtherAccount() async throws {
    let fixture = try Fixture()
    let managedPhoto = try fixture.makeManagedDraftPhoto()
    try FileManager.default.createDirectory(at: fixture.capturedVideosURL, withIntermediateDirectories: true)
    let capturedVideo = fixture.capturedVideosURL.appendingPathComponent("clip.mov")
    try Data([0x00, 0x01, 0x02]).write(to: capturedVideo)

    let incomingA = try fixture.makeIncomingFile(accountDID: accountA, filename: "a.jpg")
    let incomingB = try fixture.makeIncomingFile(accountDID: accountB, filename: "b.jpg")

    // Stage a draft for Account A, then clear Account A.
    try ComposeDraftStasher.stash(makeDraft(text: "Account A draft"), accountDID: accountA, defaults: fixture.defaults)
    IncomingSharedDraftHandler.clearAccount(
      accountA,
      defaults: fixture.defaults,
      containerURL: fixture.containerURL
    )

    #expect(fixture.defaults.data(forKey: draftKey) == nil)
    #expect(!FileManager.default.fileExists(atPath: incomingA.path))
    // Root SharedDrafts/, managed photo, CapturedMedia, and Account B's incoming media stay intact.
    #expect(FileManager.default.fileExists(atPath: fixture.sharedDraftsURL.path))
    #expect(FileManager.default.fileExists(atPath: managedPhoto.path))
    #expect(FileManager.default.fileExists(atPath: capturedVideo.path))
    #expect(FileManager.default.fileExists(atPath: incomingB.path))

    // Stage a draft for Account B, then clear Account A again: Account B's draft must survive.
    try ComposeDraftStasher.stash(makeDraft(text: "Account B draft"), accountDID: accountB, defaults: fixture.defaults)
    IncomingSharedDraftHandler.clearAccount(
      accountA,
      defaults: fixture.defaults,
      containerURL: fixture.containerURL
    )

    #expect(fixture.defaults.data(forKey: draftKey) != nil)
    #expect(FileManager.default.fileExists(atPath: incomingB.path))
  }
}
