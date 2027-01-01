#if os(iOS)
  import UIKit

  // MARK: - Feed Post Gallery Scrubber

  /// The "3 / 7" capsule over a photo carousel: the UIKit twin of the scrubber in `GalleryEmbedView`.
  ///
  /// A tap goes to the next photo and a sideways drag steps through them. A vertical drag stays with the
  /// feed. The view is the 44pt touch area; the capsule is centred inside it.
  @MainActor
  final class FeedPostGalleryScrubber: UIView, UIGestureRecognizerDelegate {
    private struct Appearance: Equatable {
      let surface: FeedPostMuteButton.Surface
      let font: UIFont
      let colors: NativeFeedRowCardColors
    }

    private let capsule = UIVisualEffectView(effect: nil)
    private let previousIcon = UIImageView()
    private let positionLabel = UILabel()
    private let nextIcon = UIImageView()
    private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(panned))

    private var applied: Appearance?
    private var index = 0
    private var totalCount = 0
    private var drag = GalleryScrubberDrag.undecided
    // periphery:ignore - held only to keep the backdrop observation alive.
    private var transparencyObserver: CatbirdUIKitBackdropObserver?

    /// Called with the photo to show.
    var onSelectIndex: ((Int) -> Void)?

    // periphery:ignore - verified by FeedPostGalleryScrubberTests.
    var positionTextForTesting: String? { positionLabel.text }
    // periphery:ignore - verified by FeedPostGalleryScrubberTests.
    var capsuleFrameForTesting: CGRect { capsule.frame }

    override init(frame: CGRect) {
      super.init(frame: frame)
      capsule.clipsToBounds = true
      addSubview(capsule)
      for icon in [previousIcon, nextIcon] {
        icon.contentMode = .center
        capsule.contentView.addSubview(icon)
      }
      positionLabel.textAlignment = .center
      capsule.contentView.addSubview(positionLabel)

      pan.delegate = self
      pan.maximumNumberOfTouches = 1
      addGestureRecognizer(pan)
      addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))

      isAccessibilityElement = true
      accessibilityTraits = [.button, .adjustable]
      accessibilityLabel = String(
        localized: "Gallery scrubber",
        comment: "Accessibility label for the interactive photo gallery scrubber")
      accessibilityHint = String(
        localized: "Double-tap to advance, or swipe up or down to scrub between photos.",
        comment: "Accessibility hint for the interactive photo gallery scrubber")

      transparencyObserver = CatbirdUIKitBackdropObserver { [weak self] in
        guard let self, let applied = self.applied else { return }
        self.apply(font: applied.font, colors: applied.colors)
      }
      registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (scrubber: Self, _) in
        scrubber.updateBorder()
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - Content

    /// Redraws only when something it shows has changed, so a reused row costs nothing here.
    func apply(font: UIFont, colors: NativeFeedRowCardColors) {
      let next = Appearance(
        surface: FeedPostMuteButton.surface(
          isTrueBlack: colors.usesOpaqueMediaControls,
          reduceTransparency: UIAccessibility.isReduceTransparencyEnabled),
        font: font,
        colors: colors)
      guard next != applied else { return }
      if applied?.font != font {
        positionLabel.font = Self.monospacedDigits(font)
        previousIcon.image = NativeRowSymbolCache.image(systemName: "chevron.left", font: font)
        nextIcon.image = NativeRowSymbolCache.image(systemName: "chevron.right", font: font)
      }
      if applied?.surface != next.surface { capsule.effect = Self.effect(for: next.surface) }
      applied = next
      positionLabel.textColor = colors.text
      previousIcon.tintColor = colors.metadata
      nextIcon.tintColor = colors.metadata
      capsule.contentView.backgroundColor = next.surface == .opaque ? colors.elevatedSurface : nil
      updateBorder()
      sizeChanged()
    }

    func show(index: Int, of totalCount: Int) {
      guard index != self.index || totalCount != self.totalCount else { return }
      self.index = index
      self.totalCount = totalCount
      positionLabel.text = "\(index + 1) / \(totalCount)"
      accessibilityValue = String(
        localized: "Image \(index + 1) of \(totalCount)",
        comment: "Current image position announced by the gallery scrubber")
      sizeChanged()
    }

    /// Forgets a drag that the row was reused under.
    func cancelDrag() {
      guard drag != .undecided else { return }
      drag.reset()
      pan.isEnabled = false
      pan.isEnabled = true
    }

    private func sizeChanged() {
      setNeedsLayout()
      superview?.setNeedsLayout()
    }

    private func updateBorder() {
      guard let applied else { return }
      let isGlass = applied.surface == .glass
      capsule.layer.borderWidth = isGlass ? 0 : applied.colors.cardBorderWidth
      capsule.layer.borderColor =
        isGlass ? nil : applied.colors.prominentBorder.resolvedColor(with: traitCollection).cgColor
    }

    private static func effect(for surface: FeedPostMuteButton.Surface) -> UIVisualEffect? {
      switch surface {
      case .glass:
        guard #available(iOS 26.0, *) else { return nil }
        let glass = UIGlassEffect()
        glass.isInteractive = true
        return glass
      case .blur:
        return CatbirdUIKitBackdrop.blurEffect(style: .systemMaterial)
      case .opaque:
        return nil
      }
    }

    private static func monospacedDigits(_ font: UIFont) -> UIFont {
      let descriptor = font.fontDescriptor.addingAttributes([
        .featureSettings: [
          [
            UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
            UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector
          ]
        ]
      ])
      return UIFont(descriptor: descriptor, size: font.pointSize)
    }

    // MARK: - Layout

    private var capsuleSize: CGSize {
      let label = positionLabel.intrinsicContentSize
      let icons = [previousIcon, nextIcon].compactMap { $0.image?.size }
      let content = icons.reduce(label.width) { $0 + $1.width + Space.xs }
      let height = icons.reduce(label.height) { max($0, $1.height) }
      return CGSize(
        width: ceil(content) + Space.sm + Space.sm, height: ceil(height) + Space.xs + Space.xs)
    }

    /// The bottom trailing corner of the carousel, inset as in `GalleryEmbedView`.
    func frame(inCarousel bounds: CGRect) -> CGRect {
      let size = capsuleSize
      let width = max(ControlHeight.minHitTarget, size.width)
      let height = max(ControlHeight.minHitTarget, size.height)
      return CGRect(
        x: max(bounds.minX, bounds.maxX - Space.sm - width),
        y: max(bounds.minY, bounds.maxY - Space.sm - height),
        width: width, height: height)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let size = capsuleSize
      capsule.frame = CGRect(
        x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
        width: size.width, height: size.height)
      capsule.applyCatbirdCapsuleRadius()

      var cursorX: CGFloat = Space.sm
      for part in [previousIcon, positionLabel, nextIcon] {
        let partSize = part.intrinsicContentSize
        part.frame = CGRect(
          x: cursorX, y: (size.height - partSize.height) / 2, width: partSize.width, height: partSize.height)
        cursorX += partSize.width + Space.xs
      }
    }

    // MARK: - Choosing a Photo

    private func select(_ target: Int) {
      guard totalCount > 0 else { return }
      let clamped = min(max(target, 0), totalCount - 1)
      guard clamped != index else { return }
      PlatformHaptics.selection()
      onSelectIndex?(clamped)
    }

    private func selectNext() {
      guard totalCount > 1 else { return }
      select((index + 1) % totalCount)
    }

    @objc private func tapped() {
      selectNext()
    }

    /// Locks a drag to scrubbing when it starts sideways. Any other drag is the feed's.
    func beginDrag(movement: CGPoint) -> Bool {
      drag.reset()
      drag.begin(translation: CGSize(width: movement.x, height: movement.y), originIndex: index)
      guard drag.isScrubbing else {
        drag.reset()
        return false
      }
      return true
    }

    func continueDrag(translationX: CGFloat) {
      guard let target = drag.targetIndex(translationWidth: translationX, totalCount: totalCount) else { return }
      select(target)
    }

    @objc private func panned() {
      switch pan.state {
      case .began, .changed:
        continueDrag(translationX: pan.translation(in: self).x)
      case .ended, .cancelled, .failed:
        drag.reset()
      default:
        break
      }
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard gestureRecognizer === pan else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
      let translation = pan.translation(in: self)
      let hasMoved = max(abs(translation.x), abs(translation.y)) >= GalleryScrubberDrag.threshold
      return beginDrag(movement: hasMoved ? translation : pan.velocity(in: self))
    }

    /// A sideways drag here is never a swipe back or a swipe to another feed. Those wait until this
    /// drag has turned out not to be one.
    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
      gestureRecognizer === pan && other is UIPanGestureRecognizer
    }

    // MARK: - Accessibility

    override func accessibilityActivate() -> Bool {
      guard totalCount > 1 else { return false }
      selectNext()
      return true
    }

    override func accessibilityIncrement() {
      select(index + 1)
    }

    override func accessibilityDecrement() {
      select(index - 1)
    }
  }
#endif
