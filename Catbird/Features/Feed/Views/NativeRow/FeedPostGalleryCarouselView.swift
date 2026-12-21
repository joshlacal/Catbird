#if os(iOS)
import Nuke
import Petrel
import UIKit

// MARK: - Feed Post Gallery Carousel View

/// Pure UIKit horizontal carousel for 5+ photo `app.bsky.embed.gallery#view` embeds in native feed
/// rows (`GalleryEmbedView.swift` renders 1–4 items as `FeedPostImageGridView` and 5+ items as a
/// fixed-height horizontal scroll strip of aspect-clamped tiles).
///
/// Pools `GalleryTileView` items lazily, paints Nuke memory-cached thumbnails synchronously on
/// frame 0 with the exact `GalleryEmbedView` cache key, cancels stale async loads on reuse, and
/// routes tile taps to `EnhancedImageViewer` via `onSelectImage`.
@MainActor
final class FeedPostGalleryCarouselView: UIView, UIScrollViewDelegate {
  nonisolated static let itemSpacing: CGFloat = Space.sm
  nonisolated static let minItemAspectRatio: CGFloat = 2.0 / 3.0
  nonisolated static let maxItemAspectRatio: CGFloat = 3.0 / 2.0
  nonisolated static let compactCarouselHeight: CGFloat = 200
  nonisolated static let regularCarouselHeight: CGFloat = 300
  /// Number of leading tiles always loaded on frame 0 (matching `appendGalleryCarouselRequests`).
  private static let eagerLoadCount = 4

  nonisolated static func itemWidth(for image: AppBskyEmbedImages.ViewImage, height: CGFloat) -> CGFloat {
    let rawRatio: CGFloat
    if let ar = image.aspectRatio, ar.height > 0, ar.width > 0 {
      rawRatio = CGFloat(ar.width) / CGFloat(ar.height)
    } else {
      rawRatio = 1.0
    }
    let clamped = min(max(rawRatio, minItemAspectRatio), maxItemAspectRatio)
    return max(1, height * clamped)
  }

  private let scrollView = UIScrollView()
  private var tiles: [GalleryTileView] = []
  private var currentImages: [AppBskyEmbedImages.ViewImage] = []
  private var activeCount = 0
  private var loadedTileCount = 0
  private var accessibilityElementCount = -1
  private var lastGalleryIdentity: String?
  private var cornerRadius: Radius = .md

  var onSelectImage: ((Int) -> Void)?

  var visibleTileCountForTesting: Int { activeCount }
  func tileViewForTesting(at index: Int) -> UIView? {
    guard tiles.indices.contains(index) else { return nil }
    return tiles[index]
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = true
    scrollView.delegate = self
    scrollView.showsHorizontalScrollIndicator = false
    scrollView.showsVerticalScrollIndicator = false
    scrollView.alwaysBounceHorizontal = true
    scrollView.alwaysBounceVertical = false
    scrollView.clipsToBounds = true
    addSubview(scrollView)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func setCornerRadius(_ radius: Radius) {
    guard cornerRadius != radius else { return }
    cornerRadius = radius
    for tile in tiles {
      tile.setCornerRadius(radius)
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    if scrollView.frame != bounds {
      scrollView.frame = bounds
      loadVisibleTilesIfNeeded()
    }
  }

    /// The caller's pre-parsed thumbnail URL for `index`, or `nil` when the caller supplied none for it.
    private static func preParsedThumbURL(in thumbURLs: [URL?]?, at index: Int) -> URL?? {
      guard let thumbURLs, index < thumbURLs.count else { return nil }
      return thumbURLs[index]
    }

    /// Identity of the gallery's contents, keyed on the pre-parsed thumbnails when there is one per image.
    private static func galleryIdentity(
      images: [AppBskyEmbedImages.ViewImage],
      thumbURLs: [URL?]?
    ) -> String {
      let count = images.count
      if let thumbURLs, thumbURLs.count == count, count > 0 {
        let first = thumbURLs[0]?.absoluteString ?? ""
        let last = thumbURLs[count - 1]?.absoluteString ?? ""
        return "\(count)|\(first)|\(last)"
      }
      let first = images.first?.thumb.uriString() ?? ""
      let last = images.last?.thumb.uriString() ?? ""
      return "\(count)|\(first)|\(last)"
    }

    func configure(
      images: [AppBskyEmbedImages.ViewImage],
      thumbURLs: [URL?]? = nil,
      height: CGFloat,
      typography: FeedRowTypography,
      colors: NativeFeedRowCardColors
    ) {
    currentImages = images
    let safeHeight = max(1, height)
    let count = images.count
    activeCount = 0
    loadedTileCount = 0
      let identity = Self.galleryIdentity(images: images, thumbURLs: thumbURLs)
    if lastGalleryIdentity != identity {
      lastGalleryIdentity = identity
      if scrollView.contentOffset != .zero {
        scrollView.setContentOffset(.zero, animated: false)
      }
    }

    ensureTiles(count: count)

    let viewportWidth = bounds.width > 0 ? bounds.width : 400
    let preloadMinX = scrollView.contentOffset.x - viewportWidth * 0.5
    let preloadMaxX = scrollView.contentOffset.x + viewportWidth * 1.5

    var cursorX: CGFloat = 0
    for index in 0..<tiles.count {
      let tile = tiles[index]
      if index < count {
        let image = images[index]
        let width = Self.itemWidth(for: image, height: safeHeight)
        let targetFrame = CGRect(x: cursorX, y: 0, width: width, height: safeHeight)
        if tile.frame != targetFrame {
          tile.frame = targetFrame
        }
        if tile.isHidden { tile.isHidden = false }
        let loadImmediately =
          index < Self.eagerLoadCount
          || (targetFrame.maxX >= preloadMinX && targetFrame.minX <= preloadMaxX)
        tile.configure(
          image: image,
            preParsedThumbURL: Self.preParsedThumbURL(in: thumbURLs, at: index),
          index: index,
          totalCount: count,
          targetSize: targetFrame.size,
          counterFont: typography.altBadgeRegular,
          colors: colors,
          loadImmediately: loadImmediately
        )
        if loadImmediately {
          loadedTileCount += 1
        }
        cursorX += width + Self.itemSpacing
      } else if !tile.isHidden {
        tile.prepareForReuse(clearImage: true)
        tile.isHidden = true
      }
    }

    let contentWidth = max(0, cursorX - (count > 0 ? Self.itemSpacing : 0))
    let targetContentSize = CGSize(width: contentWidth, height: safeHeight)
    if scrollView.contentSize != targetContentSize {
      scrollView.contentSize = targetContentSize
    }
    activeCount = count
    if accessibilityElementCount != count || accessibilityElements == nil {
      accessibilityElementCount = count
      accessibilityElements = count > 0 ? Array(tiles[0..<count]) : []
    }
  }

  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    loadVisibleTilesIfNeeded()
  }

  private func loadVisibleTilesIfNeeded() {
    guard activeCount > 0, loadedTileCount < activeCount else { return }
    let viewportWidth = scrollView.bounds.width > 0 ? scrollView.bounds.width : bounds.width
    guard viewportWidth > 0 else { return }
    let preloadMinX = scrollView.contentOffset.x - viewportWidth * 0.5
    let preloadMaxX = scrollView.contentOffset.x + viewportWidth * 1.5
    for index in 0..<min(activeCount, tiles.count) {
      let tile = tiles[index]
      guard !tile.hasRequestedImage else { continue }
      let frame = tile.frame
      if frame.maxX >= preloadMinX && frame.minX <= preloadMaxX {
        tile.loadImageIfNeeded()
        loadedTileCount += 1
      }
    }
  }

  func prepareForReuse() {
    let previousCount = activeCount
    onSelectImage = nil
    currentImages = []
    lastGalleryIdentity = nil
    activeCount = 0
    loadedTileCount = 0
    if scrollView.contentOffset != .zero {
      scrollView.setContentOffset(.zero, animated: false)
    }
    for index in 0..<min(previousCount, tiles.count) {
      let tile = tiles[index]
      tile.prepareForReuse(clearImage: false)
      if !tile.isHidden { tile.isHidden = true }
    }
  }

  func clearImages() {
    for tile in tiles {
      tile.prepareForReuse(clearImage: true)
    }
  }

  /// Resolves the live tile backing gallery image `index` for a UIKit zoom transition. If the
  /// viewer paged to a tile outside the horizontal viewport, scrolls it into view and triggers its
  /// thumbnail load so dismissal lands cleanly on a visible tile.
  func zoomSourceView(forIndex index: Int, expectedImageIDs: [String]) -> UIView? {
    guard !isHidden, window != nil,
          currentImages.count == expectedImageIDs.count,
          tiles.indices.contains(index),
          index < activeCount else {
      return nil
    }
    for i in 0..<expectedImageIDs.count where currentImages[i].id != expectedImageIDs[i] {
      return nil
    }
    let tile = tiles[index]
    guard !tile.isHidden else { return nil }
    let visibleRect = CGRect(origin: scrollView.contentOffset, size: scrollView.bounds.size)
    if !visibleRect.intersects(tile.frame), scrollView.bounds.width > 0 {
      scrollView.scrollRectToVisible(tile.frame, animated: false)
    }
    tile.loadImageIfNeeded()
    return tile
  }

  func makeZoomSource(for images: [AppBskyEmbedImages.ViewImage]) -> NativeRowMediaZoomSource {
    let expectedIDs = images.map(\.id)
    return NativeRowMediaZoomSource { [weak self] index in
      self?.zoomSourceView(forIndex: index, expectedImageIDs: expectedIDs)
    }
  }

  func displayedImagesByID() -> [String: UIImage] {
    var result: [String: UIImage] = [:]
    let count = min(activeCount, min(currentImages.count, tiles.count))
    for index in 0..<count {
      if let image = tiles[index].displayedImage {
        result[currentImages[index].id] = image
      }
    }
    return result
  }

  private func ensureTiles(count: Int) {
    while tiles.count < count {
      let index = tiles.count
      let tile = GalleryTileView(cornerRadius: cornerRadius)
      tile.isHidden = true
      tile.onTapTile = { [weak self] in self?.onSelectImage?(index) }
      scrollView.addSubview(tile)
      tiles.append(tile)
    }
  }

  // MARK: - Pooled Carousel Tile

  @MainActor
  private final class GalleryTileView: UIView {
    private let imageView = UIImageView()
    private let counterLabel = UILabel()
    private var errorGlyph: UIImageView?
    private var task: ImageTask?
    private var requestToken = 0
    private var pendingThumbURL: URL?
    private var pendingTargetSize: CGSize = .zero
    private var errorTintColor: UIColor = .secondaryLabel
    private(set) var hasRequestedImage = false
    private var lastCounterFont: UIFont?
    private var lastCounterText: String?
    private var lastLaidOutBounds: CGSize = .zero
    private var needsCounterLayout = false
    private var tileIndex = 0
    private var tileTotalCount = 0
    private var altText = ""
    private var isConfigured = false

    var onTapTile: (() -> Void)?
    var displayedImage: UIImage? { imageView.image }

    override var accessibilityLabel: String? {
      get {
        guard isConfigured else { return nil }
        if !altText.isEmpty { return altText }
        return String(
          localized: "Image \(tileIndex + 1) of \(tileTotalCount)",
          comment: "Fallback accessibility label for a gallery image without alt text — first variable is current image number, second is total images"
        )
      }
      set { super.accessibilityLabel = newValue }
    }

    init(cornerRadius: Radius) {
      super.init(frame: .zero)
      clipsToBounds = true
      applyCatbirdCornerRadius(cornerRadius)

      imageView.contentMode = .scaleAspectFill
      imageView.clipsToBounds = true
      addSubview(imageView)

      counterLabel.textAlignment = .center
      counterLabel.clipsToBounds = true
      counterLabel.isUserInteractionEnabled = false
      counterLabel.isAccessibilityElement = false
      addSubview(counterLabel)

      let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
      addGestureRecognizer(tap)

      isAccessibilityElement = true
      accessibilityTraits = [.image, .button]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func setCornerRadius(_ radius: Radius) {
      applyCatbirdCornerRadius(radius)
    }

      func configure(
        image: AppBskyEmbedImages.ViewImage,
        preParsedThumbURL: URL?? = nil,
        index: Int,
        totalCount: Int,
        targetSize: CGSize,
        counterFont: UIFont,
        colors: NativeFeedRowCardColors,
        loadImmediately: Bool
      ) {
      if backgroundColor !== colors.mediaPlaceholder {
        backgroundColor = colors.mediaPlaceholder
      }
      errorTintColor = colors.metadata
      if let errorGlyph, errorGlyph.tintColor !== colors.metadata {
        errorGlyph.tintColor = colors.metadata
      }

      tileIndex = index
      tileTotalCount = totalCount
      altText = image.alt
      isConfigured = true

      let counterText = "\(index + 1)/\(totalCount)"
      if lastCounterText != counterText {
        lastCounterText = counterText
        counterLabel.text = counterText
        needsCounterLayout = true
      }
      if lastCounterFont !== counterFont {
        lastCounterFont = counterFont
        counterLabel.font = counterFont
        needsCounterLayout = true
      }
      if counterLabel.textColor !== colors.mediaBadgeForeground {
        counterLabel.textColor = colors.mediaBadgeForeground
      }
      if counterLabel.backgroundColor !== colors.mediaBadgeBackground {
        counterLabel.backgroundColor = colors.mediaBadgeBackground
      }
      if counterLabel.isHidden {
        counterLabel.isHidden = false
        needsCounterLayout = true
      }

      if let task {
        task.cancel()
        self.task = nil
      }
      requestToken &+= 1
      hasRequestedImage = false
      if let errorGlyph, !errorGlyph.isHidden { errorGlyph.isHidden = true }

        pendingThumbURL = preParsedThumbURL ?? URL(string: image.thumb.uriString())
      pendingTargetSize = targetSize

      if loadImmediately {
        loadImageIfNeeded()
      } else if imageView.image != nil {
        imageView.image = nil
      }
      if needsCounterLayout || bounds.size != lastLaidOutBounds { setNeedsLayout() }
    }

    func loadImageIfNeeded() {
      guard !hasRequestedImage else { return }
      hasRequestedImage = true

      guard let thumbURL = pendingThumbURL,
            pendingTargetSize.width > 0, pendingTargetSize.height > 0 else {
        if imageView.image != nil { imageView.image = nil }
        return
      }

      let safeSize = CGSize(
        width: max(1, pendingTargetSize.width),
        height: max(1, pendingTargetSize.height)
      )
      let request = ImageLoadingManager.thumbnailRequest(for: thumbURL, targetSize: safeSize)
      if let cached = ImageLoadingManager.cachedImage(for: request) {
        if imageView.image !== cached { imageView.image = cached }
        return
      }

      let token = requestToken
      let tintColor = errorTintColor
      if imageView.image != nil { imageView.image = nil }
      task = ImageLoadingManager.shared.pipeline.loadImage(with: request) { [weak self] result in
        guard let self, self.requestToken == token else { return }
        switch result {
        case .success(let response):
          self.imageView.image = response.image
          if let errorGlyph = self.errorGlyph, !errorGlyph.isHidden { errorGlyph.isHidden = true }
        case .failure:
          self.imageView.image = nil
          let glyph = self.ensureErrorGlyph(tintColor: tintColor)
          if glyph.isHidden {
            glyph.isHidden = false
            self.setNeedsLayout()
          }
        }
      }
    }

    func prepareForReuse(clearImage: Bool = false) {
      if let task {
        task.cancel()
        self.task = nil
      }
      requestToken &+= 1
      pendingThumbURL = nil
      pendingTargetSize = .zero
      hasRequestedImage = false
      if clearImage, imageView.image != nil { imageView.image = nil }
      if let errorGlyph, !errorGlyph.isHidden { errorGlyph.isHidden = true }
      isConfigured = false
      altText = ""
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let boundsChanged = bounds.size != lastLaidOutBounds
      lastLaidOutBounds = bounds.size
      if imageView.frame != bounds {
        imageView.frame = bounds
      }
      if let errorGlyph, !errorGlyph.isHidden {
        let side = min(bounds.width, bounds.height) * 0.3
        let target = CGRect(
          x: (bounds.width - side) / 2,
          y: (bounds.height - side) / 2,
          width: side,
          height: side
        )
        if errorGlyph.frame != target { errorGlyph.frame = target }
      }
      if !counterLabel.isHidden, bounds.width > 0, bounds.height > 0, boundsChanged || needsCounterLayout {
        needsCounterLayout = false
        let intrinsic = counterLabel.intrinsicContentSize
        let w = ceil(intrinsic.width) + Space.sm * 2
        let h = ceil(intrinsic.height) + Space.hairline * 2
        let inset = Space.xs
        let target = CGRect(
          x: max(inset, bounds.width - inset - w),
          y: inset,
          width: w,
          height: h
        )
        if counterLabel.frame != target {
          counterLabel.frame = target
          counterLabel.applyCatbirdCapsuleRadius()
        }
      }
    }

    private func ensureErrorGlyph(tintColor: UIColor) -> UIImageView {
      if let errorGlyph { return errorGlyph }
      let glyph = UIImageView(image: UIImage(systemName: "photo"))
      glyph.contentMode = .scaleAspectFit
      glyph.tintColor = tintColor
      glyph.isHidden = true
      glyph.isAccessibilityElement = false
      addSubview(glyph)
      errorGlyph = glyph
      return glyph
    }

    @objc private func handleTap() {
      onTapTile?()
    }

    override func accessibilityActivate() -> Bool {
      guard let onTapTile else { return false }
      onTapTile()
      return true
    }
  }
}
#endif
