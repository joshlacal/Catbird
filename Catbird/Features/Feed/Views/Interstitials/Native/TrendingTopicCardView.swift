#if os(iOS)
import UIKit

// MARK: - Topic Card

  /// One topic card: category mark and title, the interactive media fan beside (or, at accessibility
  /// sizes, above) the description, and participants with the post count. The whole card is one
  /// accessibility element whose label joins its visible text, with a custom action to cycle stills.
final class TrendingTopicCardView: TrendingCardControl {
  private let markView = UIView()
  private let markImageView = UIImageView()
  private let categoryLabel = TrendingTopicCardView.makeLabel()
  private let titleLabel = TrendingTopicCardView.makeLabel()
  private let descriptionLabel = TrendingTopicCardView.makeLabel()
  private let postCountLabel = TrendingTopicCardView.makeLabel(lines: 1)
  private let fanView = UIView()
  private let fanCards = (0..<3).map { _ in TrendingFanCardView() }
  private let participantsView = UIView()
  private let participantViews = (0..<3).map { _ in TrendingCircleImageView(frame: .zero) }
  private lazy var fanSlots = fanCards.map { TrendingImageSlot(imageView: $0.imageView) }
  private lazy var participantSlots = participantViews.map { TrendingImageSlot(imageView: $0) }

    let fanScrubGesture = UIPanGestureRecognizer()
    private(set) var focusedMediaIndex: Int?
    private var appliedMediaCount = 0
    private var appliedIsRightToLeft = false
    private var appliedReduceMotion = false

  var startedImageRequestCountForTesting: Int {
    (fanSlots + participantSlots).reduce(0) { $0 + $1.startedRequestCountForTesting }
  }
    var fanShadowOpacitiesForTesting: [Float] { fanCards.filter { !$0.isHidden }.map(\.layer.shadowOpacity) }
    var fanFrameForTesting: CGRect { fanView.frame }

  private struct AppliedSignature: Equatable {
    let trendLink: String
    let topicLayout: TrendingInterstitialLayoutInput.Topic
    let cardLayout: TrendingTopicCardLayout
    let size: CGSize
    let typographyKey: Int
    let isRightToLeft: Bool
    let reduceMotion: Bool
    let symbol: String
      let tint: CatbirdHue
    let mediaCount: Int
  }

  private(set) var trendLink: String?
    /// The page behind the card. The rings of the overlapping pictures take its color.
    var ringColor = UIColor.systemBackground {
      didSet { updateRings() }
    }
    /// When true in dark mode, fan drop shadows are suppressed to match `Elevation` on True Black OLED.
    var isTrueBlackDarkMode = false {
      didSet {
        guard isTrueBlackDarkMode != oldValue else { return }
        updateShadows()
        updateCardBorder()
      }
    }
  private(set) var appliedAllowsImageLoading: Bool?
  private var appliedSignature: AppliedSignature?

  override init(frame: CGRect) {
    super.init(frame: frame)
      applyCatbirdCornerRadius(TrendingInterstitialMetrics.topicCardRadius)
    backgroundColor = TrendingInterstitialColors.cardFill
      layer.borderWidth = 1 / max(1, traitCollection.displayScale)
      updateCardBorder()
    markImageView.contentMode = .center
    markView.addSubview(markImageView)
    fanView.clipsToBounds = false
    fanCards.forEach(fanView.addSubview)
    participantViews.forEach(participantsView.addSubview)
    for view in [markView, categoryLabel, titleLabel, fanView, descriptionLabel, participantsView, postCountLabel] {
      view.isUserInteractionEnabled = false
      addSubview(view)
    }
      fanScrubGesture.maximumNumberOfTouches = 1
      fanScrubGesture.cancelsTouchesInView = true
      fanScrubGesture.delegate = self
      fanScrubGesture.addTarget(self, action: #selector(handleFanScrub(_:)))
      addGestureRecognizer(fanScrubGesture)
    isAccessibilityElement = true
    accessibilityTraits = .button
      accessibilityHint = String(
        localized: "Open posts about this topic",
        comment: "VoiceOver hint for a trending topic card"
      )
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private static func makeLabel(lines: Int = 0) -> UILabel {
    let label = UILabel()
    label.numberOfLines = lines
    label.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
    return label
  }

  func apply(
    _ topic: TrendingInterstitialModel.Topic,
    layout: TrendingTopicCardLayout,
    size: CGSize,
    typography t: TrendingInterstitialTypography,
    isRightToLeft rtl: Bool,
    reduceMotion: Bool,
    images: TrendingTopicImages
  ) {
    let signature = AppliedSignature(
      trendLink: topic.item.previewKey,
      topicLayout: topic.layout,
      cardLayout: layout,
      size: size,
      typographyKey: t.generationKey,
      isRightToLeft: rtl,
      reduceMotion: reduceMotion,
      symbol: topic.symbol,
        tint: topic.hue,
      mediaCount: topic.media.count
    )
    if appliedSignature == signature {
      updateImageLoading(for: topic, images: images)
      return
    }
      if trendLink != topic.item.previewKey {
        focusedMediaIndex = nil
      }
    appliedSignature = signature
    trendLink = topic.item.previewKey
      appliedMediaCount = topic.media.count
      appliedIsRightToLeft = rtl
      appliedReduceMotion = reduceMotion
    appliedAllowsImageLoading = images.allowsImageLoading
    accessibilityLabel = topic.accessibilityLabel
    accessibilityHint = topic.item.accessibilityHintText
      updateAccessibilityCustomActions()
    func place(_ view: UIView, _ frame: CGRect) {
        let originX = rtl ? size.width - frame.maxX : frame.minX
        let frame = CGRect(
          x: originX, y: frame.minY, width: frame.width, height: frame.height)
      // Labels draw lines with a constant line height ("Tight") lower, where SwiftUI's `Text` does.
      view.frame = (view as? UILabel).map { TrendingInterstitialText.labelFrame(frame, for: $0.attributedText) } ?? frame
    }

    // Category mark
    place(markView, layout.markFrame)
      markView.applyCatbirdCapsuleRadius()
      markView.backgroundColor = topic.hue.uiWash
    markImageView.frame = markView.bounds
      markImageView.image = TrendingSymbolCache.categoryMark(
        topic.symbol, pointSize: t.markIconPointSize, hue: topic.hue)

    // Texts
    let texts = TrendingInterstitialLayoutEngine.topicTexts(topic.layout, typography: t)
    let alignment: NSTextAlignment = rtl ? .right : .left
    categoryLabel.isHidden = texts.category == nil
    if let category = texts.category, let frame = layout.categoryFrame {
        categoryLabel.attributedText = category.withColor(topic.hue.uiInk)
      categoryLabel.textAlignment = alignment
      place(categoryLabel, frame)
    }
    titleLabel.attributedText = texts.title
    titleLabel.textAlignment = alignment
    place(titleLabel, layout.titleFrame)
    descriptionLabel.isHidden = texts.description == nil
    if let description = texts.description, let frame = layout.descriptionFrame {
      descriptionLabel.attributedText = description
      descriptionLabel.textAlignment = alignment
      place(descriptionLabel, frame)
    }
    postCountLabel.isHidden = texts.postCount == nil
    if let postCount = texts.postCount, let frame = layout.postCountFrame {
      postCountLabel.attributedText = postCount
      place(postCountLabel, frame)
    }

    // Media fan: up to three rotated stills, centered in the fixed 108×86 frame.
    place(fanView, layout.mediaFanFrame)
    for (index, view) in fanCards.enumerated() {
      guard index < topic.media.count else {
        view.isHidden = true
        fanSlots[index].cancel()
        view.imageView.image = nil
        continue
      }
      view.isHidden = false
        view.bounds = CGRect(origin: .zero, size: TrendingInterstitialMetrics.mediaCardSize)
        view.updateShadow(for: traitCollection, isTrueBlackDarkMode: isTrueBlackDarkMode)
      images.load(images.mediaRequest(topic.media[index].url), into: fanSlots[index])
    }
      applyFanArrangement(animated: false)

    // Participants: overlapping circles, later ones on top.
    participantsView.isHidden = layout.participantsFrame == nil
    if let frame = layout.participantsFrame {
      place(participantsView, frame)
      let side = TrendingInterstitialMetrics.participantSide
      let step = side - TrendingInterstitialMetrics.participantOverlap
      for (index, view) in participantViews.enumerated() {
        guard index < topic.participants.count else {
          view.isHidden = true
          participantSlots[index].cancel()
          view.image = nil
          continue
        }
        view.isHidden = false
        let x = CGFloat(index) * step
        view.frame = CGRect(x: rtl ? frame.width - x - side : x, y: 0, width: side, height: side)
        images.load(images.avatarRequest(topic.participants[index].avatar), into: participantSlots[index])
      }
    } else {
      participantSlots.forEach { $0.cancel() }
    }
  }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
      super.traitCollectionDidChange(previousTraitCollection)
      if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
        updateShadows()
        updateRings()
        updateCardBorder()
      }
      if previousTraitCollection?.displayScale != traitCollection.displayScale {
        layer.borderWidth = 1 / max(1, traitCollection.displayScale)
      }
    }
  }

  // MARK: - Image Loading & Appearance Updates

  extension TrendingTopicCardView {
  func updateImageLoading(for topic: TrendingInterstitialModel.Topic, images: TrendingTopicImages) {
    guard appliedAllowsImageLoading != images.allowsImageLoading else { return }
    appliedAllowsImageLoading = images.allowsImageLoading
    for (index, _) in fanCards.enumerated() where index < topic.media.count {
      images.load(images.mediaRequest(topic.media[index].url), into: fanSlots[index])
    }
    for (index, _) in participantViews.enumerated() where index < topic.participants.count {
      images.load(images.avatarRequest(topic.participants[index].avatar), into: participantSlots[index])
    }
  }

  /// Stops image work for a card leaving the carousel or the cell.
  func prepareForRecycle() {
    fanSlots.forEach { $0.cancel() }
    participantSlots.forEach { $0.cancel() }
    appliedAllowsImageLoading = nil
      focusedMediaIndex = nil
      resetHighlightAppearance()
  }

    private func updateShadows() {
      for card in fanCards {
        card.updateShadow(for: traitCollection, isTrueBlackDarkMode: isTrueBlackDarkMode)
    }
  }

    private func updateRings() {
      let color = ringColor.resolvedColor(with: traitCollection).cgColor
      for card in fanCards { card.imageView.layer.borderColor = color }
      for view in participantViews { view.layer.borderColor = color }
    }

    private func updateCardBorder() {
      let border = TrendingInterstitialColors.cardBorder(isTrueBlackDarkMode: isTrueBlackDarkMode)
      layer.borderColor = border.resolvedColor(with: traitCollection).cgColor
    }
  }

  // MARK: - Media Fan Scrubbing

  extension TrendingTopicCardView: UIGestureRecognizerDelegate {
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard gestureRecognizer === fanScrubGesture else {
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
      }
      return shouldBeginFanScrub(
        at: fanScrubGesture.location(in: self),
        velocity: fanScrubGesture.velocity(in: self)
      )
  }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      guard gestureRecognizer === fanScrubGesture, appliedMediaCount > 1,
        let scrollView = superview as? UIScrollView
      else { return false }
      return otherGestureRecognizer === scrollView.panGestureRecognizer
  }

    func shouldBeginFanScrub(at location: CGPoint, velocity: CGPoint) -> Bool {
      guard appliedMediaCount > 1 else { return false }
      guard fanView.frame.insetBy(dx: -Space.xs, dy: -Space.xs).contains(location) else { return false }
      return abs(velocity.x) > abs(velocity.y) * 1.25
  }

    func focusMedia(at index: Int?, animated: Bool = true) {
      let clamped = index.flatMap { (0..<appliedMediaCount).contains($0) ? $0 : nil }
      guard clamped != focusedMediaIndex else { return }
      focusedMediaIndex = clamped
      applyFanArrangement(animated: animated)
    }

    @objc private func handleFanScrub(_ recognizer: UIPanGestureRecognizer) {
      guard appliedMediaCount > 1 else { return }
      switch recognizer.state {
      case .began:
        isHighlighted = false
        updateFocusedMedia(forLocationX: recognizer.location(in: self).x)
      case .changed:
        updateFocusedMedia(forLocationX: recognizer.location(in: self).x)
      case .ended, .cancelled, .failed, .possible:
        break
      @unknown default:
        break
      }
  }

    private func updateFocusedMedia(forLocationX locationX: CGFloat) {
      let rawProgress = (locationX - fanView.frame.minX) / max(1, fanView.frame.width)
      let clamped = min(1, max(0, rawProgress))
      let directional = appliedIsRightToLeft ? (1 - clamped) : clamped
      let index = min(appliedMediaCount - 1, max(0, Int(directional * CGFloat(appliedMediaCount))))
      guard index != focusedMediaIndex else { return }
      focusedMediaIndex = index
      PlatformHaptics.selection()
      applyFanArrangement(animated: true)
  }

    private func applyFanArrangement(animated: Bool) {
      let count = appliedMediaCount
      guard count > 0 else { return }
      let fan = TrendingInterstitialMetrics.mediaFanSize
      let direction: CGFloat = appliedIsRightToLeft ? -1 : 1
      let center = CGFloat(count - 1) / 2
      let reduceMotion = appliedReduceMotion || CatbirdUIMotion.isReduceMotionEnabled
      let focused = focusedMediaIndex

      let applyFrames: @MainActor () -> Void = { [weak self] in
        guard let self else { return }
        for (index, view) in self.fanCards.enumerated() where index < count {
          let isFocused = focused == index
          let hasFocus = focused != nil
          let baseY: CGFloat = index == 1 ? -2 : 2
          let yOffset: CGFloat = isFocused ? -4 : (hasFocus ? 3 : baseY)
          view.center = CGPoint(
            x: fan.width / 2 + (CGFloat(index) - center) * 18 * direction,
            y: fan.height / 2 + yOffset
          )
          let angleDegrees: Double = (reduceMotion || isFocused) ? 0 : [-9.0, 4.0, 11.0][index % 3] * Double(direction)
          let scale: CGFloat = reduceMotion ? 1 : (isFocused ? 1.08 : (hasFocus ? 0.94 : 1))
          view.transform = CGAffineTransform(rotationAngle: CGFloat(angleDegrees * .pi / 180))
            .scaledBy(x: scale, y: scale)
        }
      }

      if let focused, focused < fanCards.count {
        fanView.bringSubviewToFront(fanCards[focused])
      } else {
        for index in 0..<min(count, fanCards.count) {
          fanView.bringSubviewToFront(fanCards[index])
        }
      }
      CatbirdUIMotion.animate(.gesture, animated: animated, changes: applyFrames)
  }

    private func updateAccessibilityCustomActions() {
      guard appliedMediaCount > 1 else {
        accessibilityCustomActions = nil
        return
      }
      let name = String(
        localized: "Cycle preview photo",
        comment: "VoiceOver custom action to cycle through preview photos on a trending topic card"
      )
      accessibilityCustomActions = [
        UIAccessibilityCustomAction(name: name, target: self, selector: #selector(cycleFocusedMediaForAccessibility))
      ]
    }

    @objc private func cycleFocusedMediaForAccessibility() -> Bool {
      guard appliedMediaCount > 1 else { return false }
      let next = ((focusedMediaIndex ?? -1) + 1) % appliedMediaCount
      focusMedia(at: next, animated: !CatbirdUIMotion.isReduceMotionEnabled)
      let announcement = String(
        localized: "Preview photo \(next + 1) of \(appliedMediaCount)",
        comment: "VoiceOver announcement after cycling preview photos on a trending topic card"
      )
      UIAccessibility.post(notification: .announcement, argument: announcement)
      return true
  }
}
#endif
