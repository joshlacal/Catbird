#if os(iOS)
import SwiftUI
import UIKit

// MARK: - Feed Post Reply Indicator View

/// "In reply to @handle" indicator line drawn below the header of a parent post
/// (`reply.grandparentAuthor`) or reposted reply (`reasonRepost` + `reply.parent`).
/// Mirrors `PostView.replyIndicatorView(replyTarget:)` with `.textScale(.secondary)` sizing,
/// `arrow.up.forward.circle` glyph, accented `@handle`, and tap-to-open-profile routing.
final class FeedPostReplyIndicatorView: UIView {
  private let indicator = FeedMetadataHost()
  var onTap: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    indicator.isUserInteractionEnabled = false
    indicator.accessibilityElementsHidden = true
    indicator.frame = bounds
    indicator.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    addSubview(indicator)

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
    let title = Text(AttributedString(content.attributedText))
    indicator.setContent {
      typography.secondary.styled(FeedReplyIndicatorLabel(title: title, color: Color(uiColor: metadataColor)))
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    accessibilityLabel = content.attributedText.string
  }

  func prepareForReuse() {
    onTap = nil
    accessibilityLabel = nil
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
struct FeedReplyIndicatorLabel: View {
  let title: Text
  let color: Color

  var body: some View {
    HStack(spacing: FeedRowMetrics.replyIndicatorSpacing) {
      Image(systemName: "arrow.up.forward.circle")
      title.offset(y: -1)
    }
    .appFont(AppTextRole.body)
    .foregroundStyle(color)
    .textScale(.secondary)
    .lineLimit(1)
  }
}
#endif
