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

  /// Expand the vertical touch target gently toward `ControlHeight.minHitTarget` without stealing
  /// taps from adjacent header options or body links.
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    let needed = max(0, ControlHeight.minHitTarget - bounds.height)
    let pad = min(needed / 2, Space.sm)
    return bounds.insetBy(dx: 0, dy: -pad).contains(point)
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
