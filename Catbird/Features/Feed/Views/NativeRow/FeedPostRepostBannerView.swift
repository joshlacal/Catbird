#if os(iOS)
import UIKit

// MARK: - Feed Post Repost Banner View

/// Pure UIKit "Reposted by <name>" attribution banner above a native feed row.
  /// Also draws the "Pinned" line, which has the same size and is no button.
/// Mirrors `RepostHeaderView` (`FeedRepostHeader` height 24pt, icon + secondary-scaled text,
/// optional inline verification badge) and opens the reposter's profile on tap.
final class FeedPostRepostBannerView: UIView {
  private let iconView = UIImageView()
  private let label = UILabel()
  private let badgeView = UIImageView()
  private var badgeKind: VerificationBadgeKind?
  private var currentIconFont: UIFont?
    private var currentSymbolName = ""
  private var currentBadgePointSize: CGFloat = 0
  private var currentTypography: FeedRowTypography?
  private var currentText = ""
  private var appliedText: NSAttributedString?
  private var needsContentLayout = false
  private var lastLaidOutBounds: CGSize = .zero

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
    let typographyChanged = currentTypography?.generationKey != typography.generationKey
    let textChanged = currentText != content.text
    currentTypography = typography
    currentText = content.text

      if currentIconFont !== typography.subheadline || currentSymbolName != content.symbolName {
      currentIconFont = typography.subheadline
        currentSymbolName = content.symbolName
        iconView.image = NativeRowSymbolCache.image(systemName: content.symbolName, font: typography.subheadline)
      needsContentLayout = true
    }
    if iconView.tintColor !== metadataColor {
      iconView.tintColor = metadataColor
    }

    if let prebuilt = content.attributedText {
      if appliedText !== prebuilt {
        appliedText = prebuilt
        label.attributedText = prebuilt
        needsContentLayout = true
      }
    } else {
      let attrs: [NSAttributedString.Key: Any] = [
        .font: typography.secondaryBody,
        .kern: typography.secondaryBodyKerning,
        .foregroundColor: metadataColor,
      ]
      let built = NSAttributedString(string: content.text, attributes: attrs)
      appliedText = built
      label.attributedText = built
      needsContentLayout = true
    }

    if let verification = content.verification {
      let badgePointSize = typography.altBadgeRegular.pointSize
      if badgeKind != verification || currentBadgePointSize != badgePointSize {
        badgeKind = verification
        currentBadgePointSize = badgePointSize
        badgeView.image = NativeRowSymbolCache.image(
          systemName: verification.symbolName, pointSize: badgePointSize)
        needsContentLayout = true
      }
      if badgeView.tintColor !== accentColor {
        badgeView.tintColor = accentColor
      }
      if badgeView.isHidden {
        badgeView.isHidden = false
        needsContentLayout = true
      }
    } else if !badgeView.isHidden {
      badgeView.isHidden = true
      needsContentLayout = true
    }

    accessibilityLabel = content.accessibilityLabel
      // A line that opens no profile takes no touches, so a tap on it opens the post.
      isUserInteractionEnabled = content.reposterDID != nil
      accessibilityTraits = content.reposterDID == nil ? .staticText : .button
    if typographyChanged || textChanged || needsContentLayout {
      needsContentLayout = true
      setNeedsLayout()
    }
  }

  func prepareForReuse() {
    onTap = nil
    accessibilityLabel = nil
    currentText = ""
    needsContentLayout = false
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard needsContentLayout || bounds.size != lastLaidOutBounds else { return }
    needsContentLayout = false
    lastLaidOutBounds = bounds.size

    let lead = FeedRowMetrics.repostBannerLeadInset
    let iconSize = iconView.image?.size ?? iconView.intrinsicContentSize
    let iconW = max(0, iconSize.width)
    let iconH = max(0, iconSize.height)
    let iconFrame = CGRect(
      x: lead,
      y: (bounds.height - iconH) / 2,
      width: iconW,
      height: iconH
    )
    if iconView.frame != iconFrame {
      iconView.frame = iconFrame
    }

    let hasBadge = !badgeView.isHidden
    let badgeSize = hasBadge ? (badgeView.image?.size ?? badgeView.intrinsicContentSize) : .zero
    let badgeReserved = hasBadge ? (Space.xs + badgeSize.width) : 0
    let textX = iconFrame.maxX + Space.xs
    let maxTextWidth = max(0, bounds.width - textX - badgeReserved)
    let measuredW: CGFloat
    let textH: CGFloat
    if let currentTypography {
      measuredW = currentTypography.singleLineSecondaryBodyWidth(currentText)
      textH = ceil(currentTypography.secondaryBody.lineHeight)
    } else {
      let textFit = label.sizeThatFits(CGSize(width: maxTextWidth, height: bounds.height))
      measuredW = ceil(textFit.width)
      textH = ceil(textFit.height)
    }
    let textW = min(maxTextWidth, measuredW)
    // Mirrors RepostHeaderView's `.offset(y: -Space.hairline)` vertical optical alignment.
    let labelFrame = CGRect(
      x: textX,
      y: (bounds.height - textH) / 2 - Space.hairline,
      width: textW,
      height: textH
    )
    if label.frame != labelFrame {
      label.frame = labelFrame
    }

    if hasBadge {
      let badgeFrame = CGRect(
        x: labelFrame.maxX + Space.xs,
        y: badgeOriginY(badgeSize: badgeSize, labelFrame: labelFrame),
        width: badgeSize.width,
        height: badgeSize.height
      )
      if badgeView.frame != badgeFrame {
        badgeView.frame = badgeFrame
      }
    }
  }

  /// Top of the verification badge, chosen so the badge glyph is centered on the cap-height
  /// midline of the name text. The label sits `Space.hairline` above the bar's center, so
  /// centering the badge on the bar instead left it visibly low beside the name.
  private func badgeOriginY(badgeSize: CGSize, labelFrame: CGRect) -> CGFloat {
    let labelFont: UIFont? = label.font
    guard let font = currentTypography?.secondaryBody ?? labelFont else {
      return (bounds.height - badgeSize.height) / 2
    }
    // A single-line UILabel centers its line box vertically in its frame.
    let baselineY = labelFrame.minY + (labelFrame.height - font.lineHeight) / 2 + font.ascender
    let capMidlineY = baselineY - font.capHeight / 2
    // Symbol images carry padding around the glyph; center the glyph, not the padded box.
    let insets = badgeView.image?.alignmentRectInsets ?? .zero
    let glyphHeight = max(0, badgeSize.height - insets.top - insets.bottom)
    let originY = capMidlineY - glyphHeight / 2 - insets.top
    let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 1
    return (originY * scale).rounded() / scale
  }

  /// Effective touch-target rectangle in local coordinates, expanded to meet
  /// `ControlHeight.minHitTarget` (44×44pt) while staying inside the cell's top bound
  /// (`frame.minY`). Because `repostBannerView` sits below `avatarView` and `optionsButton` in
  /// z-order and above the non-interactive header line, shifting any overflow downward keeps the
  /// full 44pt target reachable without stealing taps from the avatar or options button.
  var effectiveHitTargetBounds: CGRect {
    let neededHeight = max(0, ControlHeight.minHitTarget - bounds.height)
    let availableAbove = superview != nil ? max(0, frame.minY) : neededHeight / 2
    let topPad = min(neededHeight / 2, availableAbove)
    let bottomPad = max(0, neededHeight - topPad)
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
