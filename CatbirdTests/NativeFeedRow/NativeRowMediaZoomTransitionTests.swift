#if os(iOS)
import AVFoundation
import Foundation
import Petrel
import SwiftUI
import Testing
import UIKit
@testable import Catbird

@MainActor
@Suite("Native row media zoom transitions", .serialized)
struct NativeRowMediaZoomTransitionTests {
  private struct NoAgePrompt: AgeRegulatoryChecking {
    func preflight() async -> PlatformAgeSignal { .none }
    func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
  }

  private func makeViewImage(id: String) -> AppBskyEmbedImages.ViewImage {
    let uri = URI(uriString: "https://cdn.bsky.app/img/\(id).jpg")
    return AppBskyEmbedImages.ViewImage(
      thumb: uri,
      fullsize: uri,
      alt: "Image \(id)",
      aspectRatio: AppBskyEmbedDefs.AspectRatio(width: 1200, height: 900)
    )
  }

  private func makeWindowHost() throws -> (UIWindow, UIViewController) {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let controller = UIViewController()
    controller.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
    window.rootViewController = controller
    window.isHidden = false
    window.layoutIfNeeded()
    return (window, controller)
  }

  @Test("Single-image grid zooms from container and survives same-post reconfigure but drops on reuse")
  func singleImageGridZoomSource() throws {
    let (window, controller) = try makeWindowHost()
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }

    let typography = NativeFeedRowTestFactory.typography(contentSize: .large)
    let image = makeViewImage(id: "single-1")
    let gridFrame = CGRect(x: 16, y: 80, width: 320, height: 240)
    let layout = FeedRowEmbedLayout.ImagesLayout(
      frame: gridFrame,
      slotFrames: [CGRect(origin: .zero, size: gridFrame.size)]
    )

    let grid = FeedPostImageGridView(frame: gridFrame)
    controller.view.addSubview(grid)
    grid.configure(
      images: [image],
      layout: layout,
      typography: typography,
      colors: .fallback,
      largerAltTextBadges: false
    )
    grid.layoutIfNeeded()

    let zoomSource = grid.makeZoomSource(for: [image])
    // Single-image grid returns the outer container so UIKit inherits its continuous corner radius.
    #expect(zoomSource.sourceView(forIndex: 0) === grid)

    // In-place reconfigure with the same image keeps the zoom target intact.
    grid.configure(
      images: [image],
      layout: layout,
      typography: typography,
      colors: .fallback,
      largerAltTextBadges: true
    )
    #expect(zoomSource.sourceView(forIndex: 0) === grid)

    // Reconfiguring for a different post's image invalidates the stale source.
    let otherImage = makeViewImage(id: "single-2")
    grid.configure(
      images: [otherImage],
      layout: layout,
      typography: typography,
      colors: .fallback,
      largerAltTextBadges: false
    )
    #expect(zoomSource.sourceView(forIndex: 0) == nil)

    // Re-binding original image and calling prepareForReuse invalidates the source.
    grid.configure(
      images: [image],
      layout: layout,
      typography: typography,
      colors: .fallback,
      largerAltTextBadges: false
    )
    #expect(zoomSource.sourceView(forIndex: 0) === grid)
    grid.prepareForReuse()
    #expect(zoomSource.sourceView(forIndex: 0) == nil)
  }

  @Test("Multi-image grid dynamically resolves the currently viewed slot across indices")
  func multiImageGridDynamicSlotZoomSource() throws {
    let (window, controller) = try makeWindowHost()
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }

    let typography = NativeFeedRowTestFactory.typography(contentSize: .large)
    let images = (0..<4).map { makeViewImage(id: "quad-\($0)") }
    let gridFrame = CGRect(x: 16, y: 80, width: 320, height: 200)
    let slotFrames = [
      CGRect(x: 0, y: 0, width: 159, height: 99),
      CGRect(x: 161, y: 0, width: 159, height: 99),
      CGRect(x: 0, y: 101, width: 159, height: 99),
      CGRect(x: 161, y: 101, width: 159, height: 99),
    ]
    let layout = FeedRowEmbedLayout.ImagesLayout(frame: gridFrame, slotFrames: slotFrames)

    let grid = FeedPostImageGridView(frame: gridFrame)
    controller.view.addSubview(grid)
    grid.configure(
      images: images,
      layout: layout,
      typography: typography,
      colors: .fallback,
      largerAltTextBadges: false
    )
    grid.layoutIfNeeded()

    let zoomSource = grid.makeZoomSource(for: images)
    for index in 0..<4 {
      let expectedSlot = try #require(grid.slotViewForTesting(at: index))
      #expect(zoomSource.sourceView(forIndex: index) === expectedSlot)
    }
    #expect(zoomSource.sourceView(forIndex: 4) == nil)

    // Hiding an ancestor suppresses the zoom target cleanly.
    grid.isHidden = true
    #expect(zoomSource.sourceView(forIndex: 0) == nil)
  }

  @Test("Gallery carousel resolves initial and scrolled tiles and drops stale targets on reuse")
  func galleryCarouselZoomSourceScrollsTargetIntoView() throws {
    let (window, controller) = try makeWindowHost()
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }

    let typography = NativeFeedRowTestFactory.typography(contentSize: .large)
    let images = (0..<6).map { makeViewImage(id: "gal-\($0)") }
    let carouselFrame = CGRect(x: 16, y: 100, width: 320, height: 200)
    let carousel = FeedPostGalleryCarouselView(frame: carouselFrame)
    controller.view.addSubview(carousel)
    carousel.configure(
      images: images,
      height: carouselFrame.height,
      typography: typography,
      colors: .fallback
    )
    carousel.layoutIfNeeded()

    let zoomSource = carousel.makeZoomSource(for: images)
    let firstTile = try #require(carousel.tileViewForTesting(at: 0))
    #expect(zoomSource.sourceView(forIndex: 0) === firstTile)

    // Resolving the last tile scrolls it into view and returns the live tile.
    let lastTile = try #require(carousel.tileViewForTesting(at: 5))
    #expect(zoomSource.sourceView(forIndex: 5) === lastTile)

    carousel.prepareForReuse()
    #expect(zoomSource.sourceView(forIndex: 0) == nil)
  }

  @Test("Video embed zoom source matches active modelID and clears on reuse")
  func videoEmbedZoomSource() throws {
    let (window, controller) = try makeWindowHost()
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }

    let typography = NativeFeedRowTestFactory.typography(contentSize: .large)
    let videoFrame = CGRect(x: 16, y: 120, width: 320, height: 180)
    let videoView = FeedPostVideoEmbedView(frame: videoFrame)
    controller.view.addSubview(videoView)

    let playlistURL = try #require(URL(string: "https://video.bsky.app/watch/playlist.m3u8"))
    let cid = CIDString(CID.fromDAGCBOR(Data("video-zoom-fixture".utf8)))
    let content = NativeFeedRowEmbedContent.VideoContent(
      postID: "post-video-1",
      modelID: "video-post-video-1-cid",
      cid: cid,
      playlistURL: playlistURL,
      thumbnailURL: nil,
      aspectRatio: 16.0 / 9.0,
      rawAspectRatio: VideoModel.AspectRatio(width: 1600, height: 900),
      alt: "Clip",
      isGif: false,
      postDate: Date()
    )

    videoView.configure(
      content,
      targetSize: videoFrame.size,
      typography: typography,
      colors: .fallback,
      autoplayVideos: false,
      largerAltTextBadges: false
    )

    let zoomSource = videoView.makeZoomSource(for: content.modelID)
    #expect(zoomSource.sourceView(forIndex: 0) === videoView)

    let wrongSource = videoView.makeZoomSource(for: "other-video")
    #expect(wrongSource.sourceView(forIndex: 0) == nil)

    videoView.prepareForReuse()
    #expect(zoomSource.sourceView(forIndex: 0) == nil)
  }

  @Test("Zoom interactive-dismiss guards detect active image zoom and playback controls")
  func interactiveDismissGuards() {
    let root = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    let scrollView = UIScrollView(frame: root.bounds)
    let contentView = UIView(frame: root.bounds)
    scrollView.addSubview(contentView)
    scrollView.minimumZoomScale = 1.0
    scrollView.maximumZoomScale = 4.0
    root.addSubview(scrollView)

    #expect(NativeRowMediaZoomSupport.hasActiveImageZoom(in: root) == false)

    // Simulating a zoomed-in scrollView via content/zoom state.
    final class ZoomingScrollViewDelegate: NSObject, UIScrollViewDelegate {
      weak var target: UIView?
      func viewForZooming(in scrollView: UIScrollView) -> UIView? { target }
    }
    let delegate = ZoomingScrollViewDelegate()
    delegate.target = contentView
    scrollView.delegate = delegate
    scrollView.zoomScale = 2.0
    #expect(NativeRowMediaZoomSupport.hasActiveImageZoom(in: root) == true)

    scrollView.zoomScale = 1.0
    #expect(NativeRowMediaZoomSupport.hasActiveImageZoom(in: root) == false)

    // Control hit-test guard distinguishes UIControl descendants from plain views.
    let slider = UISlider(frame: CGRect(x: 20, y: 760, width: 350, height: 44))
    let sliderChild = UIView(frame: CGRect(x: 0, y: 0, width: 20, height: 20))
    slider.addSubview(sliderChild)
    let videoCanvas = UIView(frame: CGRect(x: 0, y: 100, width: 390, height: 400))
    root.addSubview(slider)
    root.addSubview(videoCanvas)

    #expect(NativeRowMediaZoomSupport.isInteractiveControlDescendant(slider, stoppingAt: root) == true)
    #expect(NativeRowMediaZoomSupport.isInteractiveControlDescendant(sliderChild, stoppingAt: root) == true)
    #expect(NativeRowMediaZoomSupport.isInteractiveControlDescendant(videoCanvas, stoppingAt: root) == false)
  }

  @Test("Presenter attaches iOS 18 zoom transition when Reduce Motion is off and falls back when on")
  func presenterConfiguresZoomAndReduceMotionFallback() async throws {
    let (window, controller) = try makeWindowHost()
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }

    let client = await ATProtoClient(baseURL: try #require(URL(string: "https://native-zoom-test.invalid")))
    let appState = AppState(userDID: "did:plc:nativezoomtest", client: client, regulatoryChecker: NoAgePrompt())
    let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
    defer {
      sceneContext.invalidate()
      appState.cleanup()
    }

    let sourceView = UIView(frame: CGRect(x: 16, y: 120, width: 280, height: 200))
    controller.view.addSubview(sourceView)
    let zoomSource = NativeRowMediaZoomSource { _ in sourceView }
    let images = [makeViewImage(id: "present-1"), makeViewImage(id: "present-2")]

    let presenter = NativeRowMediaZoomPresenter()
    let presented = presenter.presentImages(
      images,
      initialIndex: 0,
      zoomSource: zoomSource,
      placeholderImages: [:],
      from: controller,
      appState: appState,
      sceneContext: sceneContext,
      reduceMotion: false,
      animated: false
    )
    #expect(presented)
    let modal = try #require(presenter.activeViewerController)
    #expect(modal.modalPresentationStyle == .fullScreen)
    if #available(iOS 18.0, *) {
      #expect(modal.preferredTransition != nil)
    }

    await withCheckedContinuation { continuation in
      modal.dismiss(animated: false) { continuation.resume() }
    }

    let reduceMotionPresenter = NativeRowMediaZoomPresenter()
    let presentedRM = reduceMotionPresenter.presentImages(
      images,
      initialIndex: 1,
      zoomSource: zoomSource,
      placeholderImages: [:],
      from: controller,
      appState: appState,
      sceneContext: sceneContext,
      reduceMotion: true,
      animated: false
    )
    #expect(presentedRM)
    let rmModal = try #require(reduceMotionPresenter.activeViewerController)
    if #available(iOS 18.0, *) {
      #expect(rmModal.preferredTransition == nil)
    }
    #expect(rmModal.modalTransitionStyle == .crossDissolve)
    await withCheckedContinuation { continuation in
      rmModal.dismiss(animated: false) { continuation.resume() }
    }
  }

  @Test("Fullscreen video presenter attaches zoom transition and clears coordinator state on dismiss")
  func presenterConfiguresVideoZoomTransition() async throws {
    let (window, controller) = try makeWindowHost()
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }

    let client = await ATProtoClient(baseURL: try #require(URL(string: "https://native-video-zoom-test.invalid")))
    let appState = AppState(userDID: "did:plc:nativevideozoomtest", client: client, regulatoryChecker: NoAgePrompt())
    let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
    defer {
      sceneContext.invalidate()
      appState.cleanup()
    }

    let sourceView = UIView(frame: CGRect(x: 16, y: 120, width: 320, height: 180))
    controller.view.addSubview(sourceView)
    let zoomSource = NativeRowMediaZoomSource { _ in sourceView }

    let playlistURL = try #require(URL(string: "https://video.bsky.app/watch/playlist.m3u8"))
    let cid = CIDString(CID.fromDAGCBOR(Data("video-present-fixture".utf8)))
    let model = VideoModel(
      id: "video-zoom-present-1",
      url: playlistURL,
      type: .hlsStream(playlistURL: playlistURL, cid: cid, aspectRatio: VideoModel.AspectRatio(width: 16, height: 9)),
      aspectRatio: 16.0 / 9.0,
      thumbnailURL: nil,
      alt: "Clip"
    )
    let player = AVPlayer()
    let presenter = NativeRowMediaZoomPresenter()
    let presented = presenter.presentFullscreenVideo(
      player: player,
      model: model,
      zoomSource: zoomSource,
      from: controller,
      appState: appState,
      sceneContext: sceneContext,
      reduceMotion: false,
      animated: false
    )
    #expect(presented)
    let modal = try #require(presenter.activeViewerController)
    #expect(modal.modalPresentationStyle == .fullScreen)
    if #available(iOS 18.0, *) {
      #expect(modal.preferredTransition != nil)
    }

    await withCheckedContinuation { continuation in
      modal.dismiss(animated: false) { continuation.resume() }
    }
    try await Task.sleep(for: .milliseconds(50))
    #expect(presenter.activeViewerController == nil)
  }

  @Test("NativeFeedPostCell image tap delivers a live zoom source for the tapped grid")
  func cellImageTapProvidesLiveZoomSource() throws {
    let (window, controller) = try makeWindowHost()
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }

    var capturedSource: NativeRowMediaZoomSource?
    var capturedIndex: Int?
    let actions = NativeFeedRowActions(
      openPost: { _ in },
      openProfile: { _ in },
      openLink: { _ in },
      openImagesWithZoom: { _, index, source, _ in
        capturedIndex = index
        capturedSource = source
      },
      actionBar: { _ in NativeFeedRowTestFactory.noOpActionBarActions },
      optionsMenu: { _ in [] },
      layoutWidthChanged: { _, _ in }
    )

    let typography = NativeFeedRowTestFactory.typography(contentSize: .large)
    let base = try NativeFeedRowTestFactory.content(text: "Photo post", postKey: "zoom-cell")
    let images = [makeViewImage(id: "cell-img-0"), makeViewImage(id: "cell-img-1")]
    let imgContent = NativeFeedRowEmbedContent.ImagesContent(images: images, aspectRatio: 1.667)
    let input = FeedRowLayoutInput(
      postID: "zoom-cell",
      width: NativeFeedRowTestFactory.width,
      typography: typography,
      displayName: base.displayName,
      handle: base.handle,
      timeText: base.timeText,
      verificationSymbol: nil,
      text: base.text,
      contentSignature: try FeedRowTestPosts.signature(),
      displayScale: 3,
      embed: .images(aspectRatio: imgContent.aspectRatio, count: images.count)
    )
    let layout = FeedRowLayoutEngine.layout(input)
    let content = NativeFeedRowContent(
      post: base.post,
      layout: layout,
      text: base.text,
      displayName: base.displayName,
      handle: base.handle,
      timeText: base.timeText,
      timeAccessibilityLabel: base.timeAccessibilityLabel,
      verification: nil,
      actionBarState: base.actionBarState,
      metadataColor: base.metadataColor,
      actionBarCounts: base.actionBarCounts,
      avatarURL: base.avatarURL,
      embed: .images(imgContent)
    )

    let cell = NativeFeedPostCell(frame: CGRect(x: 0, y: 80, width: layout.width, height: layout.height))
    controller.view.addSubview(cell)
    cell.configure(
      content,
      typography: typography,
      actions: actions,
      shadowUpdates: NativeFeedRowTestFactory.finishedShadowUpdates
    )
    cell.layoutIfNeeded()

    let grid = try #require(cell.imageGridViewForTesting)
    let secondSlot = try #require(grid.slotViewForTesting(at: 1))
    #expect(secondSlot.accessibilityActivate())
    #expect(capturedIndex == 1)
    let source = try #require(capturedSource)
    #expect(source.sourceView(forIndex: 1) === secondSlot)
    #expect(source.sourceView(forIndex: 0) === grid.slotViewForTesting(at: 0))
  }

  @Test("aspectFitAlignmentRect computes centered media bounds inside safe area")
  func aspectFitAlignmentRectComputesMediaRect() throws {
    let safeBounds = CGRect(x: 0, y: 62, width: 402, height: 778)
    let landscape = try #require(
      NativeRowMediaZoomSupport.aspectFitAlignmentRect(
        mediaSize: CGSize(width: 1200, height: 800),
        in: safeBounds
      )
    )
    #expect(abs(landscape.minX - 0) < 0.5)
    #expect(abs(landscape.width - 402) < 0.5)
    #expect(abs(landscape.height - 268) < 0.5)
    #expect(abs(landscape.midY - safeBounds.midY) < 0.5)

    #expect(NativeRowMediaZoomSupport.aspectFitAlignmentRect(mediaSize: nil, in: safeBounds) == nil)
    #expect(NativeRowMediaZoomSupport.aspectFitAlignmentRect(mediaSize: .zero, in: safeBounds) == nil)
    #expect(NativeRowMediaZoomSupport.aspectFitAlignmentRect(mediaSize: CGSize(width: 100, height: 100), in: .zero) == nil)
  }

  @Test("ZoomableImageViewController disables scroll pan at 1x zoom so native zoom dismiss works")
  func zoomableImageViewControllerGatesPanAtRestingZoom() throws {
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200))
    let image = renderer.image { ctx in
      UIColor.systemGreen.setFill()
      ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
    }
    let vc = ZoomableImageViewController(
      uiImage: image,
      altText: "Test",
      liveTextSupported: false,
      disablePanAtMinimumZoom: true
    )
    vc.loadViewIfNeeded()
    vc.view.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    vc.view.layoutIfNeeded()

    #expect(!vc.scrollViewForTesting.panGestureRecognizer.isEnabled)
    vc.scrollViewForTesting.setZoomScale(2.0, animated: false)
    vc.scrollViewDidZoom(vc.scrollViewForTesting)
    #expect(vc.scrollViewForTesting.panGestureRecognizer.isEnabled)

    vc.resetZoomToMinimum()
    #expect(!vc.scrollViewForTesting.panGestureRecognizer.isEnabled)
  }
}
#endif
