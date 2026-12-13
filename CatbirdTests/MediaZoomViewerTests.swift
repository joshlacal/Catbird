#if os(iOS)
  import AVFoundation
  import Foundation
  import Petrel
  import Testing
  import UIKit
  @testable import Catbird

  @MainActor
  private enum MediaZoomTestFactory {
    static func makeImage(size: CGSize) -> UIImage {
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      let renderer = UIGraphicsImageRenderer(size: size, format: format)
      return renderer.image { ctx in
        UIColor.systemTeal.setFill()
        ctx.fill(CGRect(origin: .zero, size: size))
      }
    }

    static func makeWindowHost() throws -> (UIWindow, UIViewController) {
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: scene)
      let controller = UIViewController()
      controller.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
      window.rootViewController = controller
      window.isHidden = false
      window.layoutIfNeeded()
      return (window, controller)
    }

    static func makeMultiItems() throws -> [MediaViewerItem] {
      [
        MediaViewerItem(
          id: "post-multi#0",
          fullURL: try #require(URL(string: "https://cdn.bsky.app/img/m0.jpg")),
          aspectRatio: CGSize(width: 1200, height: 900),
          altText: "First photo description"
        ),
        MediaViewerItem(
          id: "post-multi#1",
          fullURL: try #require(URL(string: "https://cdn.bsky.app/img/m1.jpg")),
          aspectRatio: CGSize(width: 1200, height: 900),
          altText: nil
        ),
        MediaViewerItem(
          id: "post-multi#2",
          fullURL: try #require(URL(string: "https://cdn.bsky.app/img/m2.jpg")),
          aspectRatio: CGSize(width: 1200, height: 900),
          altText: "Third photo description"
        )
      ]
    }
  }

  @MainActor
  @Suite("MediaZoomViewer layout & gestures", .serialized)
  struct MediaZoomPageTests {
    @Test("Zoomable page sizes imageView to exact AVMakeRect with contentInset centering and .never adjustment")
    func exactAspectFitAlignmentRect() throws {
      let image = MediaZoomTestFactory.makeImage(size: CGSize(width: 1600, height: 900))
      let url = try #require(URL(string: "https://cdn.bsky.app/img/exact-16-9.jpg"))
      let item = MediaViewerItem(
        id: "post-1#0",
        fullURL: url,
        aspectRatio: CGSize(width: 1600, height: 900),
        altText: "Wide landscape photo"
      )
      let loader = MediaImageLoader(cachedImage: { _ in image }, loadImage: { _ in image })

      let page = ZoomableMediaPageViewController(
        index: 0, totalCount: 1, item: item, imageLoader: loader, spinnerColor: .white
      )
      let viewport = CGRect(x: 0, y: 0, width: 393, height: 852)
      page.loadViewIfNeeded()
      page.view.frame = viewport
      page.view.layoutIfNeeded()

      let expected = AVMakeRect(aspectRatio: CGSize(width: 1600, height: 900), insideRect: viewport)
      #expect(page.scrollViewForTesting.contentInsetAdjustmentBehavior == .never)
      #expect(abs(page.imageViewForTesting.frame.width - expected.width) < 0.05)
      #expect(abs(page.imageViewForTesting.frame.height - expected.height) < 0.05)
      #expect(abs(page.scrollViewForTesting.contentSize.width - expected.width) < 0.05)
      #expect(abs(page.scrollViewForTesting.contentSize.height - expected.height) < 0.05)

      let alignmentRect = try #require(page.currentImageAlignmentRect(in: page.view))
      // UIScrollView snaps contentOffset to display pixel boundaries (<= 1/scale pt).
      #expect(abs(alignmentRect.minX - expected.minX) < 0.5)
      #expect(abs(alignmentRect.minY - expected.minY) < 0.5)
      #expect(abs(alignmentRect.width - expected.width) < 0.5)
      #expect(abs(alignmentRect.height - expected.height) < 0.5)
    }

    @Test("Pre-decode alignment rect uses item.aspectRatio on frame 0 before network load finishes")
    func preDecodeAlignmentRectUsesDeclaredAspectRatio() throws {
      let url = try #require(URL(string: "https://cdn.bsky.app/img/pending-16-9.jpg"))
      let item = MediaViewerItem(id: "post-pending#0", fullURL: url, aspectRatio: CGSize(width: 16, height: 9))
      let loader = MediaImageLoader(
        cachedImage: { _ in nil },
        loadImage: { _ in
          try await Task.sleep(for: .seconds(60))
          throw CancellationError()
        }
      )

      let page = ZoomableMediaPageViewController(
        index: 0, totalCount: 1, item: item, imageLoader: loader, spinnerColor: .white
      )
      let viewport = CGRect(x: 0, y: 0, width: 393, height: 852)
      page.loadViewIfNeeded()
      page.view.frame = viewport
      page.view.layoutIfNeeded()

      let expected = AVMakeRect(aspectRatio: CGSize(width: 16, height: 9), insideRect: viewport)
      let alignmentRect = try #require(page.currentImageAlignmentRect(in: page.view))
      // UIScrollView snaps contentOffset to display pixel boundaries (<= 1/scale pt).
      #expect(abs(alignmentRect.minX - expected.minX) < 0.5)
      #expect(abs(alignmentRect.minY - expected.minY) < 0.5)
      #expect(abs(alignmentRect.width - expected.width) < 0.5)
      #expect(abs(alignmentRect.height - expected.height) < 0.5)
    }

    @Test("1.0x pan gating disables inner scrollView pan at rest and enables during zoom")
    func restingPanGatingAndZoomEnablement() throws {
      let image = MediaZoomTestFactory.makeImage(size: CGSize(width: 1200, height: 800))
      let url = try #require(URL(string: "https://cdn.bsky.app/img/pan-gate.jpg"))
      let item = MediaViewerItem(id: "pan#0", fullURL: url, aspectRatio: image.size)
      let loader = MediaImageLoader(cachedImage: { _ in image }, loadImage: { _ in image })

      let page = ZoomableMediaPageViewController(
        index: 0, totalCount: 1, item: item, imageLoader: loader, spinnerColor: .white
      )
      page.loadViewIfNeeded()
      page.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
      page.view.layoutIfNeeded()

      let scroll = page.scrollViewForTesting
      #expect(!scroll.panGestureRecognizer.isEnabled)

      page.scrollViewWillBeginZooming(scroll, with: page.imageViewForTesting)
      #expect(scroll.panGestureRecognizer.isEnabled)

      scroll.setZoomScale(2.5, animated: false)
      page.scrollViewDidZoom(scroll)
      page.scrollViewDidEndZooming(scroll, with: page.imageViewForTesting, atScale: 2.5)
      #expect(scroll.panGestureRecognizer.isEnabled)

      page.resetZoom(animated: false)
      #expect(!scroll.panGestureRecognizer.isEnabled)
    }

    @Test("Interactive dismiss velocity cone allows downward pull and pinch-close at 1x")
    func velocityConeAllowsDownwardAndPinch() {
      #expect(
        MediaPagerViewController.shouldBeginInteractiveDismiss(
          willBegin: true, zoomScale: 1.0, isActivelyPaging: false, velocity: CGVector(dx: 12, dy: 240)
        )
      )
      #expect(
        MediaPagerViewController.shouldBeginInteractiveDismiss(
          willBegin: true, zoomScale: 1.0, isActivelyPaging: false, velocity: CGVector(dx: 2, dy: -3)
        )
      )
    }

    @Test("Interactive dismiss rejects horizontal swipes, upward swipes, zoom, paging, and controls")
    func velocityConeRejectsConflictingGestures() {
      struct DismissCase {
        let willBegin: Bool
        let scale: CGFloat
        let paging: Bool
        let velocity: CGVector
        let onControl: Bool
      }
      let cases: [DismissCase] = [
        DismissCase(willBegin: true, scale: 1.0, paging: false, velocity: CGVector(dx: -320, dy: 25), onControl: false),
        DismissCase(willBegin: true, scale: 1.0, paging: false, velocity: CGVector(dx: 100, dy: 100), onControl: false),
        DismissCase(willBegin: true, scale: 1.0, paging: false, velocity: CGVector(dx: 0, dy: -220), onControl: false),
        DismissCase(willBegin: true, scale: 1.8, paging: false, velocity: CGVector(dx: 0, dy: 300), onControl: false),
        DismissCase(willBegin: true, scale: 1.0, paging: true, velocity: CGVector(dx: 0, dy: 300), onControl: false),
        DismissCase(willBegin: true, scale: 1.0, paging: false, velocity: CGVector(dx: 0, dy: 300), onControl: true),
        DismissCase(willBegin: false, scale: 1.0, paging: false, velocity: CGVector(dx: 0, dy: 300), onControl: false)
      ]
      for item in cases {
        #expect(
          !MediaPagerViewController.shouldBeginInteractiveDismiss(
            willBegin: item.willBegin,
            zoomScale: item.scale,
            isActivelyPaging: item.paging,
            velocity: item.velocity,
            startedOnControl: item.onControl
          )
        )
      }
    }
  }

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
