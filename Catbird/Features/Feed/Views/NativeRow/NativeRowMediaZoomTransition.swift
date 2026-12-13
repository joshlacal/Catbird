#if os(iOS)
import AVFoundation
import AVKit
import Observation
import OSLog
import Petrel
import SwiftUI
import UIKit

private let mediaZoomLogger = Logger(subsystem: "blue.catbird", category: "NativeRowMediaZoom")

// MARK: - Media Zoom Source

/// Resolves the live UIKit view a fullscreen media viewer zooms out from and back into.
///
/// Captures weak references to reusable cell subviews paired with an immutable content identity
/// so a recycled or offscreen cell never becomes a stale zoom target, while an in-place
/// reconfigure for the same post keeps its return target intact.
@MainActor
struct NativeRowMediaZoomSource {
  private let resolveView: @MainActor (_ index: Int) -> UIView?

  init(resolve: @escaping @MainActor (_ index: Int) -> UIView?) {
    self.resolveView = resolve
  }

  /// Resolves the zoom source view for `index`, returning `nil` if the view is no longer visible
  /// in a window or has collapsed bounds.
  func sourceView(forIndex index: Int) -> UIView? {
    guard let view = resolveView(index),
          let window = view.window,
          view.bounds.width > 0,
          view.bounds.height > 0 else {
      return nil
    }
    var cursor: UIView? = view
    while let current = cursor {
      guard !current.isHidden, current.alpha > 0.01 else { return nil }
      cursor = current.superview
    }
    let rectInWindow = view.convert(view.bounds, to: window)
    guard rectInWindow.intersects(window.bounds) else { return nil }
    return view
  }
}

// MARK: - Zoom Options Support

/// Shared UIKit zoom transition helpers for native media viewers (feed rows and chat transcript).
enum NativeRowMediaZoomSupport {
  /// Returns `true` when any visible zoomable `UIScrollView` inside `rootView` is currently
  /// zoomed past its resting scale, so interactive zoom dismissal yields to image panning.
  @MainActor
  static func hasActiveImageZoom(in rootView: UIView) -> Bool {
    hasActiveImageZoom(in: rootView, relativeTo: rootView)
  }

  @MainActor
  private static func hasActiveImageZoom(in view: UIView, relativeTo rootView: UIView) -> Bool {
    guard !view.isHidden, view.alpha > 0.01 else { return false }
    if let scrollView = view as? UIScrollView,
       scrollView.maximumZoomScale > scrollView.minimumZoomScale,
       scrollView.zoomScale > scrollView.minimumZoomScale + 0.01 {
      let frameInRoot = scrollView.convert(scrollView.bounds, to: rootView)
      if frameInRoot.intersects(rootView.bounds) {
        return true
      }
    }
    for subview in view.subviews {
      if hasActiveImageZoom(in: subview, relativeTo: rootView) {
        return true
      }
    }
    return false
  }

  /// Returns `true` when `view` is or sits inside a `UIControl` (such as an `AVPlayerViewController`
  /// scrubber slider or button), so interactive zoom dismissal does not steal control drags.
  @MainActor
  static func isInteractiveControlDescendant(_ view: UIView, stoppingAt root: UIView) -> Bool {
    var cursor: UIView? = view
    while let current = cursor, current !== root {
      if current is UIControl { return true }
      cursor = current.superview
    }
    return false
  }

  /// Computes the aspect-fit media rectangle inside `containerRect` (in `zoomedViewController.view`
  /// coordinates) for `UIViewController.Transition.ZoomOptions.alignmentRectProvider`.
  /// Returns `nil` when either dimension is unavailable so UIKit falls back cleanly.
  static func aspectFitAlignmentRect(
    mediaSize: CGSize?,
    in containerRect: CGRect
  ) -> CGRect? {
    guard containerRect.width > 0, containerRect.height > 0,
          let mediaSize, mediaSize.width > 0, mediaSize.height > 0 else {
      return nil
    }
    let fitted = AVMakeRect(aspectRatio: mediaSize, insideRect: containerRect)
    guard fitted.width > 0, fitted.height > 0 else { return nil }
    return fitted
  }

  /// Resolves the live displayed image size from the active `ZoomableImageViewController` child
  /// of `controller`, preferring the current page in a multi-image pager.
  @MainActor
  static func activeDisplayedImageSize(in controller: UIViewController) -> CGSize? {
    var fallback: CGSize?
    for child in controller.children {
      if let zoomVC = child as? ZoomableImageViewController,
         zoomVC.isViewLoaded,
         let size = zoomVC.displayedImageSize {
        if zoomVC.isCurrentPage {
          return size
        }
        if fallback == nil {
          fallback = size
        }
      }
      if let nested = activeDisplayedImageSize(in: child) {
        return nested
      }
    }
    return fallback
  }

  /// Resolves the live rendered video bounds from an embedded `AVPlayerViewController`, converted
  /// into `targetView`'s coordinate space, when playback layout is ready.
  @MainActor
  static func activeVideoBounds(
    in controller: UIViewController,
    relativeTo targetView: UIView
  ) -> CGRect? {
    for child in controller.children {
      if let playerVC = child as? AVPlayerViewController,
         playerVC.isViewLoaded,
         playerVC.videoBounds.width > 1,
         playerVC.videoBounds.height > 1 {
        let converted = playerVC.view.convert(playerVC.videoBounds, to: targetView)
        if converted.width > 1, converted.height > 1 {
          return converted
        }
      }
      if let nested = activeVideoBounds(in: child, relativeTo: targetView) {
        return nested
      }
    }
    return nil
  }

  /// Builds `UIViewController.Transition.ZoomOptions` for an image viewer whose interactive
  /// dismissal yields while the user is zoomed into a photo and aligns the source thumbnail
  /// directly onto the aspect-fit image rect.
  @MainActor
  static func makeImageZoomOptions(
    zoomedViewProvider: @escaping @MainActor () -> UIView?,
    mediaSizeProvider: (@MainActor () -> CGSize?)? = nil
  ) -> UIViewController.Transition.ZoomOptions {
    let options = UIViewController.Transition.ZoomOptions()
    options.interactiveDismissShouldBegin = { context in
      guard context.willBegin else { return false }
      guard let rootView = zoomedViewProvider() else { return true }
      let zoomedIn = hasActiveImageZoom(in: rootView)
      mediaZoomLogger.debug("image interactiveDismissShouldBegin willBegin=\(context.willBegin) zoomedIn=\(zoomedIn)")
      return !zoomedIn
    }
    if let mediaSizeProvider {
      options.alignmentRectProvider = { context in
        guard let zoomedView = context.zoomedViewController.view else { return nil }
        let insets = zoomedView.safeAreaInsets == .zero
          ? (zoomedView.window?.safeAreaInsets ?? context.sourceView.window?.safeAreaInsets ?? .zero)
          : zoomedView.safeAreaInsets
        let safeBounds = zoomedView.bounds.inset(by: insets)
        let mediaSize = activeDisplayedImageSize(in: context.zoomedViewController) ?? mediaSizeProvider()
        return aspectFitAlignmentRect(mediaSize: mediaSize, in: safeBounds)
      }
    }
    return options
  }

  /// Builds `UIViewController.Transition.ZoomOptions` for a fullscreen video player whose
  /// interactive dismissal yields when a touch begins on a playback control and aligns the
  /// source video card directly onto the rendered video frame.
  @MainActor
  static func makeVideoZoomOptions(
    zoomedViewProvider: @escaping @MainActor () -> UIView?,
    mediaSizeProvider: (@MainActor () -> CGSize?)? = nil
  ) -> UIViewController.Transition.ZoomOptions {
    let options = UIViewController.Transition.ZoomOptions()
    options.interactiveDismissShouldBegin = { context in
      guard context.willBegin else { return false }
      guard let rootView = zoomedViewProvider() else { return true }
      if let hit = rootView.hitTest(context.location, with: nil),
         isInteractiveControlDescendant(hit, stoppingAt: rootView) {
        return false
      }
      return true
    }
    if let mediaSizeProvider {
      options.alignmentRectProvider = { context in
        let zoomedVC = context.zoomedViewController
        guard let zoomedView = zoomedVC.view else { return nil }
        if let liveVideoRect = activeVideoBounds(in: zoomedVC, relativeTo: zoomedView) {
          return liveVideoRect
        }
        let topInset = zoomedView.safeAreaInsets.top > 0
          ? zoomedView.safeAreaInsets.top
          : (zoomedView.window?.safeAreaInsets.top ?? context.sourceView.window?.safeAreaInsets.top ?? 0)
        let topBarHeight = ControlHeight.minHitTarget + Space.xs * 2
        let playerArea = CGRect(
          x: 0,
          y: topInset + topBarHeight,
          width: zoomedView.bounds.width,
          height: max(0, zoomedView.bounds.height - topInset - topBarHeight)
        )
        return aspectFitAlignmentRect(mediaSize: mediaSizeProvider(), in: playerArea)
      }
    }
    return options
  }
}

// MARK: - Hosting Controller

/// Full-screen hosting controller whose dismissal callback fires strictly once when the modal
/// finishes leaving the screen (never on cancelled interactive zoom dismissals or child sheets).
@MainActor
final class NativeRowMediaHostingController: UIHostingController<AnyView> {
  private var onDidDismiss: (() -> Void)?
  private var didNotifyDismissal = false

  init(rootView: AnyView, onDidDismiss: @escaping @MainActor () -> Void) {
    self.onDidDismiss = onDidDismiss
    super.init(rootView: rootView)
  }

  @available(*, unavailable)
  required init?(coder aDecoder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  isolated deinit {
    notifyDismissedIfNeeded()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if isBeingDismissed || presentingViewController == nil {
      notifyDismissedIfNeeded()
    }
  }

  private func notifyDismissedIfNeeded() {
    guard !didNotifyDismissal else { return }
    didNotifyDismissal = true
    let callback = onDidDismiss
    onDidDismiss = nil
    callback?()
  }
}

// MARK: - Media Zoom Presenter

/// Presents native feed rows' fullscreen image and video viewers directly from the owning UIKit
/// feed controller using iOS 18+ `UIViewController.Transition.zoom`, delegating image galleries
/// directly to `MediaZoomCoordinator` / `MediaPagerViewController`.
@MainActor
final class NativeRowMediaZoomPresenter {
  private let imageZoomCoordinator = MediaZoomCoordinator(imageLoader: .catbird)
  private(set) weak var activeViewerController: UIViewController?

  /// Exposed for unit tests to inspect the active image viewer index tracked for dynamic zoom return.
  var currentImageIndexForTesting: Int? {
    (activeViewerController as? MediaPagerViewController)?.currentIndex
  }

  func setCurrentImageIndexForTesting(_ index: Int) {
    (activeViewerController as? MediaPagerViewController)?.setCurrentIndexForTesting(index)
  }

  /// Presents `MediaPagerViewController` from `presenter` with a native zoom transition tied to
  /// `zoomSource`. Returns `true` if presentation started via UIKit, or `false` if the caller
  /// should fall back (e.g. `presenter` is not attached to a window).
  @discardableResult
  func presentImages(
    _ images: [AppBskyEmbedImages.ViewImage],
    initialIndex: Int,
    zoomSource: NativeRowMediaZoomSource?,
    placeholderImages: [String: UIImage],
    from presenter: UIViewController,
    appState: AppState,
    sceneContext: SceneNavigationContext,
    reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled,
    animated: Bool = true
  ) -> Bool {
    guard !images.isEmpty,
          presenter.view.window != nil,
          activeViewerController == nil,
          presenter.presentedViewController == nil else {
      return false
    }

    let scopeID = "native-\(UUID().uuidString)"
    let items = MediaViewerItem.makeItems(from: images, scopeID: scopeID)
    var mappedPlaceholders: [String: UIImage] = [:]
    mappedPlaceholders.reserveCapacity(placeholderImages.count)
    for (index, image) in images.enumerated() where items.indices.contains(index) {
      if let placeholder = placeholderImages[image.id] {
        mappedPlaceholders[items[index].id] = placeholder
      }
    }

    let viewerTheme = MediaZoomCoordinator.defaultDarkViewerTheme(
      accent: appState.themeManager.currentAccentColor
    )
    let viewer = imageZoomCoordinator.presentViewer(
      items: items,
      initialIndex: initialIndex,
      from: presenter,
      placeholderImages: mappedPlaceholders,
      sourceViewResolver: zoomSource.map { source in
        { _, index in source.sourceView(forIndex: index) }
      },
      fontManager: appState.fontManager,
      theme: viewerTheme,
      reduceMotion: reduceMotion,
      animated: animated,
      onDidDismiss: { [weak self] in
        self?.activeViewerController = nil
      }
    )

    guard let viewer else { return false }
    activeViewerController = viewer
    return true
  }

  /// Presents `FullscreenVideoPlayerView` from `presenter` with a native zoom transition tied to
  /// `zoomSource`. Returns `true` if presentation started via UIKit, or `false` if the caller
  /// should fall back.
  @discardableResult
  func presentFullscreenVideo(
    player: AVPlayer,
    model: VideoModel,
    zoomSource: NativeRowMediaZoomSource?,
    from presenter: UIViewController,
    appState: AppState,
    sceneContext: SceneNavigationContext,
    reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled,
    animated: Bool = true
  ) -> Bool {
    guard presenter.view.window != nil,
          activeViewerController == nil,
          presenter.presentedViewController == nil else {
      return false
    }

    let canUseZoom = !reduceMotion && zoomSource?.sourceView(forIndex: 0) != nil

    let modelID = model.id
    VideoCoordinator.shared.setFullscreenActive(true, for: modelID)

    let host = NativeRowMediaHostingController(
      rootView: AnyView(
        FullscreenVideoPlayerView(originalPlayer: player, model: model)
          .trackingModerationPolicy(of: appState)
          .applyAppStateEnvironment(appState)
          .environment(sceneContext)
          .environment(\.fontManager, appState.fontManager)
      ),
      onDidDismiss: { [weak self] in
        self?.activeViewerController = nil
        VideoCoordinator.shared.setFullscreenActive(false, for: modelID)
      }
    )

    host.modalPresentationStyle = .fullScreen
    host.overrideUserInterfaceStyle = .dark
    if canUseZoom, let zoomSource {
      let fallbackVideoSize: CGSize? = {
        let ratio = model.aspectRatio
        if ratio.isFinite, ratio > 0 {
          return CGSize(width: ratio, height: 1)
        }
        let presentationSize = player.currentItem?.presentationSize ?? .zero
        if presentationSize.width > 0, presentationSize.height > 0 {
          return presentationSize
        }
        return nil
      }()
      let options = NativeRowMediaZoomSupport.makeVideoZoomOptions(
        zoomedViewProvider: { [weak host] in host?.view },
        mediaSizeProvider: { [weak player] in
          if let presentationSize = player?.currentItem?.presentationSize,
             presentationSize.width > 0, presentationSize.height > 0 {
            return presentationSize
          }
          return fallbackVideoSize
        }
      )
      host.preferredTransition = .zoom(options: options) { _ in
        zoomSource.sourceView(forIndex: 0)
      }
    } else {
      host.modalTransitionStyle = .crossDissolve
    }

    activeViewerController = host
    presenter.present(host, animated: animated)
    return true
  }
}
#endif
