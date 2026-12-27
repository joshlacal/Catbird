import CatbirdShared
import Foundation
import Petrel
import Testing
import UniformTypeIdentifiers
@testable import Catbird

#if os(iOS)
  import UIKit
#endif

@Suite("Share Extension image extraction and composer handoff", .serialized)
@MainActor
struct ShareExtensionHandoffTests {
  private let accountA = "did:plc:share-handoff-a"

  @Test func importReplacesAlreadyOpenComposerWithFreshRequestID() async throws {
    let suiteName = "test.share.replace-open-composer.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let sharedDraftsDir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

    let appState = await makeAppState(accountDID: accountA)
    let sceneID = UUID()
    let context = SceneNavigationContext(appState: appState, sceneID: sceneID)
    let coordinator = SceneRouteCoordinator()
    coordinator.register(context)
    coordinator.setActive(sceneID: sceneID, isActive: true)

    context.presentPostComposer(initialText: "Older draft")
    let previousRequestID = try #require(context.postComposerRequest?.id)

    let payload = SharedIncomingPayload(
      accountDID: accountA,
      text: "New shared draft",
      urls: [],
      imageURLs: [],
      images: nil,
      videoURLs: []
    )
    defaults.set(try JSONEncoder().encode(payload), forKey: IncomingSharedDraftHandler.payloadKey)

    await IncomingSharedDraftHandler.importIfAvailable(
      defaults: defaults,
      accountDID: accountA,
      coordinator: coordinator,
      preferredSceneID: sceneID,
      sharedDraftsDirectory: sharedDraftsDir
    )?.value

    let newRequestID = try #require(context.postComposerRequest?.id)
    #expect(newRequestID != previousRequestID)
    #expect(context.composerEditingSession.snapshot()?.draft.postText == "New shared draft")
  }

  #if os(iOS)
    @Test func archivedUIImagePayloadRescuesIntoDecodableComposerPreview() async throws {
      let sourceImage = makeTestUIImage()

      // Mirrors UIActivityViewController(activityItems: [uiImage]) where NSItemProvider registers
      // "public.image" with a UIImage object and loadDataRepresentation returns a bplist00 archive.
      let provider = NSItemProvider(item: sourceImage, typeIdentifier: UTType.image.identifier)
      let archivedBytes: Data = try await withCheckedThrowingContinuation { cont in
        _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
          if let data {
            cont.resume(returning: data)
          } else {
            cont.resume(throwing: error ?? CocoaError(.fileReadCorruptFile))
          }
        }
      }

      let sharedDraftsDir = try makeTempDir()
      defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

      let incomingURL = try makeIncomingMediaFile(
        accountDID: accountA,
        name: "archived-uiimage.jpg",
        contents: archivedBytes,
        sharedDraftsDir: sharedDraftsDir
      )

      let imported = await Task.detached(priority: .userInitiated) {
        SharedDraftImporter.makeDraftWithManagedMedia(
          text: nil,
          urls: nil,
          imageURLs: [incomingURL],
          imagesData: nil,
          videoURLs: nil,
          managedDraftsDirectory: sharedDraftsDir
        )
      }.value

      let media = try #require(imported.draft.mediaItems.first)
      let restored = media.toMediaItem()
      #expect(restored.image != nil)
      #expect(restored.rawData != nil)
      #expect(restored.isLoading == false)
    }

    @Test func extractorProducesDecodableImageFromUIActivityViewControllerUIImageProvider() async throws {
      let sourceImage = makeTestUIImage(size: CGSize(width: 64, height: 48), color: .systemOrange)

      let destDir = try makeTempDir()
      defer { try? FileManager.default.removeItem(at: destDir) }

      // 1. UIActivityViewController(activityItems: [uiImage]) pattern: registered only as public.image
      let legacyProvider = NSItemProvider(item: sourceImage, typeIdentifier: UTType.image.identifier)
      let savedLegacyURL = try #require(
        await SharedImageAttachmentExtractor.saveImage(from: legacyProvider, toDirectory: destDir)
      )
      let legacyBytes = try Data(contentsOf: savedLegacyURL)
      #expect(SharedImageAttachmentExtractor.isValidImageData(legacyBytes))

      let imported = await Task.detached(priority: .userInitiated) {
        SharedDraftImporter.makeDraftWithManagedMedia(
          text: "From image viewer",
          urls: nil,
          imageURLs: [savedLegacyURL],
          imagesData: nil,
          videoURLs: nil,
          managedDraftsDirectory: destDir
        )
      }.value
      let restored = try #require(imported.draft.mediaItems.first).toMediaItem()
      #expect(restored.image != nil)
      #expect(restored.rawData != nil)
      #expect(restored.isLoading == false)

      // 2. NSItemProvider(object: uiImage) modern provider
      let objectProvider = NSItemProvider(object: sourceImage)
      let savedObjectURL = try #require(
        await SharedImageAttachmentExtractor.saveImage(from: objectProvider, toDirectory: destDir)
      )
      #expect(SharedImageAttachmentExtractor.isValidImageFile(at: savedObjectURL))

      // 3. Invalid non-image bytes registered under public.image must be rejected
      let badProvider = NSItemProvider(
        item: Data("not an image".utf8) as NSData,
        typeIdentifier: UTType.image.identifier
      )
      let rejected = await SharedImageAttachmentExtractor.saveImage(from: badProvider, toDirectory: destDir)
      #expect(rejected == nil)
    }

    @Test func importClearsConflictingModalsAndSheetsBeforePresentingComposer() async throws {
      let suiteName = "test.share.modals.\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: suiteName))
      defer { defaults.removePersistentDomain(forName: suiteName) }

      let sharedDraftsDir = try makeTempDir()
      defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

      let payload = SharedIncomingPayload(
        accountDID: accountA,
        text: "Shared while viewer open",
        urls: [],
        imageURLs: [],
        images: nil,
        videoURLs: []
      )
      defaults.set(try JSONEncoder().encode(payload), forKey: IncomingSharedDraftHandler.payloadKey)

      let appState = await makeAppState(accountDID: accountA)
      let coordinator = SceneRouteCoordinator()
      let windowState = SceneWindowState(sceneID: UUID(), coordinator: coordinator)

      let (window, rootVC) = makeWindowHost()
      defer { window.isHidden = true }

      windowState.updateAccount(appState)
      windowState.attach(to: window, presenter: rootVC)
      windowState.updatePhase(.active)

      let context = try #require(windowState.context)
      context.settingsRequest = SceneSettingsRequest(route: .home)
      context.showingAccountSwitcher = true

      let blockingViewer = UIViewController()
      blockingViewer.modalPresentationStyle = .fullScreen
      await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
        rootVC.present(blockingViewer, animated: false) { cont.resume() }
      }
      try #require(rootVC.presentedViewController === blockingViewer)

      await IncomingSharedDraftHandler.importIfAvailable(
        defaults: defaults,
        accountDID: accountA,
        coordinator: coordinator,
        preferredSceneID: windowState.sceneID,
        sharedDraftsDirectory: sharedDraftsDir
      )?.value

      for _ in 0..<60 where context.postComposerRequest == nil || rootVC.presentedViewController != nil {
        try await Task.sleep(for: .milliseconds(25))
      }

      #expect(context.settingsRequest == nil)
      #expect(context.showingAccountSwitcher == false)
      #expect(rootVC.presentedViewController == nil)
      #expect(context.postComposerRequest != nil)
      #expect(context.composerEditingSession.snapshot()?.draft.postText == "Shared while viewer open")
    }

    private func presentNestedShareSheet(
      on rootVC: UIViewController
    ) async throws -> (UIViewController, UIViewController) {
      // Mirrors MediaPagerViewController (.fullScreen) presenting UIActivityViewController on top.
      let mediaViewer = UIViewController()
      mediaViewer.modalPresentationStyle = .fullScreen
      await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
        rootVC.present(mediaViewer, animated: false) { cont.resume() }
      }
      let shareSheet = UIViewController()
      shareSheet.modalPresentationStyle = .fullScreen
      await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
        mediaViewer.present(shareSheet, animated: false) { cont.resume() }
      }
      try #require(rootVC.presentedViewController === mediaViewer)
      try #require(mediaViewer.presentedViewController === shareSheet)
      return (mediaViewer, shareSheet)
    }

    @Test func importDismissesNestedMediaAndShareSheetModalsBeforePresentingComposer() async throws {
      let suiteName = "test.share.nested-modals.\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: suiteName))
      defer { defaults.removePersistentDomain(forName: suiteName) }

      let sharedDraftsDir = try makeTempDir()
      defer { try? FileManager.default.removeItem(at: sharedDraftsDir) }

      let payload = SharedIncomingPayload(
        accountDID: accountA,
        text: "Shared from MediaZoomViewer share sheet",
        urls: [],
        imageURLs: [],
        images: nil,
        videoURLs: []
      )
      defaults.set(try JSONEncoder().encode(payload), forKey: IncomingSharedDraftHandler.payloadKey)

      let appState = await makeAppState(accountDID: accountA)
      let coordinator = SceneRouteCoordinator()
      let windowState = SceneWindowState(sceneID: UUID(), coordinator: coordinator)

      let (window, rootVC) = makeWindowHost()
      defer { window.isHidden = true }

      windowState.updateAccount(appState)
      windowState.attach(to: window, presenter: rootVC)
      windowState.updatePhase(.active)

      let (mediaViewer, shareSheet) = try await presentNestedShareSheet(on: rootVC)

      let context = try #require(windowState.context)
      let modals = CatbirdModalCoordinator(
        hostViewController: rootVC,
        appState: appState,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: context,
        environment: CatbirdShellEnvironment()
      )
      defer { rootVC.dismiss(animated: false) }
      await IncomingSharedDraftHandler.importIfAvailable(
        defaults: defaults,
        accountDID: accountA,
        coordinator: coordinator,
        preferredSceneID: windowState.sceneID,
        sharedDraftsDirectory: sharedDraftsDir
      )?.value

      for _ in 0..<120 where modals.activeComposerController?.isBeingPresented != false {
        try await Task.sleep(for: .milliseconds(25))
      }

      let composer = try #require(modals.activeComposerController)
      let request = try #require(context.postComposerRequest)
      #expect(mediaViewer.presentingViewController == nil)
      #expect(shareSheet.presentingViewController == nil)
      #expect(rootVC.presentedViewController === composer)
      #expect(modals.presentedComposerRequestID == request.id)
      #expect(context.composerEditingSession.snapshot()?.draft.postText == "Shared from MediaZoomViewer share sheet")
    }
  #endif
}

extension ShareExtensionHandoffTests {
  fileprivate func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ShareHandoffTest-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  fileprivate func makeAppState(accountDID: String) async -> AppState {
    let client = await ATProtoClient(
      baseURL: URL(string: "https://share-handoff-test.invalid")!
    )
    return AppState(userDID: accountDID, client: client)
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

  #if os(iOS)
    fileprivate func makeTestUIImage(
      size: CGSize = CGSize(width: 48, height: 48),
      color: UIColor = .systemTeal
    ) -> UIImage {
      let renderer = UIGraphicsImageRenderer(size: size)
      return renderer.image { ctx in
        color.setFill()
        ctx.fill(CGRect(origin: .zero, size: size))
      }
    }

    fileprivate func makeWindowHost() -> (UIWindow, UIViewController) {
      let window: UIWindow
      if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
        window = UIWindow(windowScene: scene)
      } else {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
      }
      let rootVC = UIViewController()
      rootVC.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
      window.rootViewController = rootVC
      window.makeKeyAndVisible()
      window.layoutIfNeeded()
      return (window, rootVC)
    }
  #endif
}
