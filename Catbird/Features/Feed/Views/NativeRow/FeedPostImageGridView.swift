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
  private let slots: [ImageSlotView]
  private var activeCount = 0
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
    self.slots = (0..<4).map { ImageSlotView(index: $0) }
    super.init(frame: frame)
    clipsToBounds = true
    applyCatbirdCornerRadius(.md)
    for (index, slot) in slots.enumerated() {
      slot.isHidden = true
      slot.onTapImage = { [weak self] in self?.onSelectImage?(index) }
      slot.onTapAlt = { [weak self] in
        guard let self, self.currentImages.indices.contains(index) else { return }
        let alt = self.currentImages[index].alt
        if !alt.isEmpty { self.onShowAltText?(alt) }
      }
      addSubview(slot)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func configure(
    images: [AppBskyEmbedImages.ViewImage],
    layout: FeedRowEmbedLayout.ImagesLayout,
    typography: FeedRowTypography,
    colors: NativeFeedRowCardColors,
    largerAltTextBadges: Bool
  ) {
    currentImages = images
    currentLayout = layout
    let count = min(images.count, min(layout.slotFrames.count, slots.count))
    activeCount = count
    let altFont = largerAltTextBadges ? typography.altBadgeLarge : typography.altBadgeRegular
    let altInset: CGFloat = count == 1 ? Space.sm : Space.xs
    var visibleElements: [UIView] = []
    visibleElements.reserveCapacity(count)

    for index in 0..<slots.count {
      let slot = slots[index]
      if index < count {
        let image = images[index]
        let slotFrame = layout.slotFrames[index]
        slot.frame = slotFrame
        if slot.isHidden { slot.isHidden = false }
        slot.configure(
          image: image,
          index: index,
          totalCount: count,
          targetSize: slotFrame.size,
          altFont: altFont,
          largerAltBadge: largerAltTextBadges,
          altInset: altInset,
          colors: colors
        )
        visibleElements.append(slot)
      } else {
        if !slot.isHidden {
          slot.isHidden = true
          slot.prepareForReuse()
        }
      }
    }
    accessibilityElements = visibleElements
  }

  func prepareForReuse() {
    onSelectImage = nil
    onShowAltText = nil
    currentImages = []
    currentLayout = nil
    activeCount = 0
    for slot in slots {
      slot.prepareForReuse()
      if !slot.isHidden { slot.isHidden = true }
    }
    accessibilityElements = nil
  }

  // MARK: - Pooled Image Slot

  private final class ImageSlotView: UIView {
    private let index: Int
    private let imageView = UIImageView()
    private let errorGlyph = UIImageView(image: UIImage(systemName: "photo"))
    private let altButton = UIButton(type: .custom)
    private var task: ImageTask?
    private var requestToken = 0
    private var altInset: CGFloat = Space.xs
    private var largerAltBadge = false
    private var slotIndex = 0
    private var slotTotalCount = 0
    private var trimmedAltText: String?
    private var isConfigured = false
    private var cachedAltActions: [UIAccessibilityCustomAction]?

    var onTapImage: (() -> Void)?
    var onTapAlt: (() -> Void)?

    var displayedImage: UIImage? { imageView.image }
    var isAltBadgeVisible: Bool { !altButton.isHidden }
    var altButtonForTesting: UIButton { altButton }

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

      errorGlyph.contentMode = .scaleAspectFit
      errorGlyph.isHidden = true
      errorGlyph.isAccessibilityElement = false
      addSubview(errorGlyph)

      altButton.setTitle(
        String(localized: "ALT", comment: "Short badge on an image indicating an alt-text description is available"),
        for: .normal
      )
      altButton.isHidden = true
      altButton.addTarget(self, action: #selector(altTapped), for: .touchUpInside)
      altButton.accessibilityLabel = String(
        localized: "Alt text available", comment: "VoiceOver label for ALT badge button on an image")
      altButton.accessibilityHint = String(
        localized: "Double tap to view description", comment: "VoiceOver hint for ALT badge button on an image")
      addSubview(altButton)

      let tap = UITapGestureRecognizer(target: self, action: #selector(imageTapped))
      addGestureRecognizer(tap)

      isAccessibilityElement = true
      accessibilityTraits = [.image, .button]
      accessibilityHint = String(
        localized: "Opens image viewer", comment: "Accessibility hint for tapping an image in a post")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(
      image: AppBskyEmbedImages.ViewImage,
      index: Int,
      totalCount: Int,
      targetSize: CGSize,
      altFont: UIFont,
      largerAltBadge: Bool,
      altInset: CGFloat,
      colors: NativeFeedRowCardColors
    ) {
      self.largerAltBadge = largerAltBadge
      self.altInset = altInset

      if backgroundColor !== colors.mediaPlaceholder {
        backgroundColor = colors.mediaPlaceholder
      }
      if errorGlyph.tintColor !== colors.metadata {
        errorGlyph.tintColor = colors.metadata
      }

      self.slotIndex = index
      self.slotTotalCount = totalCount
      self.isConfigured = true
      let trimmedAlt = image.alt.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmedAlt.isEmpty {
        trimmedAltText = nil
        if !altButton.isHidden { altButton.isHidden = true }
      } else {
        trimmedAltText = trimmedAlt
        if altButton.titleLabel?.font !== altFont {
          altButton.titleLabel?.font = altFont
        }
        altButton.setTitleColor(colors.mediaBadgeForeground, for: .normal)
        if altButton.backgroundColor !== colors.mediaBadgeBackground {
          altButton.backgroundColor = colors.mediaBadgeBackground
        }
        if altButton.isHidden { altButton.isHidden = false }
      }

      task?.cancel()
      task = nil
      requestToken &+= 1
      let token = requestToken
      if !errorGlyph.isHidden { errorGlyph.isHidden = true }

      guard let thumbURL = URL(string: image.thumb.uriString()),
            targetSize.width > 0, targetSize.height > 0 else {
        if imageView.image != nil { imageView.image = nil }
        setNeedsLayout()
        return
      }

      let safeSize = CGSize(width: max(1, targetSize.width), height: max(1, targetSize.height))
      let request = ImageLoadingManager.thumbnailRequest(for: thumbURL, targetSize: safeSize)
      if let cached = ImageLoadingManager.cachedImage(for: request) {
        if imageView.image !== cached { imageView.image = cached }
        setNeedsLayout()
        return
      }

      if imageView.image != nil { imageView.image = nil }
      task = ImageLoadingManager.shared.pipeline.loadImage(with: request) { [weak self] result in
        guard let self, self.requestToken == token else { return }
        switch result {
        case .success(let response):
          self.imageView.image = response.image
          if !self.errorGlyph.isHidden { self.errorGlyph.isHidden = true }
        case .failure:
          self.imageView.image = nil
          if self.errorGlyph.isHidden { self.errorGlyph.isHidden = false }
        }
      }
      setNeedsLayout()
    }

    func prepareForReuse() {
      task?.cancel()
      task = nil
      requestToken &+= 1
      imageView.image = nil
      if !errorGlyph.isHidden { errorGlyph.isHidden = true }
      if !altButton.isHidden { altButton.isHidden = true }
      isConfigured = false
      trimmedAltText = nil
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      imageView.frame = bounds
      if !errorGlyph.isHidden {
        let side = min(bounds.width, bounds.height) * 0.3
        errorGlyph.frame = CGRect(
          x: (bounds.width - side) / 2,
          y: (bounds.height - side) / 2,
          width: side,
          height: side
        )
      }
      if !altButton.isHidden {
        let padH: CGFloat = largerAltBadge ? Space.sm : Space.xs
        let padV: CGFloat = largerAltBadge ? Space.xs : Space.hairline
        let minSide = AltTextBadgeMetrics.side(isLarge: largerAltBadge)
        let titleSize = altButton.titleLabel?.intrinsicContentSize ?? .zero
        let w = max(minSide, ceil(titleSize.width) + padH * 2)
        let h = ceil(titleSize.height) + padV * 2
        altButton.frame = CGRect(
          x: max(altInset, bounds.width - altInset - w),
          y: max(altInset, bounds.height - altInset - h),
          width: w,
          height: h
        )
        altButton.applyCatbirdCapsuleRadius()
      }
    }

    /// Effective hit target for the ALT button in slot coordinates, guaranteed to be at least
    /// `ControlHeight.minHitTarget` (44×44pt) and kept completely inside this slot's bounds
    /// (shifted inward from the bottom-right corner so ancestor `FeedPostImageGridView` hit
    /// testing never clips the target).
    var altButtonHitRect: CGRect {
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
      if !altButton.isHidden, altButtonHitRect.contains(point) {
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
