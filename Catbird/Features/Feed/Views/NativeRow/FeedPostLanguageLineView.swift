#if os(iOS)
  import UIKit

  // MARK: - Feed Post Language Line View

  /// What a post written in another language shows under its text: the language's name, or a
  /// "Translate from" button behind a globe. Once the reader translates the post, the original words
  /// stand above the button, which then goes back to them. A translation that failed says why below it,
  /// with buttons to try again or from another language.
  final class FeedPostLanguageLineView: UIView {
    private let iconView = UIImageView()
    private let label = UILabel()
    private var originalLabel: UILabel?
    private var errorView: FeedPostTranslationErrorView?
    /// Stands for the line itself while the view holds several things for VoiceOver.
    private lazy var lineElement = LineElement(accessibilityContainer: self)
    private var currentIconFont: UIFont?
    private var appliedText: NSAttributedString?
    private var content: NativeFeedRowLanguageLineContent?
    private var typography: FeedRowTypography?
    private var lastLaidOutBounds: CGSize = .zero
    private var needsContentLayout = false
    /// Where the globe and its words are, inside this view.
    private var lineFrame: CGRect = .zero

    var onTranslate: (() -> Void)?
    /// The languages a failed translation offers instead.
    var languageMenu: (() -> [UIMenuElement])?

    /// Whether the post's text has a link at a point in this view's coordinates. The touch area reaches
    /// over the end of the text, where a link keeps its own taps.
    var textHasLink: ((CGPoint) -> Bool)?

    // periphery:ignore - verified by FeedPostLanguageLineTests.
    var iconViewForTesting: UIImageView { iconView }
    // periphery:ignore - verified by FeedPostLanguageLineTests.
    var originalLabelForTesting: UILabel? { originalLabel }
    // periphery:ignore - verified by FeedPostLanguageLineTests.
    var errorViewForTesting: FeedPostTranslationErrorView? { errorView }

    override init(frame: CGRect) {
      super.init(frame: frame)
      iconView.contentMode = .scaleAspectFit
      iconView.isAccessibilityElement = false
      iconView.isHidden = true

      label.numberOfLines = 0
      label.isAccessibilityElement = false

      addSubview(iconView)
      addSubview(label)

      isAccessibilityElement = true
      addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ content: NativeFeedRowLanguageLineContent, typography: FeedRowTypography) {
      if appliedText !== content.attributedText {
        appliedText = content.attributedText
        label.attributedText = content.attributedText
        needsContentLayout = true
      }
      if self.content?.showsGlobe != content.showsGlobe { needsContentLayout = true }
      self.content = content
      self.typography = typography
      accessibilityLabel = content.accessibilityLabel
      accessibilityValue = content.accessibilityValue
      // A plain language name takes no touches, so a tap on it opens the post like the text above it.
      isUserInteractionEnabled = content.isButton
      accessibilityTraits = content.isButton ? .button : .staticText
      iconView.isHidden = !content.showsGlobe
      if content.showsGlobe { configureIcon(color: content.globeColor, typography: typography) }
      configureOriginal(content.originalText)
      configureError(content.failure, typography: typography)
      if needsContentLayout { setNeedsLayout() }
    }

    private func configureIcon(color: UIColor, typography: FeedRowTypography) {
      if currentIconFont !== typography.translateLabel {
        currentIconFont = typography.translateLabel
        iconView.image = NativeRowSymbolCache.image(
          systemName: "globe", font: typography.translateLabel, scale: .small)
        needsContentLayout = true
      }
      if iconView.tintColor !== color { iconView.tintColor = color }
    }

    private func configureOriginal(_ text: NSAttributedString?) {
      if originalLabel == nil, text != nil {
        let label = Self.makeLabel()
        addSubview(label)
        originalLabel = label
      }
      guard let originalLabel else { return }
      Self.apply(text, to: originalLabel) { needsContentLayout = true }
    }

    private func configureError(_ failure: NativeFeedRowTranslationFailure?, typography: FeedRowTypography) {
      guard let failure else {
        errorView?.isHidden = true
        isAccessibilityElement = true
        accessibilityElements = nil
        return
      }
      let view = ensureErrorView()
      if view.isHidden || view.messageLabel.attributedText != failure.message { needsContentLayout = true }
      view.isHidden = false
      view.configure(failure, typography: typography)
      lineElement.accessibilityLabel = accessibilityLabel
      lineElement.accessibilityTraits = accessibilityTraits
      isAccessibilityElement = false
      accessibilityElements = [lineElement, view.messageLabel, view.retryButton, view.languageButton]
    }

    private func ensureErrorView() -> FeedPostTranslationErrorView {
      if let errorView { return errorView }
      let view = FeedPostTranslationErrorView()
      view.isHidden = true
      view.onRetry = { [weak self] in self?.onTranslate?() }
      view.languageMenu = { [weak self] in self?.languageMenu?() ?? [] }
      lineElement.onActivate = { [weak self] in self?.accessibilityActivate() ?? false }
      addSubview(view)
      errorView = view
      return view
    }

    private static func makeLabel() -> UILabel {
      let label = UILabel()
      label.numberOfLines = 0
      label.isAccessibilityElement = false
      return label
    }

    private static func apply(_ text: NSAttributedString?, to label: UILabel, onChange: () -> Void) {
      let isHidden = text == nil
      guard label.isHidden != isHidden || label.attributedText != text else { return }
      label.attributedText = text
      label.isHidden = isHidden
      onChange()
    }

    func prepareForReuse() {
      onTranslate = nil
      languageMenu = nil
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard needsContentLayout || bounds.size != lastLaidOutBounds, let content, let typography else { return }
      needsContentLayout = false
      lastLaidOutBounds = bounds.size

      let layout = FeedRowLayoutEngine.languageLineLayout(
        content.layoutInput, width: bounds.width, typography: typography, scale: max(traitCollection.displayScale, 1))
      lineFrame = layout.lineFrame
      if let frame = layout.originalFrame { originalLabel?.frame = frame }
      if let error = layout.error {
        errorView?.apply(error)
        lineElement.accessibilityFrameInContainerSpace = lineFrame
      }

      guard content.showsGlobe, let icon = iconView.image else {
        if label.frame != lineFrame { label.frame = lineFrame }
        return
      }
      let iconFrame = CGRect(
        x: 0, y: lineFrame.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height)
      if iconView.frame != iconFrame { iconView.frame = iconFrame }
      let textX = iconFrame.maxX + FeedRowMetrics.translateIconSpacing
      let labelFrame = CGRect(
        x: textX, y: lineFrame.minY, width: max(0, lineFrame.width - textX), height: lineFrame.height)
      if label.frame != labelFrame { label.frame = labelFrame }
    }

    /// The button's touch area in local coordinates: the globe and the words, not the empty rest of the
    /// line, grown toward `ControlHeight.minHitTarget`. Below, it stops at the embed or the action bar.
    /// Above, it reaches over the end of the post's text, except where the text has a link.
    var effectiveHitTargetBounds: CGRect {
      let words = label.textRect(forBounds: label.frame, limitedToNumberOfLines: 0)
      let width = max(ControlHeight.minHitTarget, words.maxX)
      let missingHeight = max(0, ControlHeight.minHitTarget - lineFrame.height)
      let bottomPad = min(missingHeight / 2, FeedRowMetrics.languageLineBottom)
      return CGRect(
        x: bounds.minX, y: lineFrame.minY - (missingHeight - bottomPad), width: width,
        height: lineFrame.height + missingHeight)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      if let errorView, !errorView.isHidden, errorView.point(inside: convert(point, to: errorView), with: event) {
        return true
      }
      guard effectiveHitTargetBounds.contains(point) else { return false }
      return point.y >= bounds.minY || textHasLink?(point) != true
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
      // The buttons of a failed translation answer their own taps.
      guard effectiveHitTargetBounds.contains(recognizer.location(in: self)) else { return }
      onTranslate?()
    }

    override func accessibilityActivate() -> Bool {
      guard content?.isButton == true, let onTranslate else { return false }
      onTranslate()
      return true
    }
  }

  /// The globe and its words for VoiceOver, while a failed translation's buttons stand below them.
  private final class LineElement: UIAccessibilityElement {
    var onActivate: (() -> Bool)?

    override func accessibilityActivate() -> Bool { onActivate?() ?? false }
  }
#endif
