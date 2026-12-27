#if os(iOS)
  import AVFoundation
  import Foundation
  import Testing
  import UIKit
  @testable import Catbird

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
  @Suite("MediaZoomViewer recovery, share & alt-text", .serialized)
  struct MediaZoomRecoveryAndAltTextTests {
    @Test("Failed load without placeholder clears loadTask, shows Retry UI, and recovers on retry")
    func failedLoadWithoutPlaceholderRecoversOnRetry() async throws {
      let fullImage = MediaZoomTestFactory.makeImage(size: CGSize(width: 1600, height: 900))
      let url = try #require(URL(string: "https://cdn.bsky.app/img/retry-empty.jpg"))
      let item = MediaViewerItem(id: "retry#0", fullURL: url, aspectRatio: CGSize(width: 1600, height: 900))

      var attempts = 0
      let loader = MediaImageLoader(
        cachedImage: { _ in nil },
        loadImage: { _ in
          attempts += 1
          if attempts == 1 { throw MediaZoomTestFactory.StubLoadError() }
          return fullImage
        }
      )

      let page = ZoomableMediaPageViewController(index: 0, item: item, imageLoader: loader, spinnerColor: .white)
      let viewport = CGRect(x: 0, y: 0, width: 393, height: 852)
      page.loadViewIfNeeded()
      page.view.frame = viewport
      page.view.layoutIfNeeded()

      await MediaZoomTestFactory.waitUntil { page.loadState == .failed && !page.isLoadTaskActiveForTesting }
      #expect(attempts == 1)
      #expect(!page.spinner.isAnimating)
      #expect(!page.errorContainerForTesting.isHidden)
      #expect(page.compactRetryButtonForTesting.isHidden)
      #expect(page.retryButtonForTesting is UIControl)

      page.retryLoad()
      await MediaZoomTestFactory.waitUntil { page.loadState == .loaded && !page.isLoadTaskActiveForTesting }
      #expect(attempts == 2)
      #expect(page.loadedImage === fullImage)
      #expect(page.errorContainerForTesting.isHidden)
      #expect(page.scrollViewForTesting.contentInsetAdjustmentBehavior == .never)
      let expected = AVMakeRect(aspectRatio: CGSize(width: 1600, height: 900), insideRect: viewport)
      #expect(abs(page.imageViewForTesting.frame.width - expected.width) < 0.05)
    }

    @Test("Failed load with placeholder shows compact Retry pill and recovers via preloadImageIfNeeded")
    func failedLoadWithPlaceholderRecoversViaPreload() async throws {
      let placeholder = MediaZoomTestFactory.makeImage(size: CGSize(width: 400, height: 300))
      let fullImage = MediaZoomTestFactory.makeImage(size: CGSize(width: 1200, height: 900))
      let url = try #require(URL(string: "https://cdn.bsky.app/img/retry-placeholder.jpg"))
      let item = MediaViewerItem(id: "retry#1", fullURL: url, aspectRatio: CGSize(width: 1200, height: 900))

      var attempts = 0
      let loader = MediaImageLoader(
        cachedImage: { _ in nil },
        loadImage: { _ in
          attempts += 1
          if attempts == 1 { throw MediaZoomTestFactory.StubLoadError() }
          return fullImage
        }
      )

      let page = ZoomableMediaPageViewController(
        index: 0, item: item, placeholderImage: placeholder, imageLoader: loader, spinnerColor: .white
      )
      page.loadViewIfNeeded()
      page.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
      page.view.layoutIfNeeded()

      await MediaZoomTestFactory.waitUntil { page.loadState == .failed && !page.isLoadTaskActiveForTesting }
      #expect(page.imageViewForTesting.image === placeholder)
      #expect(page.errorContainerForTesting.isHidden)
      #expect(!page.compactRetryButtonForTesting.isHidden)

      page.preloadImageIfNeeded()
      await MediaZoomTestFactory.waitUntil { page.loadState == .loaded && !page.isLoadTaskActiveForTesting }
      #expect(attempts == 2)
      #expect(page.loadedImage === fullImage)
      #expect(page.compactRetryButtonForTesting.isHidden)
    }

    @Test("Share payload prefers loaded image, falls back to placeholder/cache, then fullURL")
    func sharePayloadResolutionFallbackOrder() throws {
      let placeholder = MediaZoomTestFactory.makeImage(size: CGSize(width: 300, height: 200))
      let fullImage = MediaZoomTestFactory.makeImage(size: CGSize(width: 1200, height: 800))
      let urlA = try #require(URL(string: "https://cdn.bsky.app/img/share-a.jpg"))
      let urlB = try #require(URL(string: "https://cdn.bsky.app/img/share-b.jpg"))
      let itemA = MediaViewerItem(id: "share#0", fullURL: urlA, aspectRatio: placeholder.size)
      let itemB = MediaViewerItem(id: "share#1", fullURL: urlB, aspectRatio: placeholder.size)

      let pendingLoader = MediaImageLoader(
        cachedImage: { _ in nil },
        loadImage: { _ in
          try await Task.sleep(for: .seconds(60))
          throw CancellationError()
        }
      )
      let viewerWithPlaceholder = MediaPagerViewController(
        items: [itemA, itemB],
        initialIndex: 0,
        imageLoader: pendingLoader,
        placeholderImages: [itemA.id: placeholder],
        fontManager: .environmentDefault,
        theme: MediaZoomCoordinator.defaultDarkViewerTheme(),
        onDidDismiss: nil
      )
      viewerWithPlaceholder.loadViewIfNeeded()

      let page0 = try #require(viewerWithPlaceholder.currentPageForTesting)
      #expect(page0.loadedImage == nil)
      #expect(page0.shareableImage === placeholder)
      #expect((viewerWithPlaceholder.shareActivityItems(for: 0).first as? UIImage) === placeholder)
      #expect((viewerWithPlaceholder.shareActivityItems(for: 1).first as? URL) == urlB)

      let cachedLoader = MediaImageLoader(cachedImage: { _ in fullImage }, loadImage: { _ in fullImage })
      let cachedViewer = MediaPagerViewController(items: [itemA], initialIndex: 0, imageLoader: cachedLoader)
      cachedViewer.loadViewIfNeeded()
      #expect((cachedViewer.shareActivityItems(for: 0).first as? UIImage) === fullImage)
    }

    @Test("Alt-text preview supports popover vs sheet mode, fills tall iPhone sheet, and copies to pasteboard")
    func altTextSheetSizingAndCopy() throws {
      let longAlt = Array(repeating: "Detailed twilight alleyway description.", count: 25).joined(separator: " ")
      #expect(AltTextPreviewView(altText: longAlt).presentationMode == .popover)
      #expect(AltTextPreviewView(altText: longAlt, presentationMode: .sheet).presentationMode == .sheet)

      let url = try #require(URL(string: "https://cdn.bsky.app/img/alt-sheet.jpg"))
      let item = MediaViewerItem(id: "alt#0", fullURL: url, altText: longAlt)
      let image = MediaZoomTestFactory.makeImage(size: CGSize(width: 800, height: 600))
      let loader = MediaImageLoader(cachedImage: { _ in image }, loadImage: { _ in image })
      let viewer = MediaPagerViewController(items: [item], initialIndex: 0, imageLoader: loader)
      viewer.loadViewIfNeeded()

      let sheetController = viewer.makeAltTextSheetController(for: longAlt)
      if viewer.traitCollection.userInterfaceIdiom == .phone {
        #expect(sheetController.modalPresentationStyle == .pageSheet)
        let detents = try #require(sheetController.sheetPresentationController?.detents)
        #expect(detents.count == 2)
        sheetController.view.frame = CGRect(x: 0, y: 0, width: 393, height: 700)
        sheetController.view.layoutIfNeeded()
        #expect(sheetController.view.bounds.height > 320)
      }

      let previousPasteboard = UIPasteboard.general.string
      defer { UIPasteboard.general.string = previousPasteboard }
      DarkAltTextSheetView.copyAltTextToPasteboard(longAlt)
      #expect(UIPasteboard.general.string == longAlt)
    }
  }
#endif
