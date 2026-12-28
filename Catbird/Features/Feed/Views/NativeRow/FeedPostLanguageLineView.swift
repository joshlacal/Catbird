#if os(iOS)
  import UIKit

  // MARK: - Feed Post Language Line View

  /// The line under a post written in a language the reader may not read. It mirrors `Post`'s language
  /// name, which is plain text, and its "Translate from" button, which has a globe in front.
  ///
  /// The view only offers the translation. Tapping it hands the post to the SwiftUI row, which owns the
  /// translation session, the translated text and "Show original".
  final class FeedPostLanguageLineView: UIView {
    private let iconView = UIImageView()
    private let label = UILabel()
    private var currentIconFont: UIFont?
    private var appliedText: NSAttributedString?
    private var offersTranslation = false
    private var lastLaidOutBounds: CGSize = .zero
    private var needsContentLayout = false

    var onTranslate: (() -> Void)?

    /// Whether the post's text has a link at a point in this view's coordinates. The touch area reaches
    /// over the end of the text, where a link keeps its own taps.
    var textHasLink: ((CGPoint) -> Bool)?

    // periphery:ignore - verified by FeedPostLanguageLineTests.
    var iconViewForTesting: UIImageView { iconView }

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
      addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ content: NativeFeedRowLanguageLineContent, typography: FeedRowTypography) {
      if appliedText !== content.attributedText {
        appliedText = content.attributedText
        label.attributedText = content.attributedText
        accessibilityLabel = content.attributedText.string
      }
      if offersTranslation != content.offersTranslation {
        offersTranslation = content.offersTranslation
        needsContentLayout = true
      }
      // A plain language name takes no touches, so a tap on it opens the post like the text above it.
      isUserInteractionEnabled = offersTranslation
      accessibilityTraits = offersTranslation ? .button : .staticText
      iconView.isHidden = !offersTranslation
      if offersTranslation {
        configureIcon(textColor: Self.textColor(of: content.attributedText), typography: typography)
      }
      if needsContentLayout { setNeedsLayout() }
    }

    private func configureIcon(textColor: UIColor?, typography: FeedRowTypography) {
      if currentIconFont !== typography.translateLabel {
        currentIconFont = typography.translateLabel
        iconView.image = NativeRowSymbolCache.image(
          systemName: "globe", font: typography.translateLabel, scale: .small)
        needsContentLayout = true
      }
      if iconView.tintColor !== textColor { iconView.tintColor = textColor }
    }

    private static func textColor(of text: NSAttributedString) -> UIColor? {
      guard text.length > 0 else { return nil }
      return text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor
    }

    func prepareForReuse() {
      onTranslate = nil
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard needsContentLayout || bounds.size != lastLaidOutBounds else { return }
      needsContentLayout = false
      lastLaidOutBounds = bounds.size

      guard offersTranslation, let icon = iconView.image else {
        if label.frame != bounds { label.frame = bounds }
        return
      }
      let iconFrame = CGRect(
        x: 0, y: (bounds.height - icon.size.height) / 2, width: icon.size.width, height: icon.size.height)
      if iconView.frame != iconFrame { iconView.frame = iconFrame }
      let textX = iconFrame.maxX + FeedRowMetrics.translateIconSpacing
      let labelFrame = CGRect(x: textX, y: 0, width: max(0, bounds.width - textX), height: bounds.height)
      if label.frame != labelFrame { label.frame = labelFrame }
    }

    /// The button's touch area in local coordinates: the globe and the words, not the empty rest of the
    /// line, grown toward `ControlHeight.minHitTarget`. Below, it stops at the embed or the action bar.
    /// Above, it reaches over the end of the post's text, except where the text has a link.
    var effectiveHitTargetBounds: CGRect {
      let words = label.textRect(forBounds: label.frame, limitedToNumberOfLines: 0)
      let width = max(ControlHeight.minHitTarget, words.maxX)
      let missingHeight = max(0, ControlHeight.minHitTarget - bounds.height)
      let bottomPad = min(missingHeight / 2, FeedRowMetrics.languageLineBottom)
      return CGRect(
        x: bounds.minX, y: bounds.minY - (missingHeight - bottomPad), width: width,
        height: bounds.height + missingHeight)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      guard effectiveHitTargetBounds.contains(point) else { return false }
      return point.y >= bounds.minY || textHasLink?(point) != true
    }

    @objc private func tapped() {
      onTranslate?()
    }

    override func accessibilityActivate() -> Bool {
      guard offersTranslation, let onTranslate else { return false }
      onTranslate()
      return true
    }
  }
#endif
