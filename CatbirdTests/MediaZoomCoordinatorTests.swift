#if os(iOS)
  import Foundation
  import Petrel
  import Testing
  import UIKit
  @testable import Catbird

  @MainActor
  @Suite("MediaZoomCoordinator presentation & safety", .serialized)
  struct MediaZoomCoordinatorTests {
    @Test("Coordinator presents multi-image pager, tracks dynamic return ID and ALT pill")
    func coordinatorPresentationAndDynamicReturn() async throws {
      let (window, controller) = try MediaZoomTestFactory.makeWindowHost()
      defer {
        window.isHidden = true
        window.rootViewController = nil
      }

      let image = MediaZoomTestFactory.makeImage(size: CGSize(width: 1200, height: 900))
      let loader = MediaImageLoader(cachedImage: { _ in image }, loadImage: { _ in image })
      let coordinator = MediaZoomCoordinator(imageLoader: loader)
      let items = try MediaZoomTestFactory.makeMultiItems()

      for (index, item) in items.enumerated() {
        let cell = UIView(frame: CGRect(x: 16, y: 120 + CGFloat(index) * 130, width: 170, height: 120))
        controller.view.addSubview(cell)
        coordinator.registerSourceView(cell, for: item.id)
      }

      var didDismiss = false
      let viewer = try #require(
        coordinator.presentViewer(
          items: items, initialIndex: 0, from: controller, reduceMotion: false, animated: false,
          onDidDismiss: { didDismiss = true }
        )
      )
      #expect(viewer.modalPresentationStyle == .fullScreen)
      #expect(viewer.preferredTransition != nil)
      #expect(viewer.currentMediaID == "post-multi#0")
      #expect(!viewer.counterHiddenForTesting)
      #expect(viewer.counterTextForTesting == "1 of 3")
      #expect(!viewer.altTextPillHiddenForTesting)

      viewer.setCurrentIndexForTesting(1)
      #expect(viewer.currentMediaID == "post-multi#1")
      #expect(viewer.counterTextForTesting == "2 of 3")
      #expect(viewer.altTextPillHiddenForTesting)

      viewer.setCurrentIndexForTesting(2)
      #expect(viewer.currentMediaID == "post-multi#2")
      #expect(viewer.counterTextForTesting == "3 of 3")
      #expect(!viewer.altTextPillHiddenForTesting)

      await withCheckedContinuation { continuation in
        viewer.dismiss(animated: false) { continuation.resume() }
      }
      try await Task.sleep(for: .milliseconds(50))
      #expect(didDismiss)
      #expect(coordinator.activeViewerController == nil)
    }

    @Test("Coordinator respects Reduce Motion by omitting zoom transition and using crossDissolve")
    func coordinatorReduceMotionFallback() async throws {
      let (window, controller) = try MediaZoomTestFactory.makeWindowHost()
      defer {
        window.isHidden = true
        window.rootViewController = nil
      }

      let image = MediaZoomTestFactory.makeImage(size: CGSize(width: 1200, height: 900))
      let coordinator = MediaZoomCoordinator(
        imageLoader: MediaImageLoader(cachedImage: { _ in image }, loadImage: { _ in image })
      )
      let items = try MediaZoomTestFactory.makeMultiItems()
      let cell = UIView(frame: CGRect(x: 16, y: 120, width: 170, height: 120))
      controller.view.addSubview(cell)
      coordinator.registerSourceView(cell, for: items[1].id)

      let viewer = try #require(
        coordinator.presentViewer(
          items: items, initialIndex: 1, from: controller, reduceMotion: true, animated: false
        )
      )
      #expect(viewer.preferredTransition == nil)
      #expect(viewer.modalTransitionStyle == .crossDissolve)

      await withCheckedContinuation { continuation in
        viewer.dismiss(animated: false) { continuation.resume() }
      }
    }

    @Test("Source view validation rejects detached, hidden, or offscreen recycled cells")
    func recycleSafetyValidation() throws {
      let (window, controller) = try MediaZoomTestFactory.makeWindowHost()
      defer {
        window.isHidden = true
        window.rootViewController = nil
      }

      let visible = UIView(frame: CGRect(x: 16, y: 100, width: 200, height: 150))
      controller.view.addSubview(visible)
      #expect(MediaZoomCoordinator.validatedVisibleSourceView(visible) === visible)

      visible.isHidden = true
      #expect(MediaZoomCoordinator.validatedVisibleSourceView(visible) == nil)
      visible.isHidden = false

      visible.frame = CGRect(x: 16, y: -500, width: 200, height: 150)
      #expect(MediaZoomCoordinator.validatedVisibleSourceView(visible) == nil)

      visible.frame = CGRect(x: 16, y: 100, width: 200, height: 150)
      visible.removeFromSuperview()
      #expect(MediaZoomCoordinator.validatedVisibleSourceView(visible) == nil)
    }

    @Test("MediaViewerItem.makeItems scopes IDs so reposts of identical URLs never collide")
    func scopedItemIDsAvoidRepostCollisions() {
      let uri = URI(uriString: "https://cdn.bsky.app/img/repost-same.jpg")
      let viewImage = AppBskyEmbedImages.ViewImage(
        thumb: uri,
        fullsize: uri,
        alt: "Same image",
        aspectRatio: AppBskyEmbedDefs.AspectRatio(width: 1600, height: 900)
      )

      let originalItems = MediaViewerItem.makeItems(from: [viewImage], scopeID: "post-original")
      let repostItems = MediaViewerItem.makeItems(from: [viewImage], scopeID: "post-repost")

      #expect(originalItems.count == 1)
      #expect(repostItems.count == 1)
      #expect(originalItems[0].id != repostItems[0].id)
      #expect(originalItems[0].aspectRatio == CGSize(width: 1600, height: 900))
      #expect(originalItems[0].altText == "Same image")
    }

    @Test("Single-image viewer hides counter label and styles ALT sheet in forced dark mode")
    func singleImageHidesCounterAndAltSheetUsesDarkAppearance() async throws {
      let (window, controller) = try MediaZoomTestFactory.makeWindowHost()
      defer {
        window.isHidden = true
        window.rootViewController = nil
      }

      let image = MediaZoomTestFactory.makeImage(size: CGSize(width: 1600, height: 900))
      let coordinator = MediaZoomCoordinator(
        imageLoader: MediaImageLoader(cachedImage: { _ in image }, loadImage: { _ in image })
      )
      let url = try #require(URL(string: "https://cdn.bsky.app/img/single.jpg"))
      let item = MediaViewerItem(
        id: "post-single#0",
        fullURL: url,
        aspectRatio: CGSize(width: 1600, height: 900),
        altText: "Single panoramic sunset"
      )

      let viewer = try #require(
        coordinator.presentViewer(
          items: [item], initialIndex: 0, from: controller, reduceMotion: true, animated: false
        )
      )
      #expect(viewer.counterHiddenForTesting)
      #expect(viewer.counterTextForTesting == nil)
      #expect(!viewer.altTextPillHiddenForTesting)

      let altSheet = viewer.makeAltTextSheetController(for: "Single panoramic sunset")
      #expect(altSheet.overrideUserInterfaceStyle == .dark)
      #expect(altSheet.presentationController?.traitOverrides.userInterfaceStyle == .dark)
      #expect(altSheet.view.backgroundColor == UIColor(viewer.resolvedViewerTheme().surface(.elevated)))

      await withCheckedContinuation { continuation in
        viewer.dismiss(animated: false) { continuation.resume() }
      }
    }
  }
#endif
