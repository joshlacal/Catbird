#if os(iOS)
import UIKit

/// Scroll position of the first visible thread item, captured before a
/// thread update so `UIKitThreadView` can restore the reader's place after
/// rows are inserted above it.
struct PreciseScrollAnchor {
  let indexPath: IndexPath
  let postId: String
  let contentOffset: CGPoint
  let viewportRelativeY: CGFloat
  let itemFrameY: CGFloat
  let itemHeight: CGFloat
  let visibleHeightInViewport: CGFloat
  let timestamp: TimeInterval
  let displayScale: CGFloat
}
#endif
