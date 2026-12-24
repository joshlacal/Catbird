#if os(iOS)
  import UIKit

  /// Geometry for the four native feed actions. Keep the SwiftUI row's insets and spacing at
  /// normal widths, giving up gaps and then padding before shrinking any touch target.
  struct FeedActionBarLayout {
    private let bounds: CGRect
    private let isRTL: Bool
    private let leading: CGFloat
    private let trailing: CGFloat
    private let spacing: CGFloat
    private let shareWidth: CGFloat
    private let slotWidth: CGFloat

    init(bounds: CGRect, isRTL: Bool) {
      self.bounds = bounds
      self.isRTL = isRTL
      shareWidth = min(ControlHeight.minHitTarget, bounds.width / 4)
      let slack = max(0, bounds.width - 4 * ControlHeight.minHitTarget)
      leading = min(3, slack / 2)
      trailing = min(Space.md, slack - leading)
      spacing = min(Space.sm, (slack - leading - trailing) / 3)
      slotWidth = (bounds.width - leading - trailing - shareWidth - 3 * spacing) / 3
    }

    var shareFrame: CGRect {
      frame(offset: bounds.width - trailing - shareWidth, width: shareWidth)
    }

    func actionFrame(at index: Int, fittingWidth: CGFloat) -> CGRect {
      frame(offset: leading + CGFloat(index) * (slotWidth + spacing), width: min(slotWidth, fittingWidth))
    }

    private func frame(offset: CGFloat, width: CGFloat) -> CGRect {
      CGRect(
        x: isRTL ? bounds.maxX - offset - width : bounds.minX + offset,
        y: bounds.midY - ControlHeight.minHitTarget / 2,
        width: width,
        height: ControlHeight.minHitTarget
      )
    }
  }
#endif
