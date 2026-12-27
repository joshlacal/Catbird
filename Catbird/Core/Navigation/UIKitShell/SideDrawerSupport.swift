import SwiftUI

#if os(iOS)
  import UIKit

  final class DrawerPanGestureRecognizer: UIPanGestureRecognizer {
    weak var coordinator: DrawerPanGestureCoordinator?

    static func shouldEnableRecognizer(canRecognize: Bool, isOpenState: Bool) -> Bool {
      canRecognize || isOpenState
    }

    static func allowsSwipeGesture(isEnabled: Bool, isHomeSelected: Bool, isRootView: Bool) -> Bool {
      isEnabled && isHomeSelected && isRootView
    }

    override init(target: Any?, action: Selector?) {
      super.init(target: target, action: action)
      maximumNumberOfTouches = 1
      allowedScrollTypesMask = .all
    }

    override func shouldRequireFailure(of otherGestureRecognizer: UIGestureRecognizer) -> Bool {
      if UIAccessibility.isVoiceOverRunning {
        return true
      }

      if let view = self.view,
        let coordinator = coordinator,
        !coordinator.canRecognizeGesture(in: view)
      {
        return true
      }
      return false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
      super.touchesBegan(touches, with: event)
      if let view = self.view,
        let coordinator = coordinator,
        !coordinator.canRecognizeGesture(in: view)
      {
        self.state = .failed
      }
    }

    // Cancel the gesture when the user is swiping in the "wrong" direction so
    // horizontal swipe actions on feed cells (like / reply) keep working. This
    // mirror logic is load-bearing — do not remove without re-validating that
    // post-row swipe actions still trigger.
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
      super.touchesMoved(touches, with: event)

      guard let view = self.view else { return }
      let rawTranslationX = self.translation(in: view).x
      let isRTL = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
      let directionalX = isRTL ? -rawTranslationX : rawTranslationX

      if let coordinator = coordinator, !coordinator.isDrawerOpen() {
        if directionalX < -10 {
          self.state = .cancelled
          return
        }
      }

      if let coordinator = coordinator, coordinator.isDrawerOpen() {
        if directionalX > 10 {
          self.state = .cancelled
          return
        }
      }
    }
  }

  final class DrawerPanGestureCoordinator: NSObject {
    var onChanged: (CGFloat) -> Void
    var onEnded: (CGFloat, CGFloat) -> Void
    var onCancelled: () -> Void
    var canOpen: () -> Bool
    var isDrawerOpen: () -> Bool

    init(
      onChanged: @escaping (CGFloat) -> Void,
      onEnded: @escaping (CGFloat, CGFloat) -> Void,
      onCancelled: @escaping () -> Void = {},
      canOpen: @escaping () -> Bool,
      isDrawerOpen: @escaping () -> Bool
    ) {
      self.onChanged = onChanged
      self.onEnded = onEnded
      self.onCancelled = onCancelled
      self.canOpen = canOpen
      self.isDrawerOpen = isDrawerOpen
    }

    // periphery:ignore:parameters view
    func canRecognizeGesture(in view: UIView) -> Bool {
      canOpen()
    }

    @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
      let rawTranslationX = gesture.translation(in: gesture.view).x
      let rawVelocityX = gesture.velocity(in: gesture.view).x
      let isRTL = gesture.view?.effectiveUserInterfaceLayoutDirection == .rightToLeft
      let translation = isRTL ? -rawTranslationX : rawTranslationX
      let velocity = isRTL ? -rawVelocityX : rawVelocityX
      handle(
        state: gesture.state,
        translation: translation,
        velocity: velocity
      )
    }

    /// Routes a pan phase to the drawer callbacks. Cancelled and failed pans
    /// always reach `onCancelled`, even when `canOpen()` turned false mid-drag
    /// (tab switch, navigation push): otherwise the live drag offset stays
    /// applied and the scrim keeps blocking the screen.
    func handle(state: UIGestureRecognizer.State, translation: CGFloat, velocity: CGFloat) {
      switch state {
      case .cancelled, .failed:
        onCancelled()
        return
      default:
        break
      }

      guard canOpen() else { return }

      switch state {
      case .changed:
        onChanged(translation)
      case .ended:
        onEnded(translation, velocity)
      default:
        break
      }
    }
  }

  /// Live drag state for `CatbirdSideDrawerController`. Kept as a value type so
  /// the track / settle transitions are unit-testable without hosting the view.
  struct SideDrawerDragState: Equatable, Sendable {
    /// Live drag translation. Positive values move the drawer toward open from
    /// whatever its current resting state is.
    var dragOffset: CGFloat = 0
    var isDragging = false

    /// Applies a live pan translation, clamped toward the closing direction when
    /// the drawer is open and toward the opening direction when it is closed.
    mutating func track(translation: CGFloat, isDrawerOpen: Bool) {
      isDragging = true
      dragOffset = isDrawerOpen ? min(0, translation) : max(0, translation)
    }

    /// Returns to rest. Called when a pan ends, is cancelled or fails, and when
    /// the drawer is dismissed or disabled, so no partial offset survives.
    mutating func settle() {
      isDragging = false
      dragOffset = 0
    }
  }

  /// Tuning for the drawer's dismiss backdrop. The blur is expressed as a
  /// fraction of a full blur (0–1) scrubbed via a paused
  /// `UIViewPropertyAnimator` — the same technique Control Center uses — so the
  /// root content never re-renders while the drawer animates.
  struct ConcentricDrawerBackdropMetrics: Equatable, Sendable {
    var maximumBlurFraction: CGFloat = 1.0
    var maximumScrimOpacity: CGFloat = 0.18

    func blurFraction(for progress: CGFloat) -> CGFloat {
      progress * maximumBlurFraction
    }

    func scrimOpacity(for progress: CGFloat) -> CGFloat {
      progress * maximumScrimOpacity
    }
  }
#endif

// MARK: - Environment Key

extension EnvironmentValues {
  /// True when a view is being rendered inside the side drawer's overlay
  /// surface. Child views can use this to opt out of their own opaque
  /// backgrounds so the drawer's Liquid Glass / material remains visible.
  @Entry var inSideDrawer = false
}
