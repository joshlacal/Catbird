#if os(iOS)
  import UIKit

  final class ProgressiveBlurUIView: UIView {
    private let effectView = UIVisualEffectView(effect: nil)
    private var animator: UIViewPropertyAnimator?
    // periphery:ignore - held only to keep the backdrop observation alive.
    private var backdropObserver: CatbirdUIKitBackdropObserver?
    private var settleGeneration: UInt64 = 0
    private var isSettlingFraction = false

    /// The drawer backdrop blur, shared by the static open state and the
    /// scrubbing animator.
    private static let drawerBlur = CatbirdUIKitBackdrop.blurEffect(style: .regular)

    weak var themeManager: ThemeManager? {
      didSet {
        if oldValue !== themeManager {
          applyFraction()
        }
      }
    }

    var fraction: CGFloat = 0 {
      didSet {
        guard !isSettlingFraction else { return }
        settleGeneration &+= 1
        applyFraction()
      }
    }

    init(themeManager: ThemeManager? = nil, frame: CGRect = .zero) {
      self.themeManager = themeManager
      super.init(frame: frame)
      // Touches must fall through to the tap-to-dismiss gesture behind this view.
      isUserInteractionEnabled = false
      effectView.isUserInteractionEnabled = false
      effectView.frame = bounds
      effectView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      addSubview(effectView)

      backdropObserver = CatbirdUIKitBackdropObserver { [weak self] in
        self?.applyFraction()
      }

      // Stop a paused animator before background scene teardown. Waiting until
      // the view detaches is too late when UIKit destroys the entire
      // window graph. Merely going inactive (Control Center, the app switcher)
      // must not touch the blur: the switcher snapshot and the return animation
      // would show the feed unblurred until didBecomeActive.
      NotificationCenter.default.addObserver(
        self,
        selector: #selector(teardownForBackground),
        name: UIApplication.didEnterBackgroundNotification,
        object: nil
      )

      // Rebuild before the app is visible again, because backgrounding removes
      // the paused animator's in-flight animations.
      NotificationCenter.default.addObserver(
        self,
        selector: #selector(rebuildForForeground),
        name: UIApplication.willEnterForegroundNotification,
        object: nil
      )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil {
        // A UIViewPropertyAnimator must not be deallocated while active/paused.
        teardownAnimator()
      } else {
        applyFraction()
      }
    }

    @objc private func teardownForBackground() {
      // A fully open drawer holds a static effect with no animator, which
      // survives backgrounding as is.
      guard animator != nil else { return }
      teardownAnimator()
    }

    @objc private func rebuildForForeground() {
      teardownAnimator()
      applyFraction()
    }

    private func teardownAnimator() {
      settleGeneration &+= 1
      animator?.stopAnimation(true)
      animator = nil
      effectView.effect = nil
    }

    /// Interrupts any active settle transition without clearing the currently rendered blur,
    /// preserving its current `fractionComplete` for smooth interactive re-grab.
    func pauseForInteractiveScrub() {
      settleGeneration &+= 1
      guard let animator, animator.state == .active else { return }
      if animator.isRunning {
        animator.pauseAnimation()
      }
      if animator.isReversed {
        let current = 1 - animator.fractionComplete
        animator.isReversed = false
        animator.fractionComplete = current
      }
    }

    /// Smoothly animates the blur from its current scrubbed progress (or resting state)
    /// to `target` (0 or 1), avoiding `teardownAnimator()`'s synchronous `effect = nil` flash.
    func animateSettle(
      to target: CGFloat,
      intent: MotionIntent,
      animated: Bool,
      completion: (@MainActor () -> Void)? = nil
    ) {
      let clampedTarget: CGFloat = target >= 0.5 ? 1 : 0
      isSettlingFraction = true
      fraction = clampedTarget
      isSettlingFraction = false

      guard window != nil else {
        completion?()
        return
      }

      let timing = CatbirdUIMotion.timing(intent, reduceMotion: CatbirdUIMotion.isReduceMotionEnabled)

      if CatbirdUIKitBackdrop.shouldUseOpaqueSurface(
        themeManager: themeManager,
        traitCollection: traitCollection
      ) {
        settleOpaqueSurface(to: clampedTarget, intent: intent, animated: animated, completion: completion)
        return
      }

      if !animated || timing.duration <= 0 {
        if let animator, animator.state == .active {
          animator.stopAnimation(true)
        }
        self.animator = nil
        effectView.effect = clampedTarget >= 1 ? Self.drawerBlur : nil
        completion?()
        return
      }

      settleGeneration &+= 1
      let generation = settleGeneration

      if let animator, animator.state == .active {
        continueActiveSettle(
          animator,
          to: clampedTarget,
          timing: timing,
          generation: generation,
          completion: completion
        )
        return
      }

      startSettle(to: clampedTarget, timing: timing, generation: generation, completion: completion)
    }

    private func applyFraction() {
      guard window != nil else { return }

      let clamped = min(max(fraction, 0), 1)

      if CatbirdUIKitBackdrop.shouldUseOpaqueSurface(
        themeManager: themeManager,
        traitCollection: traitCollection
      ) {
        if animator != nil || effectView.effect != nil {
          teardownAnimator()
        }
        effectView.contentView.backgroundColor = CatbirdUIKitBackdrop.opaqueFillColor(
          themeManager: themeManager,
          traitCollection: traitCollection,
          surface: .canvas
        )
        effectView.alpha = clamped
        return
      }

      effectView.contentView.backgroundColor = nil
      effectView.alpha = 1

      // Keep the animator alive only while the drawer is actually revealing —
      // an idle paused animator at fraction 0 still pins UIKit animation state
      // for the whole app lifetime and breaks across backgrounding.
      guard clamped > 0 else {
        teardownAnimator()
        return
      }

      // Fully open: set the blur directly. A static effect needs no paused
      // animator, so app lifecycle transitions can't strip it.
      guard clamped < 1 else {
        if animator != nil { teardownAnimator() }
        if effectView.effect == nil {
          effectView.effect = Self.drawerBlur
        }
        return
      }

      if let animator, animator.state == .active {
        if animator.isRunning {
          animator.pauseAnimation()
        }
        if animator.isReversed {
          animator.isReversed = false
        }
        animator.fractionComplete = clamped
        return
      }

      // Scrub from no effect without leaving stale state before setting fractionComplete.
      effectView.effect = nil
      let blur = Self.drawerBlur
      let newAnimator = UIViewPropertyAnimator(duration: 1, curve: .linear) { [effectView] in
        effectView.effect = blur
      }
      newAnimator.pausesOnCompletion = true
      self.animator = newAnimator
      newAnimator.fractionComplete = clamped
    }
  }

  extension ProgressiveBlurUIView {
    private func startSettle(
      to clampedTarget: CGFloat,
      timing: CatbirdUIMotion.Timing,
      generation: UInt64,
      completion: (@MainActor () -> Void)?
    ) {
      self.animator = nil
      let targetEffect: UIVisualEffect? = clampedTarget >= 1 ? Self.drawerBlur : nil
      if (clampedTarget >= 1 && effectView.effect != nil) || (clampedTarget < 0.5 && effectView.effect == nil) {
        completion?()
        return
      }
      let timingParameters = Self.settleTimingParameters(timing)
      let settleAnimator = UIViewPropertyAnimator(
        duration: timing.duration,
        timingParameters: timingParameters
      )
      settleAnimator.addAnimations { [effectView] in
        effectView.effect = targetEffect
      }
      settleAnimator.addCompletion { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.settleGeneration == generation else { return }
          self.animator = nil
          self.effectView.effect = targetEffect
          completion?()
        }
      }
      self.animator = settleAnimator
      settleAnimator.startAnimation()
    }

    private func settleOpaqueSurface(
      to clampedTarget: CGFloat,
      intent: MotionIntent,
      animated: Bool,
      completion: (@MainActor () -> Void)?
    ) {
      if animator != nil || effectView.effect != nil {
        teardownAnimator()
      }
      effectView.contentView.backgroundColor = CatbirdUIKitBackdrop.opaqueFillColor(
        themeManager: themeManager,
        traitCollection: traitCollection,
        surface: .canvas
      )
      CatbirdUIMotion.animate(
        intent,
        animated: animated,
        changes: {
          self.effectView.alpha = clampedTarget
        },
        completion: completion
      )
    }

    private func continueActiveSettle(
      _ animator: UIViewPropertyAnimator,
      to clampedTarget: CGFloat,
      timing: CatbirdUIMotion.Timing,
      generation: UInt64,
      completion: (@MainActor () -> Void)?
    ) {
      if animator.isRunning {
        animator.pauseAnimation()
      }
      let currentProgress = animator.isReversed ? (1 - animator.fractionComplete) : animator.fractionComplete
      let shouldReverse = clampedTarget < 0.5
      if animator.isReversed != shouldReverse {
        animator.isReversed = shouldReverse
      }
      let remaining = shouldReverse ? max(0.08, currentProgress) : max(0.08, 1 - currentProgress)
      let timingParameters = Self.settleTimingParameters(timing)
      animator.addCompletion { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self, self.settleGeneration == generation else { return }
          self.animator = nil
          self.effectView.effect = clampedTarget >= 1 ? Self.drawerBlur : nil
          completion?()
        }
      }
      animator.continueAnimation(
        withTimingParameters: timingParameters,
        durationFactor: max(0.05, remaining * CGFloat(timing.duration))
      )
    }

    private static func settleTimingParameters(_ timing: CatbirdUIMotion.Timing) -> UITimingCurveProvider {
      timing.dampingRatio.map {
        UISpringTimingParameters(dampingRatio: $0)
      } ?? UICubicTimingParameters(animationCurve: .easeOut)
    }
  }
#endif
