#if os(iOS)
import UIKit

/// UIKit counterpart of `Motion`: runs view changes on the same semantic intents
/// (`docs/brand/05-motion.md`), flattening springs under Reduce Motion exactly as
/// `MotionIntent.animation(reduceMotion:)` does for SwiftUI.
@MainActor
enum CatbirdUIMotion {
  private static var appReduceMotionEnabled = false
  private static var appPrefersCrossfadeEnabled = false

  /// Effective Reduce Motion state combining system `UIAccessibility.isReduceMotionEnabled`
  /// with the in-app accessibility policy synchronized from `AppSettings`.
  static var isReduceMotionEnabled: Bool {
    AccessibilityAccommodationPolicy.isEnabled(
      system: UIAccessibility.isReduceMotionEnabled,
      app: appReduceMotionEnabled
    )
  }

  /// Effective Prefer Crossfade state combining system and in-app policy.
  static var prefersCrossfade: Bool {
    isReduceMotionEnabled
      && AccessibilityAccommodationPolicy.isEnabled(
        system: UIAccessibility.prefersCrossFadeTransitions,
        app: appPrefersCrossfadeEnabled
      )
  }

  /// Synchronizes the in-app accessibility policy into the UIKit motion bridge.
  static func updateAccessibilityPolicy(_ policy: CatbirdAccessibilityPolicy) {
    appReduceMotionEnabled = policy.reduceMotion
    appPrefersCrossfadeEnabled = policy.prefersCrossfade
  }

  /// Resets the in-app override back to system defaults.
  static func resetAccessibilityPolicy() {
    updateAccessibilityPolicy(.systemDefault)
  }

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

  /// The chat transcript's row spring. Appended rows, the neighbours they push
  /// and the bottom glide share it so they read as one motion; Reduce Motion
  /// flattens it to a short ease-out with no overshoot.
  static func transcriptTiming(reduceMotion: Bool) -> Timing {
    reduceMotion
      ? Timing(duration: 0.22, dampingRatio: nil)
      : Timing(duration: 0.38, dampingRatio: 0.84)
  }

  /// Animates `changes` with the intent's timing. `animated: false` applies the
  /// changes immediately and still calls `completion`.
  static func animate(
    _ intent: MotionIntent,
    animated: Bool = true,
    changes: @escaping @MainActor () -> Void,
    completion: (@MainActor () -> Void)? = nil
  ) {
    animate(
      timing: timing(intent, reduceMotion: isReduceMotionEnabled),
      animated: animated,
      changes: changes,
      completion: completion
    )
  }

  /// Animates `changes` with an explicit timing from this type.
  static func animate(
    timing: Timing,
    animated: Bool = true,
    changes: @escaping @MainActor () -> Void,
    completion: (@MainActor () -> Void)? = nil
  ) {
    guard animated, UIView.areAnimationsEnabled else {
      changes()
      completion?()
      return
    }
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
