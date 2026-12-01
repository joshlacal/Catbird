#if os(iOS)
import UIKit

// MARK: - Feed Post Header Line View

/// The "name [badge] @handle · time" line of a native feed row. Every label is placed at the
/// frame `FeedRowLayoutEngine` computed and draws with the same fonts, kerning and strings the
/// engine measured, so none of them truncates unless the engine decided the text does not fit:
/// the display name is measured with `typography.name` and no kerning, the handle with
/// `typography.metadata` and `typography.kerning`, and the time (with its "·" prefix) with
/// `typography.metadata` and no kerning.
///
/// The view spans the row's content and takes no touches; taps reach the avatar, the options
/// button and the row itself.
final class FeedPostHeaderLineView: UIView {
  private let nameLabel = UILabel()
  private let handleLabel = UILabel()
  private let timeLabel = UILabel()
  private let badgeView = UIImageView()
  private var pronounsPill: UIView?
  private var pronounsLabel: UILabel?
  private var badgeKind: VerificationBadgeKind?
  private var badgeSymbolSide: CGFloat = 0

  var nameLabelForTesting: UILabel { nameLabel }
  var handleLabelForTesting: UILabel { handleLabel }
  var timeLabelForTesting: UILabel { timeLabel }
  var badgeViewForTesting: UIImageView { badgeView }
  var pronounsLabelForTesting: UILabel? { pronounsLabel }

  /// Custom actions VoiceOver offers on the name element, such as the row's "Open post".
  var nameAccessibilityActions: [UIAccessibilityCustomAction] {
    get { nameLabel.accessibilityCustomActions ?? [] }
    set { nameLabel.accessibilityCustomActions = newValue.isEmpty ? nil : newValue }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    for label in [nameLabel, handleLabel, timeLabel] {
      label.numberOfLines = 1
      addSubview(label)
    }
    nameLabel.lineBreakMode = .byTruncatingTail
    handleLabel.lineBreakMode = .byTruncatingTail
    // The time is sized to fit; clipping loses at most a sub-point sliver where tail truncation
    // would replace the whole text with an ellipsis.
    timeLabel.lineBreakMode = .byClipping
    badgeView.contentMode = .scaleAspectFit
    badgeView.tintColor = .systemBlue
    badgeView.isAccessibilityElement = true
    badgeView.isHidden = true
    handleLabel.isHidden = true
    addSubview(badgeView)
    isUserInteractionEnabled = false
    // `PostHeaderView` reads the badge right after the name. Hidden elements are skipped.
    accessibilityElements = [nameLabel, badgeView, handleLabel, timeLabel]
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  /// - Parameters:
  ///   - originX: The x position of this view's left edge in the coordinate space of `layout`'s
  ///     frames; `0` when the view spans the row's content view.
  ///   - hideVerificationBadges: The user's "hide verification badges" preference. The badge
  ///     is also hidden when `verification` or the layout's badge frame is `nil`.
  func configure(
    _ layout: FeedRowLayout, displayName: String, handle: String, timeText: String,
    timeAccessibilityLabel: String, verification: VerificationBadgeKind?, typography: FeedRowTypography,
    metadataColor: UIColor, originX: CGFloat, hideVerificationBadges: Bool,
    pronouns: String? = nil,
    nameAttributedText: NSAttributedString? = nil,
    handleAttributedText: NSAttributedString? = nil,
    timeAttributedText: NSAttributedString? = nil
  ) {
    configure(
      nameFrame: layout.nameFrame, badgeFrame: layout.badgeFrame, pronounsFrame: layout.pronounsFrame,
      handleFrame: layout.handleFrame, timeFrame: layout.timeFrame, displayName: displayName,
      handle: handle, timeText: timeText, timeAccessibilityLabel: timeAccessibilityLabel,
      verification: verification, pronouns: pronouns, typography: typography,
      metadataColor: metadataColor, origin: CGPoint(x: originX, y: 0),
      hideVerificationBadges: hideVerificationBadges, nameAttributedText: nameAttributedText,
      handleAttributedText: handleAttributedText, timeAttributedText: timeAttributedText)
  }

  /// Configures the header line using explicit frames offset by `origin`, allowing reuse inside
  /// nested containers (such as a parent post section).
  func configure(
    nameFrame: CGRect, badgeFrame: CGRect?, pronounsFrame: CGRect? = nil, handleFrame: CGRect?, timeFrame: CGRect,
    displayName: String, handle: String, timeText: String,
    timeAccessibilityLabel: String, verification: VerificationBadgeKind?, pronouns: String? = nil,
    typography: FeedRowTypography,
    metadataColor: UIColor, origin: CGPoint, hideVerificationBadges: Bool,
    nameAttributedText: NSAttributedString? = nil,
    handleAttributedText: NSAttributedString? = nil,
    timeAttributedText: NSAttributedString? = nil
  ) {
    func local(_ frame: CGRect, _ line: AppLineHeightPlacement?) -> CGRect {
      let frame = frame.offsetBy(dx: -origin.x, dy: -origin.y)
      return line?.labelFrame(textFrame: frame) ?? frame
    }

    nameLabel.attributedText = nameAttributedText ?? NSAttributedString(
      string: displayName,
      attributes: typography.nameHeaderAttributes)
    nameLabel.frame = local(nameFrame, typography.nameLine)

    if let handleFrame {
      handleLabel.attributedText = handleAttributedText ?? NSAttributedString(
        string: handle,
        attributes: Self.attributes(
          font: typography.metadata, kerning: typography.kerning, color: metadataColor,
          paragraphStyle: typography.handleParagraphStyle))
      handleLabel.frame = local(handleFrame, typography.metadataLine)
      if handleLabel.isHidden { handleLabel.isHidden = false }
    } else if !handleLabel.isHidden {
      handleLabel.isHidden = true
    }

    timeLabel.attributedText = timeAttributedText ?? NSAttributedString(
      string: "·  " + timeText,
      attributes: Self.attributes(
        font: typography.metadata, kerning: 0, color: metadataColor,
        paragraphStyle: typography.timeParagraphStyle))
    timeLabel.accessibilityLabel = timeAccessibilityLabel
    timeLabel.frame = local(timeFrame, typography.metadataLine)

    if let badgeFrame, let verification, !hideVerificationBadges {
      if badgeKind != verification || badgeSymbolSide != badgeFrame.height {
        badgeKind = verification
        badgeSymbolSide = badgeFrame.height
        badgeView.image = NativeRowSymbolCache.image(
          systemName: verification.symbolName, pointSize: badgeFrame.height)
        badgeView.accessibilityLabel = verification.accessibilityLabel
      }
      badgeView.frame = local(badgeFrame, nil)
      if badgeView.isHidden { badgeView.isHidden = false }
    } else if !badgeView.isHidden {
      badgeView.isHidden = true
    }

    if let pronounsFrame, let pronouns, !pronouns.isEmpty {
      let (pill, label) = ensurePronounsPill()
      pill.frame = local(pronounsFrame, nil)
      if label.font !== typography.repostText {
        label.font = typography.repostText
      }
      label.textColor = metadataColor.withAlphaComponent(0.9)
      if label.text != pronouns {
        label.text = pronouns
      }
      let padH = FeedRowMetrics.pronounsHorizontalPadding
      let padTop = FeedRowMetrics.pronounsTopPadding
      let padBottom = FeedRowMetrics.pronounsBottomPadding
      label.frame = CGRect(
        x: padH,
        y: padTop,
        width: max(0, pill.bounds.width - padH * 2),
        height: max(0, pill.bounds.height - padTop - padBottom)
      )
      if pill.isHidden {
        pill.isHidden = false
        accessibilityElements = [nameLabel, badgeView, label, handleLabel, timeLabel]
      }
    } else if let pill = pronounsPill, !pill.isHidden {
      pill.isHidden = true
      accessibilityElements = [nameLabel, badgeView, handleLabel, timeLabel]
    }
  }

  private func ensurePronounsPill() -> (UIView, UILabel) {
    if let pronounsPill, let pronounsLabel {
      return (pronounsPill, pronounsLabel)
    }
    let pill = UIView()
    pill.clipsToBounds = true
    pill.applyCatbirdCornerRadius(.md)
    pill.backgroundColor = UIColor.secondaryLabel.withAlphaComponent(0.1)
    pill.isUserInteractionEnabled = false
    pill.isHidden = true

    let label = UILabel()
    label.numberOfLines = 1
    label.lineBreakMode = .byTruncatingTail
    label.isAccessibilityElement = true
    pill.addSubview(label)
    addSubview(pill)

    pronounsPill = pill
    pronounsLabel = label
    return (pill, label)
  }

  /// A header label's attributes. At "Tight" (`paragraphStyle`) they carry the constant line height
  /// and the label's line break mode.
  private static func attributes(
    font: UIFont, kerning: CGFloat, color: UIColor, paragraphStyle: NSParagraphStyle?
  ) -> [NSAttributedString.Key: Any] {
    if let paragraphStyle {
      return [.font: font, .kern: kerning, .foregroundColor: color, .paragraphStyle: paragraphStyle]
    }
    return [.font: font, .kern: kerning, .foregroundColor: color]
  }
}
#endif
