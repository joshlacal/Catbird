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
  private var automationBadgeView: UIImageView?
  private var automationBadgeSide: CGFloat = 0
  private var pronounsLabel: UILabel?
  private var lastPronounsText: String?
  private var lastPronounsTypographyKey: Int?
  private var lastPronounsColor: UIColor?
  private var badgeKind: VerificationBadgeKind?
  private var badgeSymbolSide: CGFloat = 0
  private struct HeaderAccessibilityShape: Equatable {
      let hasBadge: Bool
      let hasHandle: Bool
    let hasPronouns: Bool
    let hasLeadingAutomation: Bool
    let hasTrailingAutomation: Bool
  }
  private var lastHeaderAccessibilityShape = HeaderAccessibilityShape(
      hasBadge: false, hasHandle: false, hasPronouns: false,
      hasLeadingAutomation: false, hasTrailingAutomation: false)
  private var appliedNameText: NSAttributedString?
  private var appliedHandleText: NSAttributedString?
  private var appliedTimeText: NSAttributedString?
  private var lastTimeAccessibilityLabel: String?

  var nameLabelForTesting: UILabel { nameLabel }
  var handleLabelForTesting: UILabel { handleLabel }
  var timeLabelForTesting: UILabel { timeLabel }
  var badgeViewForTesting: UIImageView { badgeView }
  var automationBadgeViewForTesting: UIImageView? { automationBadgeView }
  var pronounsLabelForTesting: UIView? { pronounsLabel }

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
      badgeView.isAccessibilityElement = false
    badgeView.isHidden = true
      handleLabel.isAccessibilityElement = false
    handleLabel.isHidden = true
    addSubview(badgeView)
    isUserInteractionEnabled = false
      // `PostHeaderView` reads the badge right after the name. Only visible elements are included.
      accessibilityElements = [nameLabel, timeLabel]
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
    isAutomated: Bool = false,
    pronouns: String? = nil,
    nameAttributedText: NSAttributedString? = nil,
    handleAttributedText: NSAttributedString? = nil,
    timeAttributedText: NSAttributedString? = nil
  ) {
    configure(
      nameFrame: layout.nameFrame, badgeFrame: layout.badgeFrame,
      automationBadgeFrame: layout.automationBadgeFrame, pronounsFrame: layout.pronounsFrame,
      handleFrame: layout.handleFrame, timeFrame: layout.timeFrame, displayName: displayName,
      handle: handle, timeText: timeText, timeAccessibilityLabel: timeAccessibilityLabel,
      verification: verification, isAutomated: isAutomated, pronouns: pronouns, typography: typography,
      metadataColor: metadataColor, origin: CGPoint(x: originX, y: 0),
      hideVerificationBadges: hideVerificationBadges, nameAttributedText: nameAttributedText,
      handleAttributedText: handleAttributedText, timeAttributedText: timeAttributedText)
  }

  /// Configures the header line using explicit frames offset by `origin`, allowing reuse inside
  /// nested containers (such as a parent post section).
  func configure(
    nameFrame: CGRect, badgeFrame: CGRect?, automationBadgeFrame: CGRect? = nil,
    pronounsFrame: CGRect? = nil, handleFrame: CGRect?, timeFrame: CGRect,
    displayName: String, handle: String, timeText: String,
    timeAccessibilityLabel: String, verification: VerificationBadgeKind?, isAutomated: Bool = false,
    pronouns: String? = nil,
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

      let resolvedNameFrame = local(nameFrame, typography.nameLine)
      if nameLabel.frame != resolvedNameFrame {
        nameLabel.frame = resolvedNameFrame
      }
    let resolvedName = nameAttributedText ?? NSAttributedString(
      string: displayName,
      attributes: typography.nameHeaderAttributes)
    if appliedNameText !== resolvedName {
      appliedNameText = resolvedName
      nameLabel.attributedText = resolvedName
    }

      let hasHandle: Bool
    if let handleFrame {
        let resolvedHandleFrame = local(handleFrame, typography.metadataLine)
        if handleLabel.frame != resolvedHandleFrame {
          handleLabel.frame = resolvedHandleFrame
        }
      let resolvedHandle = handleAttributedText ?? NSAttributedString(
        string: handle,
        attributes: Self.attributes(
          font: typography.metadata, kerning: typography.kerning, color: metadataColor,
          paragraphStyle: typography.handleParagraphStyle))
      if appliedHandleText !== resolvedHandle {
        appliedHandleText = resolvedHandle
        handleLabel.attributedText = resolvedHandle
      }
        if !handleLabel.isAccessibilityElement { handleLabel.isAccessibilityElement = true }
      if handleLabel.isHidden { handleLabel.isHidden = false }
        hasHandle = true
      } else {
        if appliedHandleText != nil {
          appliedHandleText = nil
          handleLabel.attributedText = nil
        }
        if handleLabel.isAccessibilityElement { handleLabel.isAccessibilityElement = false }
        if !handleLabel.isHidden { handleLabel.isHidden = true }
        hasHandle = false
      }

      let resolvedTimeFrame = local(timeFrame, typography.metadataLine)
      if timeLabel.frame != resolvedTimeFrame {
        timeLabel.frame = resolvedTimeFrame
      }
    let resolvedTime = timeAttributedText ?? NSAttributedString(
      string: "·  " + timeText,
      attributes: Self.attributes(
        font: typography.metadata, kerning: 0, color: metadataColor,
        paragraphStyle: typography.timeParagraphStyle))
    if appliedTimeText !== resolvedTime {
      appliedTimeText = resolvedTime
      timeLabel.attributedText = resolvedTime
    }
    if lastTimeAccessibilityLabel != timeAccessibilityLabel {
      lastTimeAccessibilityLabel = timeAccessibilityLabel
      timeLabel.accessibilityLabel = timeAccessibilityLabel
    }

      let hasBadge: Bool
    if let badgeFrame, let verification, !hideVerificationBadges {
      if badgeKind != verification || badgeSymbolSide != badgeFrame.height {
        badgeKind = verification
        badgeSymbolSide = badgeFrame.height
        badgeView.image = NativeRowSymbolCache.image(
          systemName: verification.symbolName, pointSize: badgeFrame.height)
      }
        if badgeView.accessibilityLabel != verification.accessibilityLabel {
          badgeView.accessibilityLabel = verification.accessibilityLabel
        }
        if !badgeView.isAccessibilityElement { badgeView.isAccessibilityElement = true }
      let resolvedBadgeFrame = local(badgeFrame, nil)
      if badgeView.frame != resolvedBadgeFrame {
        badgeView.frame = resolvedBadgeFrame
      }
      if badgeView.isHidden { badgeView.isHidden = false }
        hasBadge = true
      } else {
        if badgeView.image != nil {
          badgeView.image = nil
          badgeKind = nil
        }
        if badgeView.accessibilityLabel != nil { badgeView.accessibilityLabel = nil }
        if badgeView.isAccessibilityElement { badgeView.isAccessibilityElement = false }
        if !badgeView.isHidden { badgeView.isHidden = true }
        hasBadge = false
      }

    let hasAutomation: Bool
    if let automationBadgeFrame, isAutomated {
      let badge = ensureAutomationBadgeView()
      if automationBadgeSide != automationBadgeFrame.height {
        automationBadgeSide = automationBadgeFrame.height
        badge.image = NativeRowSymbolCache.automationBadgeImage(side: automationBadgeFrame.height)
      }
      if badge.tintColor !== metadataColor {
        badge.tintColor = metadataColor
      }
      let resolvedAutoFrame = local(automationBadgeFrame, nil)
      if badge.frame != resolvedAutoFrame {
        badge.frame = resolvedAutoFrame
      }
      if badge.isHidden { badge.isHidden = false }
      hasAutomation = true
    } else {
      if let badge = automationBadgeView, !badge.isHidden {
        badge.isHidden = true
      }
      hasAutomation = false
    }

    let hasPronouns: Bool
    if let pronounsFrame, let pronouns, !pronouns.isEmpty {
      let label = ensurePronounsLabel()
      if lastPronounsText != pronouns
        || lastPronounsTypographyKey != typography.generationKey
        || lastPronounsColor !== metadataColor {
        lastPronounsText = pronouns
        lastPronounsTypographyKey = typography.generationKey
        lastPronounsColor = metadataColor
          label.attributedText = NSAttributedString(
            string: pronouns,
            attributes: [
              .font: typography.secondaryBody,
              .kern: typography.secondaryBodyKerning,
              .foregroundColor: metadataColor.withAlphaComponent(0.9)
            ])
        label.accessibilityLabel = pronouns
      }
        // The layout gives the pronouns their place along the line; vertically they sit on the
        // display name's baseline, like the handle, rather than centered in the taller name line.
        let resolvedFrame = baselineAlignedFrame(
          for: label, in: local(pronounsFrame, nil), baseline: Self.baselineY(of: nameLabel))
        if label.frame != resolvedFrame {
          label.frame = resolvedFrame
        }
      if label.isHidden { label.isHidden = false }
      hasPronouns = true
    } else {
      if let label = pronounsLabel, !label.isHidden {
        label.isHidden = true
      }
      hasPronouns = false
    }

    let a11yShape = HeaderAccessibilityShape(
        hasBadge: hasBadge,
        hasHandle: hasHandle,
      hasPronouns: hasPronouns,
      hasLeadingAutomation: hasAutomation && !displayName.isEmpty,
      hasTrailingAutomation: hasAutomation && displayName.isEmpty)
    if a11yShape != lastHeaderAccessibilityShape {
      lastHeaderAccessibilityShape = a11yShape
        var elements: [UIView] = [nameLabel]
        if a11yShape.hasBadge {
          elements.append(badgeView)
        }
      if a11yShape.hasLeadingAutomation, let automationBadgeView {
        elements.append(automationBadgeView)
      }
      if a11yShape.hasPronouns, let pronounsLabel {
        elements.append(pronounsLabel)
      }
        if a11yShape.hasHandle {
          elements.append(handleLabel)
        }
      if a11yShape.hasTrailingAutomation, let automationBadgeView {
        elements.append(automationBadgeView)
      }
      elements.append(timeLabel)
      accessibilityElements = elements
    }
  }

  private func ensureAutomationBadgeView() -> UIImageView {
    if let automationBadgeView { return automationBadgeView }
    let view = UIImageView()
    view.contentMode = .scaleAspectFit
    view.isAccessibilityElement = true
    view.accessibilityLabel = AutomationBadge.accessibilityLabel
    view.isHidden = true
    addSubview(view)
    automationBadgeView = view
    return view
  }

    /// `frame` moved vertically so `label`'s one line of text has its baseline at `baseline`, and as
    /// tall as that line. Without a baseline to follow, `frame` is returned unchanged.
    private func baselineAlignedFrame(for label: UILabel, in frame: CGRect, baseline: CGFloat?) -> CGRect {
      guard let baseline, let font = Self.firstFont(of: label.attributedText) else { return frame }
      let textHeight = label.textRect(
        forBounds: CGRect(x: 0, y: 0, width: frame.width, height: .greatestFiniteMagnitude),
        limitedToNumberOfLines: 1
      ).height
      let scale = max(1, traitCollection.displayScale)
      let top = ((baseline - font.ascender) * scale).rounded() / scale
      return CGRect(x: frame.minX, y: top, width: frame.width, height: textHeight)
    }

    /// The y, in this view, of a one-line label's baseline as `UILabel` draws it: its text rect is
    /// centered in its frame, and the baseline lies `lineHeight + descender` below the rect's top at a
    /// constant line height (TextKit's first baseline), or `ascender` below it otherwise.
    private static func baselineY(of label: UILabel) -> CGFloat? {
      guard let text = label.attributedText, let font = firstFont(of: text) else { return nil }
      let frame = label.frame
      let textHeight = label.textRect(
        forBounds: CGRect(origin: .zero, size: frame.size), limitedToNumberOfLines: 1
      ).height
      let textTop = frame.minY + (frame.height - textHeight) / 2
      if let line = AppLineHeightPlacement(of: text) {
        return textTop + line.lineHeight + font.descender
      }
      return textTop + font.ascender
    }

    private static func firstFont(of text: NSAttributedString?) -> UIFont? {
      guard let text, text.length > 0 else { return nil }
      return text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
    }

    private func ensurePronounsLabel() -> UILabel {
    if let pronounsLabel { return pronounsLabel }
    let label = UILabel()
    label.numberOfLines = 1
    label.lineBreakMode = .byTruncatingTail
    label.isAccessibilityElement = true
    label.isUserInteractionEnabled = false
    label.isHidden = true
    addSubview(label)
    pronounsLabel = label
    return label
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
