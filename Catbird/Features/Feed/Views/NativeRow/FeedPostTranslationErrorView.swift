#if os(iOS)
  import UIKit

  // MARK: - Failed Translation

  /// What a post says when its translation failed: why, and the "Retry" and "Language" buttons, in the
  /// words and colours of `PostTranslationErrorBanner`.
  struct NativeFeedRowTranslationFailure: @unchecked Sendable {
    let message: NSAttributedString
    let retryTitle: NSAttributedString
    let languageTitle: NSAttributedString
    let tint: UIColor
    let fill: UIColor
    let border: UIColor
    let borderWidth: CGFloat
    /// Fill and edge of the Retry button. Language has neither.
    let buttonFill: UIColor
    let buttonBorder: UIColor?

    init(message: String, typography: FeedRowTypography, colors: NativeFeedRowCoordinator.RowColors) {
      func text(_ string: String, _ font: UIFont, _ color: UIColor) -> NSMutableAttributedString {
        NSMutableAttributedString(
          string: string, attributes: [.font: font, .kern: typography.kerning, .foregroundColor: color])
      }
      let words = text(message, typography.caption, colors.text)
      words.addAttribute(
        .paragraphStyle, value: typography.languageLabelParagraphStyle,
        range: NSRange(location: 0, length: words.length))
      self.message = words
      retryTitle = text(
        String(localized: "Retry", comment: "Button to retry failed post translation"),
        typography.translationButton, colors.text)
      languageTitle = text(
        String(
          localized: "Language", comment: "Button to choose a different source language for translation"),
        typography.translationButton, colors.accentLink)

      // The same strengths as `.catbirdCard(.notice(.danger))`.
      let hasMoreContrast = colors.key.increaseContrast
      tint = colors.danger
      fill = Self.faded(colors.danger, to: hasMoreContrast ? 0.2 : 0.12)
      border = Self.faded(colors.danger, to: hasMoreContrast ? 0.55 : 0.3)
      let card = colors.cardColors
      borderWidth = card.cardBorderWidth
      buttonFill = UIColor { traits in
        (traits.userInterfaceStyle == .dark ? card.elevatedSurface : card.cardSurface).resolvedColor(with: traits)
      }
      buttonBorder = Self.buttonBorder(card, hasMoreContrast: hasMoreContrast)
    }

    /// `CatbirdButtonStyle` draws an edge only in True Black and with Increase Contrast on.
    private static func buttonBorder(_ card: NativeFeedRowCardColors, hasMoreContrast: Bool) -> UIColor? {
      if hasMoreContrast { return card.cardBorder }
      guard card.usesOpaqueMediaControls else { return nil }
      return UIColor { $0.userInterfaceStyle == .dark ? card.cardBorder.resolvedColor(with: $0) : .clear }
    }

    private static func faded(_ color: UIColor, to alpha: CGFloat) -> UIColor {
      UIColor { color.resolvedColor(with: $0).withAlphaComponent(alpha) }
    }

    var layoutInput: FeedRowLayoutInput.TranslationErrorInput {
      FeedRowLayoutInput.TranslationErrorInput(
        message: message, retryTitle: retryTitle, languageTitle: languageTitle)
    }
  }

  // MARK: - Failed Translation View

  /// The box under a post whose translation failed. Only its buttons take touches, so a tap on the rest
  /// of it opens the post.
  final class FeedPostTranslationErrorView: UIView {
    let messageLabel = UILabel()
    let retryButton = FeedPostCapsuleButton()
    let languageButton = FeedPostCapsuleButton()
    private let iconView = UIImageView()
    private var iconFont: UIFont?
    private var borderColor: UIColor?

    var onRetry: (() -> Void)?
    /// The languages to choose from, built each time the menu opens.
    var languageMenu: (() -> [UIMenuElement])?

    // periphery:ignore - verified by FeedPostLanguageLineTests.
    var iconViewForTesting: UIImageView { iconView }

    override init(frame: CGRect) {
      super.init(frame: frame)
      applyCatbirdCornerRadius(.sm)
      iconView.contentMode = .scaleAspectFit
      iconView.isAccessibilityElement = false
      messageLabel.numberOfLines = 0
      for view in [iconView, messageLabel, retryButton, languageButton] { addSubview(view) }

      retryButton.addAction(UIAction { [weak self] _ in self?.onRetry?() }, for: .touchUpInside)
      languageButton.menu = UIMenu(
        title: String(localized: "Choose the language to translate from"),
        children: [UIDeferredMenuElement.uncached { [weak self] in $0(self?.languageMenu?() ?? []) }])
      languageButton.showsMenuAsPrimaryAction = true

      registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.applyBorder() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ failure: NativeFeedRowTranslationFailure, typography: FeedRowTypography) {
      if iconFont !== typography.caption {
        iconFont = typography.caption
        iconView.image = NativeRowSymbolCache.image(
          systemName: FeedRowMetrics.translationErrorSymbol, font: typography.caption)
      }
      iconView.tintColor = failure.tint
      messageLabel.attributedText = failure.message
      backgroundColor = failure.fill
      layer.borderWidth = failure.borderWidth
      borderColor = failure.border
      applyBorder()
      retryButton.configure(
        title: failure.retryTitle, fill: failure.buttonFill, border: failure.buttonBorder,
        borderWidth: failure.borderWidth)
      languageButton.configure(title: failure.languageTitle, fill: nil, border: nil, borderWidth: 0)
    }

    func apply(_ layout: FeedRowLayoutEngine.TranslationErrorLayout) {
      frame = layout.frame
      iconView.frame = layout.iconFrame
      messageLabel.frame = layout.messageFrame
      retryButton.frame = layout.retryFrame
      languageButton.frame = layout.languageFrame
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      retryButton.frame.contains(point) || languageButton.frame.contains(point)
    }

    private func applyBorder() {
      layer.borderColor = borderColor?.resolvedColor(with: traitCollection).cgColor
    }
  }

  // MARK: - Capsule Button

  /// A small text button for a feed row, like `CatbirdButtonStyle` at `.sm`. The view is the touch area,
  /// at least 44pt tall; the capsule is centred inside it.
  final class FeedPostCapsuleButton: UIButton {
    private let capsule = UIView()
    private var borderColor: UIColor?
    private static let pressedAlpha: CGFloat = 0.85

    // periphery:ignore - verified by FeedPostLanguageLineTests.
    var capsuleFrameForTesting: CGRect { capsule.frame }

    override init(frame: CGRect) {
      super.init(frame: frame)
      capsule.isUserInteractionEnabled = false
      insertSubview(capsule, at: 0)
      titleLabel?.adjustsFontSizeToFitWidth = true
      titleLabel?.minimumScaleFactor = 0.85
      registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (button: Self, _) in button.applyBorder() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(title: NSAttributedString, fill: UIColor?, border: UIColor?, borderWidth: CGFloat) {
      if attributedTitle(for: .normal) != title { setAttributedTitle(title, for: .normal) }
      capsule.backgroundColor = fill
      capsule.layer.borderWidth = border == nil ? 0 : borderWidth
      borderColor = border
      applyBorder()
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      sendSubviewToBack(capsule)
      let height = attributedTitle(for: .normal).map(FeedRowLayoutEngine.capsuleHeight(for:)) ?? ControlHeight.sm
      capsule.frame = CGRect(x: 0, y: (bounds.height - height) / 2, width: bounds.width, height: height)
      capsule.applyCatbirdCapsuleRadius()
    }

    override var isHighlighted: Bool {
      didSet { alpha = isHighlighted ? Self.pressedAlpha : 1 }
    }

    private func applyBorder() {
      capsule.layer.borderColor = borderColor?.resolvedColor(with: traitCollection).cgColor
    }
  }
#endif
