#if os(iOS)
import SwiftUI
import UIKit

// MARK: - Feed Post Repost Banner View

/// "Reposted by <name>" attribution banner above a native feed row.
/// Mirrors `RepostHeaderView` (`FeedRepostHeader` height 24pt, icon + secondary-scaled text,
/// optional inline verification badge) and opens the reposter's profile on tap.
final class FeedPostRepostBannerView: UIView {
  private let header = FeedMetadataHost()
  var onTap: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    header.isUserInteractionEnabled = false
    header.accessibilityElementsHidden = true
    header.frame = bounds
    header.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    addSubview(header)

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
    let badge = content.verification.map {
      Text(Image(systemName: $0.symbolName)).foregroundColor(Color(uiColor: accentColor))
    }
    let title = RepostHeaderLabel.title(name: content.reposterName, badge: badge)
    header.setContent {
      typography.secondary.styled(RepostHeaderLabel(
        title: title, metadataColor: Color(uiColor: metadataColor), accessibilityTitle: content.accessibilityLabel))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    accessibilityLabel = content.accessibilityLabel
  }

  func prepareForReuse() {
    onTap = nil
    accessibilityLabel = nil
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
