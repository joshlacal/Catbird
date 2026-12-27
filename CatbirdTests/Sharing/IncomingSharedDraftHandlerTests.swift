import CatbirdShared
import Foundation
import Petrel
import Testing

@testable import Catbird

@MainActor var retainedSharedDraftTestStates: [AppState] = []

@Suite("IncomingSharedDraftHandler account isolation", .serialized)
@MainActor
struct IncomingSharedDraftHandlerTests {
  private let accountA = "did:plc:shared-draft-a"
  private let accountB = "did:plc:shared-draft-b"

  @Test func matchingAccountImportsStashedComposeDraftAndClearsSlot() async throws {
    let suiteName = "test.incoming.compose.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sharedDraftsDir = try makeTempSharedDraftsDir()
    defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

    try ComposeDraftStasher.stash(
      makeDraft(text: "Stashed for A"),
      accountDID: accountA,
      defaults: defaults
    )

    let (context, coordinator, sceneID) = await makeScene(accountDID: accountA)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults,
      accountDID: accountA,
      coordinator: coordinator,
      preferredSceneID: sceneID,
      sharedDraftsDirectory: sharedDraftsDir
    )?.value

    #expect(context.postComposerRequest != nil)
    #expect(context.composerEditingSession.snapshot()?.draft.postText == "Stashed for A")
    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) == nil)
  }

  @Test func matchingAccountImportsSharedPayloadPromotesMediaAndCleansIncomingFile() async throws {
    let suiteName = "test.incoming.media.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sharedDraftsDir = try makeTempSharedDraftsDir()
    defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

    let incomingImageURL = try makeIncomingMediaFile(
      accountDID: accountA,
      name: "shared-photo.jpg",
      contents: Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02]),
      sharedDraftsDir: sharedDraftsDir
    )

    let payload = SharedIncomingPayload(
      accountDID: accountA,
      text: "Photo from Share Extension",
      urls: [],
      imageURLs: [incomingImageURL.absoluteString],
      images: nil,
      videoURLs: []
    )
    defaults.set(try JSONEncoder().encode(payload), forKey: IncomingSharedDraftHandler.payloadKey)

    let (context, coordinator, sceneID) = await makeScene(accountDID: accountA)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults,
      accountDID: accountA,
      coordinator: coordinator,
      preferredSceneID: sceneID,
      sharedDraftsDirectory: sharedDraftsDir
    )?.value

    #expect(context.postComposerRequest != nil)
    let importedDraft = try #require(context.composerEditingSession.snapshot()?.draft)
    #expect(importedDraft.postText == "Photo from Share Extension")
    #expect(importedDraft.mediaItems.count == 1)
    let managedImageURLString = try #require(importedDraft.mediaItems.first?.rawImageURLString)
    let managedImageURL = try #require(URL(string: managedImageURLString))
    #expect(managedImageURL.lastPathComponent.hasPrefix("draft_image_"))
    #expect(FileManager.default.fileExists(atPath: managedImageURL.path))
    #expect(!FileManager.default.fileExists(atPath: incomingImageURL.path))
    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) == nil)
  }

  @Test func accountMismatchPreservesDraftForKnownAccountAndImportsWhenOwnerActivates() async throws {
    let suiteName = "test.incoming.switch.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sharedDraftsDir = try makeTempSharedDraftsDir()
    defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

    defaults.set([accountA, accountB], forKey: IncomingSharedDraftHandler.knownAccountDIDsKey)
    let incomingImageURL = try makeIncomingMediaFile(
      accountDID: accountA,
      name: "account-a-photo.jpg",
      contents: Data([0xAA, 0xBB, 0xCC]),
      sharedDraftsDir: sharedDraftsDir
    )
    let payload = SharedIncomingPayload(
      accountDID: accountA,
      text: "Account A draft",
      urls: [],
      imageURLs: [incomingImageURL.absoluteString],
      images: nil,
      videoURLs: []
    )
    defaults.set(try JSONEncoder().encode(payload), forKey: IncomingSharedDraftHandler.payloadKey)

    // Account B activates: must NOT open Account A's draft or delete it.
    let (contextB, coordinatorB, sceneIDB) = await makeScene(accountDID: accountB)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults,
      accountDID: accountB,
      coordinator: coordinatorB,
      preferredSceneID: sceneIDB,
      sharedDraftsDirectory: sharedDraftsDir
    )?.value

    #expect(contextB.postComposerRequest == nil)
    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) != nil)
    #expect(FileManager.default.fileExists(atPath: incomingImageURL.path))

    // Switching back to Account A while still signed in opens the preserved draft.
    let (contextA, coordinatorA, sceneIDA) = await makeScene(accountDID: accountA)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults,
      accountDID: accountA,
      coordinator: coordinatorA,
      preferredSceneID: sceneIDA,
      sharedDraftsDirectory: sharedDraftsDir
    )?.value

    #expect(contextA.postComposerRequest != nil)
    #expect(contextA.composerEditingSession.snapshot()?.draft.postText == "Account A draft")
    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) == nil)
  }

  @Test func accountMismatchDiscardsDraftAndIncomingMediaForSignedOutOwner() async throws {
    let suiteName = "test.incoming.signedout-owner.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sharedDraftsDir = try makeTempSharedDraftsDir()
    defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

    // Only Account B is known; Account A is signed out.
    defaults.set([accountB], forKey: IncomingSharedDraftHandler.knownAccountDIDsKey)

    let managedPhoto = sharedDraftsDir.appendingPathComponent("draft_image_keep.jpg")
    try Data([0x11, 0x22]).write(to: managedPhoto, options: .atomic)

    let incomingImageURL = try makeIncomingMediaFile(
      accountDID: accountA,
      name: "departed.jpg",
      contents: Data([0x33, 0x44]),
      sharedDraftsDir: sharedDraftsDir
    )
    let payload = SharedIncomingPayload(
      accountDID: accountA,
      text: "Departed account draft",
      urls: [],
      imageURLs: [incomingImageURL.absoluteString],
      images: nil,
      videoURLs: []
    )
    defaults.set(try JSONEncoder().encode(payload), forKey: IncomingSharedDraftHandler.payloadKey)

    let (contextB, coordinatorB, sceneIDB) = await makeScene(accountDID: accountB)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults,
      accountDID: accountB,
      coordinator: coordinatorB,
      preferredSceneID: sceneIDB,
      sharedDraftsDirectory: sharedDraftsDir
    )?.value

    #expect(contextB.postComposerRequest == nil)
    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) == nil)
    #expect(!FileManager.default.fileExists(atPath: incomingImageURL.path))
    #expect(FileManager.default.fileExists(atPath: managedPhoto.path))
  }

  @Test func legacyUnscopedPayloadsAreDiscardedWithoutImporting() async throws {
    let suiteName = "test.incoming.legacy.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sharedDraftsDir = try makeTempSharedDraftsDir()
    defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

    let managedPhoto = sharedDraftsDir.appendingPathComponent("draft_image_legacy_keep.jpg")
    try Data([0x55, 0x66]).write(to: managedPhoto, options: .atomic)

    let (contextA, coordinatorA, sceneIDA) = await makeScene(accountDID: accountA)

    // 1. Legacy SharedIncomingPayload without accountDID
    let legacyShare = SharedIncomingPayload(
      accountDID: nil,
      text: "Legacy unscoped share",
      urls: [],
      imageURLs: [managedPhoto.absoluteString],
      images: nil,
      videoURLs: []
    )
    defaults.set(try JSONEncoder().encode(legacyShare), forKey: IncomingSharedDraftHandler.payloadKey)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults,
      accountDID: accountA,
      coordinator: coordinatorA,
      preferredSceneID: sceneIDA,
      sharedDraftsDirectory: sharedDraftsDir
    )?.value

    #expect(contextA.postComposerRequest == nil)
    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) == nil)
    // Managed composer photos in root SharedDrafts/ must never be deleted.
    #expect(FileManager.default.fileExists(atPath: managedPhoto.path))

    // 2. Legacy raw PostComposerDraft without StashedComposeDraft envelope
    defaults.set(
      try JSONEncoder().encode(makeDraft(text: "Legacy intent draft")),
      forKey: IncomingSharedDraftHandler.payloadKey
    )
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults,
      accountDID: accountA,
      coordinator: coordinatorA,
      preferredSceneID: sceneIDA,
      sharedDraftsDirectory: sharedDraftsDir
    )?.value

    #expect(contextA.postComposerRequest == nil)
    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) == nil)
  }

  @Test func clearStagedDraftsRemovesDepartingAccountDataAndPreservesManagedPhotosAndOtherAccounts() async throws {
    let suiteName = "test.incoming.clear.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sharedDraftsDir = try makeTempSharedDraftsDir()
    defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

    // Managed composer files in SharedDrafts/ and SharedDrafts/CapturedMedia/
    let managedPhoto = sharedDraftsDir.appendingPathComponent("draft_image_deadbeef.jpg")
    try Data([0x01, 0x02]).write(to: managedPhoto, options: .atomic)
    let capturedDir = sharedDraftsDir.appendingPathComponent("CapturedMedia", isDirectory: true)
    try FileManager.default.createDirectory(at: capturedDir, withIntermediateDirectories: true)
    let managedVideo = capturedDir.appendingPathComponent("clip.mov")
    try Data([0x03, 0x04]).write(to: managedVideo, options: .atomic)

    // Incoming media for Account A and Account B
    let incomingA = try makeIncomingMediaFile(
      accountDID: accountA, name: "a.jpg", contents: Data([0x05]), sharedDraftsDir: sharedDraftsDir
    )
    let incomingB = try makeIncomingMediaFile(
      accountDID: accountB, name: "b.jpg", contents: Data([0x06]), sharedDraftsDir: sharedDraftsDir
    )

    // Staged draft for Account A is cleared on Account A logout.
    let payloadA = SharedIncomingPayload(
      accountDID: accountA, text: "Account A outgoing", urls: [],
      imageURLs: [incomingA.absoluteString], images: nil, videoURLs: []
    )
    defaults.set(try JSONEncoder().encode(payloadA), forKey: IncomingSharedDraftHandler.payloadKey)

    await IncomingSharedDraftHandler.clearStagedDrafts(
      for: accountA, defaults: defaults, sharedDraftsDirectory: sharedDraftsDir
    )?.value

    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) == nil)
    #expect(!FileManager.default.fileExists(atPath: incomingA.path))
    let accountADir = try #require(
      IncomingSharedDraftHandler.incomingMediaDirectory(for: accountA, sharedDraftsDirectory: sharedDraftsDir)
    )
    #expect(!FileManager.default.fileExists(atPath: accountADir.path))
    // Account B's incoming media and managed composer files remain intact.
    #expect(FileManager.default.fileExists(atPath: incomingB.path))
    #expect(FileManager.default.fileExists(atPath: managedPhoto.path))
    #expect(FileManager.default.fileExists(atPath: managedVideo.path))

    // Clearing Account A must NOT remove a staged payload belonging to Account B.
    let payloadB = SharedIncomingPayload(
      accountDID: accountB, text: "Account B stays", urls: [],
      imageURLs: [incomingB.absoluteString], images: nil, videoURLs: []
    )
    defaults.set(try JSONEncoder().encode(payloadB), forKey: IncomingSharedDraftHandler.payloadKey)
    await IncomingSharedDraftHandler.clearStagedDrafts(
      for: accountA, defaults: defaults, sharedDraftsDirectory: sharedDraftsDir
    )?.value
    #expect(defaults.data(forKey: IncomingSharedDraftHandler.payloadKey) != nil)
    #expect(FileManager.default.fileExists(atPath: incomingB.path))
  }
}

extension IncomingSharedDraftHandlerTests {
  @Test func samePayloadRetriesAfterAnExternalReplacementDuringImport() async throws {
    let suiteName = "test.incoming.retry-after-replacement.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let key = IncomingSharedDraftHandler.payloadKey
    let original = try JSONEncoder().encode(SharedIncomingPayload(accountDID: accountA, text: "First share"))
    let replacement = try JSONEncoder().encode(SharedIncomingPayload(accountDID: accountA, text: "Second share"))
    let (context, coordinator, sceneID) = await makeScene(accountDID: accountA)
    defaults.set(original, forKey: key)
    let first = IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: coordinator,
      preferredSceneID: sceneID, now: 10, sharedDraftsDirectory: nil
    )
    // The extension overwrites the slot before the app receives another activation.
    defaults.set(replacement, forKey: key)
    await first?.value
    #expect(first != nil)
    #expect(context.postComposerRequest == nil)
    #expect(defaults.data(forKey: key) == replacement)

    defaults.set(original, forKey: key)
    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults, accountDID: accountA, coordinator: coordinator,
      preferredSceneID: sceneID, now: 11, sharedDraftsDirectory: nil
    )?.value
    #expect(context.composerEditingSession.snapshot()?.draft.postText == "First share")
    #expect(defaults.data(forKey: key) == nil)
  }

  fileprivate func makeDraft(text: String) -> PostComposerDraft {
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

  fileprivate func makeScene(
    accountDID: String
  ) async -> (SceneNavigationContext, SceneRouteCoordinator, UUID) {
    let client = await ATProtoClient(
      baseURL: URL(string: "https://incoming-shared-draft-test.invalid")!
    )
    let appState = AppState(userDID: accountDID, client: client)
    // SceneNavigationContext holds AppState weakly; the app keeps it alive elsewhere.
    retainedSharedDraftTestStates.append(appState)
    let sceneID = UUID()
    let context = SceneNavigationContext(appState: appState, sceneID: sceneID)
    let coordinator = SceneRouteCoordinator()
    coordinator.register(context)
    coordinator.setActive(sceneID: sceneID, isActive: true)
    return (context, coordinator, sceneID)
  }

  fileprivate func makeTempSharedDraftsDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("SharedDraftsTest-\(UUID().uuidString)", isDirectory: true)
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
