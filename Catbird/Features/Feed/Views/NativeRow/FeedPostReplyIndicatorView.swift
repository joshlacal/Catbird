#if os(iOS)
import UIKit

// MARK: - Feed Post Reply Indicator View

/// Pure UIKit "In reply to @handle" indicator line drawn below the header of a parent post
/// (`reply.grandparentAuthor`) or reposted reply (`reasonRepost` + `reply.parent`).
/// Mirrors `PostView.replyIndicatorView(replyTarget:)` with `.textScale(.secondary)` sizing,
/// `arrow.up.forward.circle` glyph, accented `@handle`, and tap-to-open-profile routing.
final class FeedPostReplyIndicatorView: UIView {
  private let iconView = UIImageView(image: UIImage(systemName: "arrow.up.forward.circle"))
  private let label = UILabel()
  private var currentIconFont: UIFont?
  private var deferredAccessibilityLabel: String?

  var onTap: (() -> Void)?

  var labelForTesting: UILabel { label }
  var iconViewForTesting: UIImageView { iconView }

  override var accessibilityLabel: String? {
    get { deferredAccessibilityLabel ?? super.accessibilityLabel }
    set {
      deferredAccessibilityLabel = newValue
      super.accessibilityLabel = newValue
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    iconView.contentMode = .scaleAspectFit
    iconView.isAccessibilityElement = false

    label.numberOfLines = 1
    label.lineBreakMode = .byTruncatingTail
    label.allowsDefaultTighteningForTruncation = true
    label.isAccessibilityElement = false

    addSubview(iconView)
    addSubview(label)

    isAccessibilityElement = true
    accessibilityTraits = .button
    addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func configure(
    _ content: NativeFeedRowReplyIndicatorContent,
    typography: FeedRowTypography,
    metadataColor: UIColor
  ) {
    if currentIconFont !== typography.repostText {
      currentIconFont = typography.repostText
      iconView.image = NativeRowSymbolCache.image(
        systemName: "arrow.up.forward.circle", font: typography.repostText)
    }
    if iconView.tintColor !== metadataColor {
      iconView.tintColor = metadataColor
    }
    label.attributedText = content.attributedText
    deferredAccessibilityLabel = content.attributedText.string
    setNeedsLayout()
  }

  func prepareForReuse() {
    onTap = nil
    deferredAccessibilityLabel = nil
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let iconSize = iconView.image?.size ?? iconView.intrinsicContentSize
    let iconSide = max(0, min(bounds.height, max(iconSize.width, iconSize.height)))
    let iconW = iconSize.width > 0 ? iconSize.width : iconSide
    let iconH = iconSize.height > 0 ? iconSize.height : iconSide
    iconView.frame = CGRect(
      x: 0,
      y: (bounds.height - iconH) / 2,
      width: iconW,
      height: iconH
    )

    let textX = iconView.frame.maxX + FeedRowMetrics.replyIndicatorSpacing
    let textW = max(0, bounds.width - textX)
    // Mirrors `PostView.replyIndicatorView` `.offset(y: -1)` optical alignment.
    label.frame = CGRect(
      x: textX,
      y: -1,
      width: textW,
      height: bounds.height
    )
  }

  /// Effective touch-target rectangle in local coordinates, expanded to meet
  /// `ControlHeight.minHitTarget` (44×44pt) while staying clear of body text below.
  /// Because the indicator sits directly under the non-interactive header line and behind
  /// `optionsButton` and `textView` in z-order, expanding upward into header space and capping
  /// downward expansion to `FeedRowMetrics.textTop` preserves the full 44×44pt hit target without
  /// stealing taps from body links or the post options button.
  var effectiveHitTargetBounds: CGRect {
    let neededHeight = max(0, ControlHeight.minHitTarget - bounds.height)
    let bottomPad = min(neededHeight / 2, FeedRowMetrics.textTop)
    let topPad = max(0, neededHeight - bottomPad)
    let horizontalPad = max(0, ControlHeight.minHitTarget - bounds.width) / 2
    return CGRect(
      x: bounds.minX - horizontalPad,
      y: bounds.minY - topPad,
      width: bounds.width + horizontalPad * 2,
      height: bounds.height + topPad + bottomPad
    )
  }

  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    effectiveHitTargetBounds.contains(point)
  }

  @objc private func tapped() {
    onTap?()
  }

  override func accessibilityActivate() -> Bool {
    guard let onTap else { return false }
    onTap()
    return true
  }
}
#endif
