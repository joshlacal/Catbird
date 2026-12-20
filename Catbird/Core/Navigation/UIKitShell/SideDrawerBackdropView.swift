#if os(iOS)
  import CatbirdShared
  import SwiftUI
  import UIKit

  /// A drag scrubs a live effect. At rest the drawer must never depend on that
  /// animator, or on the presentation state of a previous open/close animation.
  @MainActor
  final class SideDrawerBackdropView: UIView {
    private let metrics = ConcentricDrawerBackdropMetrics()
    private let scrim = UIView()
    private var transition: UInt64 = 0
    private var fraction: CGFloat = 0
    private var isAnimatingBlurSettle = false
    private(set) var blur: ProgressiveBlurUIView?

    override init(frame: CGRect) {
      super.init(frame: frame)
      backgroundColor = .clear
      isOpaque = false
      scrim.isUserInteractionEnabled = false
      scrim.frame = bounds
      scrim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      addSubview(scrim)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func interrupt() {
      transition &+= 1
      isAnimatingBlurSettle = false
      blur?.pauseForInteractiveScrub()
    }

    func settle(
      open: Bool,
      animated: Bool,
      changes: @escaping @MainActor () -> Void,
      onSettled: (@MainActor () -> Void)? = nil
    ) {
      interrupt()
      let revision = transition
      let shouldAnimate = animated && window != nil
      let intent: MotionIntent = open ? .enter : .exit
      if shouldAnimate {
        isAnimatingBlurSettle = true
      }
      CatbirdUIMotion.animate(
        intent, animated: shouldAnimate,
        changes: {
          changes()
          self.isAnimatingBlurSettle = false
          if shouldAnimate {
            let targetFraction = self.fraction
            if self.blur == nil && targetFraction > 0 {
              self.installBlur(at: 0)
            }
            self.blur?.animateSettle(to: targetFraction, intent: intent, animated: true)
          }
        },
        completion: { [weak self] in
          guard let self, self.transition == revision else { return }
          // Install a fresh static surface beneath the outgoing blur before removing it
          // so there is never an unblurred frame at settle completion.
          UIView.performWithoutAnimation {
            let previousBlur = self.blur
            if self.fraction > 0 {
              self.installBlur(at: self.fraction)
            } else {
              self.blur = nil
            }
            previousBlur?.removeFromSuperview()
          }
          onSettled?()
        }
      )
      isAnimatingBlurSettle = false
    }

    func update(progress: CGFloat, environment: CatbirdShellEnvironment) {
      let opaque =
        environment.accessibilityReduceTransparency || UIAccessibility.isReduceTransparencyEnabled
        || environment.catbirdTheme.isTrueBlack
      fraction = opaque ? 0 : metrics.blurFraction(for: progress)
      if !isAnimatingBlurSettle {
        if let blur {
          blur.fraction = fraction
        } else if fraction > 0 {
          installBlur(at: fraction)
        }
      }
      scrim.backgroundColor =
        opaque
        ? UIColor(environment.catbirdTheme.surface(.canvas))
        : UIColor(CatbirdSRGBColor.trueBlackBackground.swiftUIColor)
      scrim.alpha = opaque ? progress : metrics.scrimOpacity(for: progress)
    }

    private func installBlur(at progress: CGFloat) {
      let surface = ProgressiveBlurUIView(frame: bounds)
      surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      surface.fraction = progress
      insertSubview(surface, belowSubview: scrim)
      blur = surface
    }
  }
#endif
