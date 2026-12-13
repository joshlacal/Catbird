#if os(iOS)
  import AVFoundation
  import Nuke
  import Observation
  import OSLog
  import Petrel
  import SwiftUI
  import UIKit

  private let mediaZoomCoordinatorLogger = Logger(subsystem: "blue.catbird", category: "MediaZoomCoordinator")

  // MARK: - Model & Image Loader

  public struct MediaViewerItem: Identifiable, Hashable, Sendable {
    /// Unique per feed-item instance + media index (e.g. `"\(postURI)#\(index)"`)
    /// so reposts of the same image on screen don't collide in the source registry.
    public let id: String
    public let fullURL: URL
    public let thumbnailURL: URL?
    /// Populate from `AppBskyEmbedImages.ViewImage.aspectRatio` when available
    /// so `alignmentRectProvider` has exact geometry before full-res finishes decoding.
    public let aspectRatio: CGSize?
    public let altText: String?

    public init(
      id: String,
      fullURL: URL,
      thumbnailURL: URL? = nil,
      aspectRatio: CGSize? = nil,
      altText: String? = nil
    ) {
      self.id = id
      self.fullURL = fullURL
      self.thumbnailURL = thumbnailURL
      self.aspectRatio = aspectRatio
      self.altText = altText
    }

    static func makeItems(
      from images: [AppBskyEmbedImages.ViewImage],
      scopeID: String
    ) -> [MediaViewerItem] {
      images.enumerated().map { index, image in
        let thumbURL = URL(string: image.thumb.uriString())
        let fullURL = URL(string: image.fullsize.uriString()) ?? thumbURL ?? URL(string: "about:blank")!
        let aspect: CGSize? = image.aspectRatio.flatMap { ratio in
          guard ratio.width > 0, ratio.height > 0 else { return nil }
          return CGSize(width: CGFloat(ratio.width), height: CGFloat(ratio.height))
        }
        let trimmedAlt = image.alt.trimmingCharacters(in: .whitespacesAndNewlines)
        return MediaViewerItem(
          id: itemID(scopeID: scopeID, index: index),
          fullURL: fullURL,
          thumbnailURL: thumbURL,
          aspectRatio: aspect,
          altText: trimmedAlt.isEmpty ? nil : trimmedAlt
        )
      }
    }

    static func itemID(scopeID: String, index: Int) -> String {
      "\(scopeID)#\(index)"
    }
  }

  @MainActor
  public struct MediaImageLoader {
    public var cachedImage: @MainActor (URL) -> UIImage?
    public var loadImage: @MainActor (URL) async throws -> UIImage

    public init(
      cachedImage: @escaping @MainActor (URL) -> UIImage?,
      loadImage: @escaping @MainActor (URL) async throws -> UIImage
    ) {
      self.cachedImage = cachedImage
      self.loadImage = loadImage
    }

    /// Nuke-backed loader wired to Catbird's `ImageLoadingManager.shared.pipeline` so the
    /// full-screen viewer hits the exact same warm memory cache on frame 0 without re-decoding.
    public static let catbird = MediaImageLoader(
      cachedImage: { url in
        let pipeline = ImageLoadingManager.shared.pipeline
        if let direct = ImageLoadingManager.cachedImage(for: ImageRequest(url: url)) {
          return direct
        }
        let probeSizes: [CGFloat] = [400, 300, 200, 600, 800]
        for side in probeSizes {
          let target = CGSize(width: side, height: side)
          let thumbReq = ImageLoadingManager.thumbnailRequest(for: url, targetSize: target)
          if let hit = pipeline.cache[thumbReq]?.image {
            return hit
          }
          let resizeReq = ImageLoadingManager.imageRequest(for: url, targetSize: target)
          if let hit = pipeline.cache[resizeReq]?.image {
            return hit
          }
        }
        return nil
      },
      loadImage: { url in
        try await ImageLoadingManager.shared.pipeline.image(for: url)
      }
    )

    /// Default loader for Catbird (backed by `ImageLoadingManager.shared.pipeline`).
    public static let shared: MediaImageLoader = .catbird

    /// Standalone `URLSession` + `NSCache` loader for isolated tests or previews without Nuke.
    public static func makeURLSessionLoader() -> MediaImageLoader {
      let cache = NSCache<NSURL, UIImage>()
      cache.totalCostLimit = 128 * 1024 * 1024

      return MediaImageLoader(
        cachedImage: { url in cache.object(forKey: url as NSURL) },
        loadImage: { url in
          if let hit = cache.object(forKey: url as NSURL) { return hit }
          let (data, _) = try await URLSession.shared.data(from: url)
          guard let rawImage = UIImage(data: data) else {
            throw URLError(.cannotDecodeContentData)
          }
          let decoded = await rawImage.byPreparingForDisplay() ?? rawImage
          let cost = Int(decoded.size.width * decoded.size.height * decoded.scale * decoded.scale * 4)
          cache.setObject(decoded, forKey: url as NSURL, cost: cost)
          return decoded
        }
      )
    }
  }

  // MARK: - Source Clip Shape

  enum MediaZoomSourceClipShape: Equatable, Sendable {
    case radius(Radius)
    case square
    case capsule
  }

  // MARK: - Zoom Transition Coordinator

  @Observable
  @MainActor
  public final class MediaZoomCoordinator {
    /// Fallback coordinator for isolated previews and views rendered outside `applyAppStateEnvironment`.
    public static let shared = MediaZoomCoordinator(imageLoader: .catbird)

    @ObservationIgnored
    private var sourceViews: [String: WeakViewBox] = [:]

    @ObservationIgnored
    public var imageLoader: MediaImageLoader

    @ObservationIgnored
    private(set) weak var activeViewerController: MediaPagerViewController?

    public init(imageLoader: MediaImageLoader = .shared) {
      self.imageLoader = imageLoader
    }

    public func registerSourceView(_ view: UIView, for id: String) {
      sourceViews[id] = WeakViewBox(view)
    }

    public func unregisterSourceView(_ view: UIView, for id: String) {
      if sourceViews[id]?.value === view {
        sourceViews.removeValue(forKey: id)
      }
    }

    /// Presents the full-screen media pager using iOS 18+ native zoom transition.
    public func present(
      items: [MediaViewerItem],
      initialIndex: Int = 0,
      from explicitPresenter: UIViewController? = nil
    ) {
      presentViewer(items: items, initialIndex: initialIndex, from: explicitPresenter)
    }

    /// Dismisses the active viewer if it is currently showing `mediaID` (or unconditionally when `nil`).
    func dismissIfPresenting(mediaID: String? = nil, animated: Bool = true) {
      guard let viewer = activeViewerController, !viewer.isBeingDismissed else { return }
      if let mediaID, !viewer.containsMediaID(mediaID) { return }
      viewer.dismiss(animated: animated)
    }

    /// Full-featured internal presenter shared by SwiftUI embeds (`ViewImageGridView`,
    /// `GalleryEmbedView`, `ProfileHeader`) and pure UIKit native feed rows (`NativeRowMediaZoomPresenter`).
    @discardableResult
    func presentViewer(
      items: [MediaViewerItem],
      initialIndex: Int = 0,
      from explicitPresenter: UIViewController? = nil,
      placeholderImages: [String: UIImage] = [:],
      sourceViewResolver: (@MainActor (_ itemID: String, _ index: Int) -> UIView?)? = nil,
      fontManager: FontManager = .environmentDefault,
      theme: CatbirdThemeColors? = nil,
      reduceMotion: Bool? = nil,
      animated: Bool = true,
      onDidDismiss: (@MainActor () -> Void)? = nil
    ) -> MediaPagerViewController? {
      guard !items.isEmpty, activeViewerController == nil else { return nil }
      let effectiveReduceMotion = reduceMotion ?? CatbirdUIMotion.isReduceMotionEnabled

      let safeIndex = min(max(0, initialIndex), items.count - 1)
      let resolveLiveSource: @MainActor (_ itemID: String, _ index: Int) -> UIView? = { [weak self] itemID, index in
        let candidate = sourceViewResolver?(itemID, index) ?? self?.sourceViews[itemID]?.value
        return Self.validatedVisibleSourceView(candidate)
      }

      let initialSourceView = resolveLiveSource(items[safeIndex].id, safeIndex)
      let presenter =
        explicitPresenter
        ?? Self.topmostPresenter(from: initialSourceView?.window)
        ?? Self.topmostPresenter()

      guard let presenter,
        presenter.viewIfLoaded?.window != nil,
        presenter.presentedViewController == nil,
        !(presenter is MediaPagerViewController)
      else {
        mediaZoomCoordinatorLogger.warning(
          "presentViewer aborted: presenter=\(String(describing: presenter), privacy: .public) presented=\(String(describing: presenter?.presentedViewController), privacy: .public)"
        )
        return nil
      }

      let resolvedTheme = theme ?? Self.defaultDarkViewerTheme()
      let viewer = MediaPagerViewController(
        items: items,
        initialIndex: safeIndex,
        imageLoader: imageLoader,
        placeholderImages: placeholderImages,
        fontManager: fontManager,
        theme: resolvedTheme,
        onDidDismiss: { [weak self] in
          self?.activeViewerController = nil
          onDidDismiss?()
        }
      )

      configureTransition(
        on: viewer,
        theme: resolvedTheme,
        useZoom: !effectiveReduceMotion && initialSourceView != nil,
        resolveLiveSource: resolveLiveSource
      )
      activeViewerController = viewer
      presenter.present(viewer, animated: animated)
      return viewer
    }

    private func configureTransition(
      on viewer: MediaPagerViewController,
      theme: CatbirdThemeColors,
      useZoom: Bool,
      resolveLiveSource: @escaping @MainActor (_ itemID: String, _ index: Int) -> UIView?
    ) {
      viewer.modalPresentationStyle = .fullScreen
      viewer.overrideUserInterfaceStyle = .dark

      if useZoom {
        let dimmingColor = UIColor(theme.surface(.canvas))
        let options = MediaPagerViewController.makeZoomOptions(for: viewer, dimmingColor: dimmingColor)
        // Evaluated dynamically on BOTH present and dismiss so paging 1 -> 3 zooms back into cell 3.
        viewer.preferredTransition = .zoom(options: options) { [weak viewer] _ in
          guard let viewer, let activeID = viewer.currentMediaID else { return nil }
          return resolveLiveSource(activeID, viewer.currentIndex)
        }
      } else {
        viewer.modalTransitionStyle = .crossDissolve
      }
    }

    /// Validates that `view` is attached to a window, non-empty, unhidden across its ancestor chain,
    /// and intersects the window bounds so recycled or offscreen cells gracefully center-fade.
    static func validatedVisibleSourceView(_ view: UIView?) -> UIView? {
      guard let view, let window = view.window, view.bounds.width > 0, view.bounds.height > 0 else {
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

    static func defaultDarkViewerTheme(accent: AccentColorOption = .catbird) -> CatbirdThemeColors {
      CatbirdThemeColors(
        colorScheme: .dark,
        darkThemeMode: .black,
        accentOption: accent,
        isHighContrast: UIAccessibility.isDarkerSystemColorsEnabled
      )
    }

    private static func topmostPresenter(from window: UIWindow?) -> UIViewController? {
      guard let window else { return nil }
      var top = window.rootViewController
      while let presented = top?.presentedViewController, !presented.isBeingDismissed {
        top = presented
      }
      return top
    }

    private static func topmostPresenter() -> UIViewController? {
      let scenes = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .filter { $0.activationState == .foregroundActive }
      let keyWindow = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.flatMap(\.windows).first
      return topmostPresenter(from: keyWindow)
    }
  }

  private struct WeakViewBox {
    weak var value: UIView?
    init(_ value: UIView) { self.value = value }
  }
#endif
