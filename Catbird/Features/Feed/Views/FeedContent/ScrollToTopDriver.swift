#if os(iOS)
import UIKit

/// Brings a self-sizing collection view to its real top.
///
/// A list layout gives every row it has not displayed yet a small estimated height. When a row is
/// measured above the viewport, UIKit keeps the visible content still by moving `contentOffset` by
/// the difference, and it moves a running scroll animation by the same amount. One animated
/// `setContentOffset` to the top therefore ends short by however much the rows it crossed grew,
/// and each further tap gets only a little closer.
///
/// The driver avoids crossing unmeasured rows. From far away it jumps to the top without
/// animation, lets the first screen measure itself there, steps back down a short distance over
/// those measured rows, and animates only that last stretch. Each time an animation ends it checks
/// where the content really is and continues until the top is reached.
@MainActor
final class ScrollToTopDriver {
  /// Farther than this many viewport heights from the top, the scroll jumps instead of animating
  /// the whole distance.
  static let jumpThresholdInViewports: CGFloat = 1.5
  /// The stretch, in viewport heights, that is still animated after a jump.
  static let animatedLeadInViewports: CGFloat = 0.5
  /// After this many animated passes the driver snaps to the top without animation.
  static let maxAnimatedPasses = 3
  /// UIKit does not report an animation that another offset change replaced, so a pass that has
  /// not reported back by then is checked anyway.
  static let passTimeout: Duration = .milliseconds(700)

  private weak var collectionView: UICollectionView?
  private var passes = 0
  private var watchdog: Task<Void, Never>?
  private(set) var isActive = false

  /// Starts a scroll to the top, replacing one that is already running.
  func start(in collectionView: UICollectionView) {
    cancel()
    self.collectionView = collectionView
    isActive = true
    advance()
  }

  /// Call from `scrollViewDidEndScrollingAnimation`.
  func scrollingAnimationDidEnd() {
    guard isActive else { return }
    advance()
  }

  /// Call when the person takes over the scroll view or the content is replaced.
  func cancel() {
    watchdog?.cancel()
    watchdog = nil
    isActive = false
    passes = 0
  }

  static func distanceFromTop(in collectionView: UICollectionView) -> CGFloat {
    collectionView.contentOffset.y + collectionView.adjustedContentInset.top
  }

  private func advance() {
    watchdog?.cancel()
    watchdog = nil
    guard let collectionView, collectionView.window != nil else { return cancel() }

    collectionView.layoutIfNeeded()
    let distance = Self.distanceFromTop(in: collectionView)
    if distance < -0.5 {
      // A large-title expansion during an animated pass can overshoot above top and leave the
      // refresh control partly exposed; clamp back to the true top when our own pass overshot.
      if passes > 0, !collectionView.isTracking, !collectionView.isDragging {
        snapToTop(in: collectionView)
      }
      return cancel()
    }
    guard distance > 0.5 else { return cancel() }
    guard passes < Self.maxAnimatedPasses, !UIAccessibility.isReduceMotionEnabled else {
      snapToTop(in: collectionView)
      return cancel()
    }
    passes += 1

    let viewport = collectionView.bounds.height
    if viewport > 0, distance > viewport * Self.jumpThresholdInViewports {
      UIView.performWithoutAnimation {
        // Measure the first screen at the top, then step back down over rows that are now exact.
        snapToTop(in: collectionView)
        setDistanceFromTop(viewport * Self.animatedLeadInViewports, in: collectionView)
      }
    }

    let top = CGPoint(
      x: -collectionView.adjustedContentInset.left, y: -collectionView.adjustedContentInset.top)
    guard abs(collectionView.contentOffset.y - top.y) > 0.5 else { return cancel() }
    collectionView.setContentOffset(top, animated: true)

    let pass = passes
    watchdog = Task { @MainActor [weak self] in
      guard (try? await Task.sleep(for: Self.passTimeout)) != nil else { return }
      guard let self, self.isActive, self.passes == pass else { return }
      self.advance()
    }
  }

  /// Resolves unmeasured top rows in place so the offset settles at the true top even when
  /// row self-sizing shifts `contentOffset.y` during layout.
  private func snapToTop(in collectionView: UICollectionView) {
    for _ in 0..<3 {
      setDistanceFromTop(0, in: collectionView)
      if Self.distanceFromTop(in: collectionView) <= 0.5 { break }
    }
  }

  private func setDistanceFromTop(_ distance: CGFloat, in collectionView: UICollectionView) {
    let inset = collectionView.adjustedContentInset
    let maxOffsetY = max(
      -inset.top, collectionView.contentSize.height - collectionView.bounds.height + inset.bottom)
    collectionView.setContentOffset(
      CGPoint(x: -inset.left, y: min(maxOffsetY, distance - inset.top)), animated: false)
    collectionView.layoutIfNeeded()
  }
}
#endif
