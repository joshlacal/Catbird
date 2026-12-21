#if os(iOS)
import Nuke
import Petrel
import UIKit

// MARK: - Feed Post Image Grid View

/// Pure UIKit 1–4 image grid for native feed rows and quoted posts.
/// Pools 4 `UIImageView` slots, hits Nuke's in-memory decoded bitmap cache synchronously on
/// frame 0 using `ImageLoadingManager.thumbnailRequest(for:targetSize:)`, cancels stale async
/// loads in `prepareForReuse()`, renders `ALT` badge pills, and exposes VoiceOver traits/labels
/// matching `ViewImageGridView`.
final class FeedPostImageGridView: UIView {
  private static let maxSlots = 4
  /// Slots are allocated lazily up to the largest image count this cell actually displays so
  /// 1-image posts carry 1 slot (2–3 views) instead of 4 slots (16 views) during cell reuse.
  private var slots: [ImageSlotView] = []
  private var activeCount = 0
  private var accessibilityElementCount = -1
  private var currentImages: [AppBskyEmbedImages.ViewImage] = []
  private var currentLayout: FeedRowEmbedLayout.ImagesLayout?

  var onSelectImage: ((Int) -> Void)?
  var onShowAltText: ((String) -> Void)?

  var visibleSlotCountForTesting: Int { activeCount }
  func slotImageForTesting(at index: Int) -> UIImage? {
    guard slots.indices.contains(index) else { return nil }
    return slots[index].displayedImage
  }
  func slotViewForTesting(at index: Int) -> UIView? {
    guard slots.indices.contains(index) else { return nil }
    return slots[index]
  }
  func isAltBadgeVisibleForTesting(at index: Int) -> Bool {
    guard slots.indices.contains(index) else { return false }
    return slots[index].isAltBadgeVisible
  }
  func altButtonForTesting(at index: Int) -> UIButton? {
    guard slots.indices.contains(index) else { return nil }
    return slots[index].altButtonForTesting
  }
  func altButtonHitRectForTesting(at index: Int) -> CGRect? {
    guard slots.indices.contains(index) else { return nil }
    return slots[index].altButtonHitRect
  }

  /// Updates the outer grid container's continuous corner radius (`.md` standalone, `.sm` when
  /// nested inside a `Radius.lg` quote card with `Space.sm` padding). Inner image slots remain
  /// square (`0pt`) so the outer `.continuous` clip owns all 4 exterior corners cleanly.
  func setCornerRadius(_ radius: Radius) {
    applyCatbirdCornerRadius(radius)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = true
    applyCatbirdCornerRadius(.md)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  private func ensureSlots(count: Int) {
    while slots.count < count {
      let index = slots.count
      let slot = ImageSlotView(index: index)
      slot.isHidden = true
      slot.onTapImage = { [weak self] in self?.onSelectImage?(index) }
      slot.onTapAlt = { [weak self] in
        guard let self, self.currentImages.indices.contains(index) else { return }
        let alt = self.currentImages[index].alt
        if !alt.isEmpty { self.onShowAltText?(alt) }
      }
      addSubview(slot)
      slots.append(slot)
    }
  }

    /// The caller's pre-parsed thumbnail URL for `index`, or `nil` when the caller supplied none for it.
    private static func preParsedThumbURL(in thumbURLs: [URL?]?, at index: Int) -> URL?? {
      guard let thumbURLs, index < thumbURLs.count else { return nil }
      return thumbURLs[index]
    }

    func configure(
      images: [AppBskyEmbedImages.ViewImage],
      thumbURLs: [URL?]? = nil,
      layout: FeedRowEmbedLayout.ImagesLayout,
      typography: FeedRowTypography,
      colors: NativeFeedRowCardColors,
      largerAltTextBadges: Bool
    ) {
    currentImages = images
    currentLayout = layout
    let count = min(images.count, min(layout.slotFrames.count, Self.maxSlots))
    ensureSlots(count: count)
    activeCount = count
    let altFont = largerAltTextBadges ? typography.altBadgeLarge : typography.altBadgeRegular
    let altInset: CGFloat = count == 1 ? Space.sm : Space.xs

    for index in 0..<slots.count {
      let slot = slots[index]
      if index < count {
        let image = images[index]
        let slotFrame = layout.slotFrames[index]
        if slot.frame != slotFrame {
          slot.frame = slotFrame
        }
        if slot.isHidden { slot.isHidden = false }
        slot.configure(
          image: image,
            preParsedThumbURL: Self.preParsedThumbURL(in: thumbURLs, at: index),
          index: index,
          totalCount: count,
          targetSize: slotFrame.size,
          altFont: altFont,
          largerAltBadge: largerAltTextBadges,
          altInset: altInset,
          colors: colors
        )
      } else {
        if !slot.isHidden {
          slot.prepareForReuse(clearImage: true)
          slot.isHidden = true
        }
      }
    }
    if accessibilityElementCount != count || accessibilityElements == nil {
      accessibilityElementCount = count
      accessibilityElements = count > 0 ? Array(slots[0..<count]) : []
    }
  }

  func prepareForReuse() {
    let previousCount = activeCount
    onSelectImage = nil
    onShowAltText = nil
    currentImages = []
    currentLayout = nil
    activeCount = 0
    for index in 0..<min(previousCount, slots.count) {
      let slot = slots[index]
      slot.prepareForReuse(clearImage: false)
      if !slot.isHidden { slot.isHidden = true }
    }
  }

  /// Releases decoded image references for an unconfigured reused cell (`clearContent()`).
  func clearImages() {
    for slot in slots {
      slot.prepareForReuse(clearImage: true)
    }
  }

  /// Resolves the live view backing image `index` for a UIKit zoom transition, verifying that this
  /// grid still displays the same images (immune to cell recycling while preserving in-place
  /// reconfigures of the same post).
  func zoomSourceView(forIndex index: Int, expectedImageIDs: [String]) -> UIView? {
    guard !isHidden, window != nil,
          currentImages.count == expectedImageIDs.count,
          slots.indices.contains(index),
          index < activeCount else {
      return nil
    }
    for i in 0..<expectedImageIDs.count where currentImages[i].id != expectedImageIDs[i] {
      return nil
    }
    let slot = slots[index]
    guard !slot.isHidden else { return nil }
    // For single-image posts, returning `self` gives UIKit the exact continuous outer corner
    // radius clipped on the grid container. Multi-image grids zoom from each individual slot.
    return activeCount == 1 ? self : slot
  }

  /// Creates a tap-time zoom source capturing a weak reference to this grid and the current image
  /// identities so presentation and dismissal always resolve the active image's live view.
  func makeZoomSource(for images: [AppBskyEmbedImages.ViewImage]) -> NativeRowMediaZoomSource {
    let expectedIDs = images.map(\.id)
    return NativeRowMediaZoomSource { [weak self] index in
      self?.zoomSourceView(forIndex: index, expectedImageIDs: expectedIDs)
    }
  }

  /// Returns currently decoded thumbnails keyed by image ID for zero-flash frame-0 zoom-in.
  func displayedImagesByID() -> [String: UIImage] {
    var result: [String: UIImage] = [:]
    let count = min(activeCount, min(currentImages.count, slots.count))
    for index in 0..<count {
      if let image = slots[index].displayedImage {
        result[currentImages[index].id] = image
      }
    }
    return result
  }

  // MARK: - Pooled Image Slot

  private final class ImageSlotView: UIView {
    private struct AltTitleSizeKey: Hashable {
      let title: String
      let fontName: String
      let pointSizeBits: UInt64
    }

    @MainActor private static var altTitleSizeCache: [AltTitleSizeKey: CGSize] = [:]

    private let index: Int
    private let imageView = UIImageView()
    private var errorGlyph: UIImageView?
    private var altButton: UIButton?
    private var task: ImageTask?
    private var requestToken = 0
    private var altInset: CGFloat = Space.xs
    private var largerAltBadge = false
    private var lastAltFont: UIFont?
    private var lastAltTitleColor: UIColor?
    private var lastErrorTintColor: UIColor = .secondaryLabel
    private var lastLaidOutBounds: CGSize = .zero
    private var needsBadgeLayout = false
    private var slotIndex = 0
    private var slotTotalCount = 0
    private var trimmedAltText: String?
    private var isConfigured = false
    private var cachedAltActions: [UIAccessibilityCustomAction]?

    var onTapImage: (() -> Void)?
    var onTapAlt: (() -> Void)?

    var displayedImage: UIImage? { imageView.image }
    var isAltBadgeVisible: Bool { altButton?.isHidden == false }
    var altButtonForTesting: UIButton { ensureAltButton() }

    override var accessibilityLabel: String? {
      get {
        guard isConfigured else { return nil }
        if let trimmedAltText, !trimmedAltText.isEmpty {
          return trimmedAltText
        }
        return String(
          localized: "Image \(slotIndex + 1) of \(slotTotalCount)",
          comment: "Fallback accessibility label for an image without alt text"
        )
      }
      set { super.accessibilityLabel = newValue }
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
      get {
        guard isConfigured, let trimmedAltText, !trimmedAltText.isEmpty else { return nil }
        if let cachedAltActions { return cachedAltActions }
        let actions = [
          UIAccessibilityCustomAction(
            name: String(localized: "View alt text", comment: "VoiceOver custom action to view image alt text")
          ) { [weak self] _ in
            guard let onTapAlt = self?.onTapAlt else { return false }
            onTapAlt()
            return true
          }
        ]
        cachedAltActions = actions
        return actions
      }
      set { super.accessibilityCustomActions = newValue }
    }

    init(index: Int) {
      self.index = index
      super.init(frame: .zero)
      clipsToBounds = true

      imageView.contentMode = .scaleAspectFill
      imageView.clipsToBounds = true
      addSubview(imageView)

      let tap = UITapGestureRecognizer(target: self, action: #selector(imageTapped))
      addGestureRecognizer(tap)

      isAccessibilityElement = true
      accessibilityTraits = [.image, .button]
      accessibilityHint = String(
        localized: "Opens image viewer", comment: "Accessibility hint for tapping an image in a post")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func ensureErrorGlyph() -> UIImageView {
      if let errorGlyph { return errorGlyph }
      let glyph = UIImageView(image: UIImage(systemName: "photo"))
      glyph.contentMode = .scaleAspectFit
      glyph.tintColor = lastErrorTintColor
      glyph.isHidden = true
      glyph.isAccessibilityElement = false
      addSubview(glyph)
      errorGlyph = glyph
      return glyph
    }

    private func ensureAltButton() -> UIButton {
      if let altButton { return altButton }
      let button = UIButton(type: .custom)
      button.setTitle(
        String(localized: "ALT", comment: "Short badge on an image indicating an alt-text description is available"),
        for: .normal
      )
      button.isHidden = true
      button.addTarget(self, action: #selector(altTapped), for: .touchUpInside)
      button.accessibilityLabel = String(
        localized: "Alt text available", comment: "VoiceOver label for ALT badge button on an image")
      button.accessibilityHint = String(
        localized: "Double tap to view description", comment: "VoiceOver hint for ALT badge button on an image")
      addSubview(button)
      altButton = button
      return button
    }

      func configure(
        image: AppBskyEmbedImages.ViewImage,
        preParsedThumbURL: URL?? = nil,
        index: Int,
        totalCount: Int,
        targetSize: CGSize,
        altFont: UIFont,
        largerAltBadge: Bool,
        altInset: CGFloat,
        colors: NativeFeedRowCardColors
      ) {
      let altParamsChanged = self.largerAltBadge != largerAltBadge || self.altInset != altInset
      self.largerAltBadge = largerAltBadge
      self.altInset = altInset

      if backgroundColor !== colors.mediaPlaceholder {
        backgroundColor = colors.mediaPlaceholder
      }
      lastErrorTintColor = colors.metadata
      if let errorGlyph, errorGlyph.tintColor !== colors.metadata {
        errorGlyph.tintColor = colors.metadata
      }

      self.slotIndex = index
      self.slotTotalCount = totalCount
      self.isConfigured = true
      let trimmedAlt = image.alt.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmedAlt.isEmpty {
        trimmedAltText = nil
        if let altButton, !altButton.isHidden { altButton.isHidden = true }
      } else {
        trimmedAltText = trimmedAlt
        let button = ensureAltButton()
        var badgeLayoutChanged = altParamsChanged
        if lastAltFont !== altFont {
          lastAltFont = altFont
          button.titleLabel?.font = altFont
          badgeLayoutChanged = true
        }
        if lastAltTitleColor !== colors.mediaBadgeForeground {
          lastAltTitleColor = colors.mediaBadgeForeground
          button.setTitleColor(colors.mediaBadgeForeground, for: .normal)
        }
        if button.backgroundColor !== colors.mediaBadgeBackground {
          button.backgroundColor = colors.mediaBadgeBackground
        }
        if button.isHidden {
          button.isHidden = false
          badgeLayoutChanged = true
        }
        if badgeLayoutChanged {
          needsBadgeLayout = true
        }
      }

      if let task {
        task.cancel()
        self.task = nil
      }
      requestToken &+= 1
      let token = requestToken
      if let errorGlyph, !errorGlyph.isHidden { errorGlyph.isHidden = true }

        guard let thumbURL = preParsedThumbURL ?? URL(string: image.thumb.uriString()),
            targetSize.width > 0, targetSize.height > 0 else {
        if imageView.image != nil { imageView.image = nil }
        if needsBadgeLayout || bounds.size != lastLaidOutBounds { setNeedsLayout() }
        return
      }

      let safeSize = CGSize(width: max(1, targetSize.width), height: max(1, targetSize.height))
      let request = ImageLoadingManager.thumbnailRequest(for: thumbURL, targetSize: safeSize)
      if let cached = ImageLoadingManager.cachedImage(for: request) {
        if imageView.image !== cached { imageView.image = cached }
        if needsBadgeLayout || bounds.size != lastLaidOutBounds { setNeedsLayout() }
        return
      }

      if imageView.image != nil { imageView.image = nil }
      task = ImageLoadingManager.shared.pipeline.loadImage(with: request) { [weak self] result in
        guard let self, self.requestToken == token else { return }
        switch result {
        case .success(let response):
          self.imageView.image = response.image
          if let errorGlyph = self.errorGlyph, !errorGlyph.isHidden { errorGlyph.isHidden = true }
        case .failure:
          self.imageView.image = nil
          let glyph = self.ensureErrorGlyph()
          if glyph.isHidden {
            glyph.isHidden = false
            self.setNeedsLayout()
          }
        }
      }
      if needsBadgeLayout || bounds.size != lastLaidOutBounds { setNeedsLayout() }
    }

    func prepareForReuse(clearImage: Bool = false) {
      if let task {
        task.cancel()
        self.task = nil
      }
      requestToken &+= 1
      if clearImage, imageView.image != nil { imageView.image = nil }
      if let errorGlyph, !errorGlyph.isHidden { errorGlyph.isHidden = true }
      if let altButton, !altButton.isHidden { altButton.isHidden = true }
      isConfigured = false
      trimmedAltText = nil
      needsBadgeLayout = false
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
      if let altButton, !altButton.isHidden, boundsChanged || needsBadgeLayout {
        needsBadgeLayout = false
        let padH: CGFloat = largerAltBadge ? Space.sm : Space.xs
        let padV: CGFloat = largerAltBadge ? Space.xs : Space.hairline
        let minSide = AltTextBadgeMetrics.side(isLarge: largerAltBadge)
        let titleSize = cachedAltTitleSize(for: altButton)
        let w = max(minSide, ceil(titleSize.width) + padH * 2)
        let h = ceil(titleSize.height) + padV * 2
        let target = CGRect(
          x: max(altInset, bounds.width - altInset - w),
          y: max(altInset, bounds.height - altInset - h),
          width: w,
          height: h
        )
        if altButton.frame != target {
          altButton.frame = target
          altButton.applyCatbirdCapsuleRadius()
        }
      }
    }

    private func cachedAltTitleSize(for button: UIButton) -> CGSize {
      guard let font = lastAltFont ?? button.titleLabel?.font else {
        return button.titleLabel?.intrinsicContentSize ?? .zero
      }
      let title = button.currentTitle ?? ""
      let key = AltTitleSizeKey(
        title: title, fontName: font.fontName, pointSizeBits: Double(font.pointSize).bitPattern)
      if let hit = Self.altTitleSizeCache[key] {
        return hit
      }
      let measured = button.titleLabel?.intrinsicContentSize ?? .zero
      guard measured.width > 0, measured.height > 0 else { return measured }
      if Self.altTitleSizeCache.count >= 32 {
        Self.altTitleSizeCache.removeAll(keepingCapacity: true)
      }
      Self.altTitleSizeCache[key] = measured
      return measured
    }

    /// Effective hit target for the ALT button in slot coordinates, guaranteed to be at least
    /// `ControlHeight.minHitTarget` (44×44pt) and kept completely inside this slot's bounds
    /// (shifted inward from the bottom-right corner so ancestor `FeedPostImageGridView` hit
    /// testing never clips the target).
    var altButtonHitRect: CGRect {
      guard let altButton else { return .zero }
      let targetW = min(bounds.width, max(altButton.frame.width, ControlHeight.minHitTarget))
      let targetH = min(bounds.height, max(altButton.frame.height, ControlHeight.minHitTarget))
      let desiredMinX = altButton.frame.midX - targetW / 2
      let desiredMinY = altButton.frame.midY - targetH / 2
      let clampedMinX = max(bounds.minX, min(desiredMinX, bounds.maxX - targetW))
      let clampedMinY = max(bounds.minY, min(desiredMinY, bounds.maxY - targetH))
      return CGRect(x: clampedMinX, y: clampedMinY, width: targetW, height: targetH)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
      guard self.point(inside: point, with: event) else { return nil }
      if let altButton, !altButton.isHidden, altButtonHitRect.contains(point) {
        return altButton
      }
      return super.hitTest(point, with: event)
    }

    @objc private func imageTapped() {
      onTapImage?()
    }

    @objc private func altTapped() {
      onTapAlt?()
    }

    override func accessibilityActivate() -> Bool {
      guard let onTapImage else { return false }
      onTapImage()
      return true
    }
  }
}
#endif
