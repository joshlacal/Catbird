#if os(iOS)
import UIKit

/// UIKit counterpart of `Motion`: runs view changes on the same semantic intents
/// (`docs/brand/05-motion.md`), flattening springs under Reduce Motion exactly as
/// `MotionIntent.animation(reduceMotion:)` does for SwiftUI.
@MainActor
enum CatbirdUIMotion {
  /// Timing for one intent. Springs carry a damping ratio; Reduce Motion turns
  /// every intent into a short non-overshooting ease-out.
  struct Timing: Equatable, Sendable {
    let duration: TimeInterval
    /// `nil` means a plain ease-out curve.
    let dampingRatio: CGFloat?
  }

  static func timing(_ intent: MotionIntent, reduceMotion: Bool) -> Timing {
    if reduceMotion {
      switch intent {
      case .instant, .gesture: return Timing(duration: 0.15, dampingRatio: nil)
      case .enter: return Timing(duration: 0.22, dampingRatio: nil)
      case .exit: return Timing(duration: 0.18, dampingRatio: nil)
      case .emphasis: return Timing(duration: 0.20, dampingRatio: nil)
      }
    }
    switch intent {
    case .instant: return Timing(duration: 0.15, dampingRatio: 1)
    case .enter: return Timing(duration: 0.35, dampingRatio: 0.85)
    case .exit: return Timing(duration: 0.22, dampingRatio: nil)
    case .emphasis: return Timing(duration: 0.4, dampingRatio: 0.65)
    case .gesture: return Timing(duration: 0.15, dampingRatio: 0.86)
    }
  }

  /// Animates `changes` with the intent's timing. `animated: false` applies the
  /// changes immediately and still calls `completion`.
  static func animate(
    _ intent: MotionIntent,
    animated: Bool = true,
    changes: @escaping @MainActor () -> Void,
    completion: (@MainActor () -> Void)? = nil
  ) {
    guard animated, UIView.areAnimationsEnabled else {
      changes()
      completion?()
      return
    }
    let timing = timing(intent, reduceMotion: UIAccessibility.isReduceMotionEnabled)
    let animator: UIViewPropertyAnimator
    if let damping = timing.dampingRatio {
      animator = UIViewPropertyAnimator(duration: timing.duration, dampingRatio: damping) {
        MainActor.assumeIsolated { changes() }
      }
    } else {
      animator = UIViewPropertyAnimator(duration: timing.duration, curve: .easeOut) {
        MainActor.assumeIsolated { changes() }
      }
    }
    animator.isUserInteractionEnabled = true
    if let completion {
      animator.addCompletion { _ in
        MainActor.assumeIsolated { completion() }
      }
    }
    animator.startAnimation()
  }
}
#endif
