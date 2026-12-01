#if os(iOS)
import UIKit

// MARK: - Feed Post Repost Banner View

/// Pure UIKit "Reposted by <name>" attribution banner above a native feed row.
/// Mirrors `RepostHeaderView` (`FeedRepostHeader` height 24pt, icon + secondary-scaled text,
/// optional inline verification badge) and opens the reposter's profile on tap.
final class FeedPostRepostBannerView: UIView {
  private let iconView = UIImageView(image: UIImage(systemName: "arrow.2.squarepath"))
  private let label = UILabel()
  private let badgeView = UIImageView()
  private var badgeKind: VerificationBadgeKind?
  private var currentIconFont: UIFont?
  private var currentBadgePointSize: CGFloat = 0

  var onTap: (() -> Void)?

  var labelForTesting: UILabel { label }
  var iconViewForTesting: UIImageView { iconView }
  var badgeViewForTesting: UIImageView { badgeView }

  override init(frame: CGRect) {
    super.init(frame: frame)
    iconView.contentMode = .scaleAspectFit
    iconView.isAccessibilityElement = false

    label.numberOfLines = 1
    label.lineBreakMode = .byTruncatingTail
    label.allowsDefaultTighteningForTruncation = true
    label.isAccessibilityElement = false

    badgeView.contentMode = .scaleAspectFit
    badgeView.isAccessibilityElement = false
    badgeView.isHidden = true

    addSubview(iconView)
    addSubview(label)
    addSubview(badgeView)

    isAccessibilityElement = true
    accessibilityTraits = .button
    addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func configure(
    _ content: NativeFeedRowRepostContent,
    typography: FeedRowTypography,
    metadataColor: UIColor,
    accentColor: UIColor
  ) {
    if currentIconFont !== typography.subheadline {
      currentIconFont = typography.subheadline
      iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: typography.subheadline)
    }
    if iconView.tintColor !== metadataColor {
      iconView.tintColor = metadataColor
    }
    if label.font !== typography.repostText {
      label.font = typography.repostText
    }
    if label.textColor !== metadataColor {
      label.textColor = metadataColor
    }
    if label.text != content.text {
      label.text = content.text
    }

    if let verification = content.verification {
      if badgeKind != verification {
        badgeKind = verification
        badgeView.image = UIImage(systemName: verification.symbolName)
      }
      let badgePointSize = typography.altBadgeRegular.pointSize
      if currentBadgePointSize != badgePointSize {
        currentBadgePointSize = badgePointSize
        badgeView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: badgePointSize)
      }
      if badgeView.tintColor !== accentColor {
        badgeView.tintColor = accentColor
      }
      if badgeView.isHidden { badgeView.isHidden = false }
    } else if !badgeView.isHidden {
      badgeView.isHidden = true
    }

    accessibilityLabel = content.accessibilityLabel
    setNeedsLayout()
  }

  func prepareForReuse() {
    onTap = nil
    accessibilityLabel = nil
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let lead = FeedRowMetrics.repostBannerLeadInset
    let iconSize = iconView.intrinsicContentSize
    let iconW = max(0, iconSize.width)
    let iconH = max(0, iconSize.height)
    iconView.frame = CGRect(
      x: lead,
      y: (bounds.height - iconH) / 2,
      width: iconW,
      height: iconH
    )

    let hasBadge = !badgeView.isHidden
    let badgeSize = hasBadge ? badgeView.intrinsicContentSize : .zero
    let badgeReserved = hasBadge ? (Space.xs + badgeSize.width) : 0
    let textX = iconView.frame.maxX + Space.xs
    let maxTextWidth = max(0, bounds.width - textX - badgeReserved)
    let textFit = label.sizeThatFits(CGSize(width: maxTextWidth, height: bounds.height))
    let textW = min(maxTextWidth, ceil(textFit.width))
    let textH = ceil(textFit.height)
    // Mirrors RepostHeaderView's `.offset(y: -2)` vertical optical alignment.
    label.frame = CGRect(
      x: textX,
      y: (bounds.height - textH) / 2 - Space.hairline,
      width: textW,
      height: textH
    )

    if hasBadge {
      badgeView.frame = CGRect(
        x: label.frame.maxX + Space.xs,
        y: (bounds.height - badgeSize.height) / 2,
        width: badgeSize.width,
        height: badgeSize.height
      )
    }
  }

  /// Expand the vertical touch area to meet `ControlHeight.minHitTarget` (44pt) cleanly without
  /// overlapping the avatar below (`FeedRowMetrics.repostBannerBottom` gap).
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    let needed = max(0, ControlHeight.minHitTarget - bounds.height)
    let bottomPad = min(needed / 2, FeedRowMetrics.repostBannerBottom)
    let topPad = max(0, needed - bottomPad)
    let expanded = CGRect(
      x: bounds.minX,
      y: bounds.minY - topPad,
      width: bounds.width,
      height: bounds.height + topPad + bottomPad
    )
    return expanded.contains(point)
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
