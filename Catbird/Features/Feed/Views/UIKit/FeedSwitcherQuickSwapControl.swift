//
//  FeedSwitcherQuickSwapControl.swift
//  Catbird
//

import CoreGraphics
import Foundation

#if os(iOS)
  import UIKit
#endif

// MARK: - Horizontal Flick / Scrub-Release State Machine

/// Pure gesture evaluator for the Custom Feed Switcher's A↔B quick-swap flick and short
/// scrub-release gesture. Tracks threshold crossing so a selection haptic fires exactly once
/// per crossing, supports hysteresis cancel-back, and detects brisk horizontal flicks.
struct FeedSwitcherScrubGestureLogic: Equatable, Sendable {
  struct ScrubUpdate: Equatable, Sendable {
    let didCrossThreshold: Bool
    let isArmed: Bool
    let visualOffsetX: CGFloat
  }

  struct FinishOutcome: Equatable, Sendable {
    let shouldSwap: Bool
    let shouldFireSelectionTick: Bool
  }

  let scrubDistanceThreshold: CGFloat
  let hysteresisReturnThreshold: CGFloat
  let flickVelocityThreshold: CGFloat
  let minimumFlickDistance: CGFloat
  let maxVisualNudge: CGFloat

  private(set) var isArmed = false

  init(
    scrubDistanceThreshold: CGFloat = 24,
    hysteresisReturnThreshold: CGFloat = 14,
    flickVelocityThreshold: CGFloat = 260,
    minimumFlickDistance: CGFloat = 10,
    maxVisualNudge: CGFloat = 8
  ) {
    self.scrubDistanceThreshold = scrubDistanceThreshold
    self.hysteresisReturnThreshold = hysteresisReturnThreshold
    self.flickVelocityThreshold = flickVelocityThreshold
    self.minimumFlickDistance = minimumFlickDistance
    self.maxVisualNudge = maxVisualNudge
  }

  mutating func update(
    translation: CGPoint,
    canSwap: Bool,
    reduceMotion: Bool = false
  ) -> ScrubUpdate {
    guard canSwap else {
      isArmed = false
      return ScrubUpdate(didCrossThreshold: false, isArmed: false, visualOffsetX: 0)
    }

    let absX = abs(translation.x)
    let absY = abs(translation.y)
    let isHorizontallyDominant = absX >= absY || absY <= 16

    guard isHorizontallyDominant else {
      isArmed = false
      return ScrubUpdate(didCrossThreshold: false, isArmed: false, visualOffsetX: 0)
    }

    var didCrossThreshold = false
    if !isArmed, absX >= scrubDistanceThreshold {
      isArmed = true
      didCrossThreshold = true
    } else if isArmed, absX < hysteresisReturnThreshold {
      isArmed = false
    }

    let visualOffsetX: CGFloat
    if reduceMotion {
      visualOffsetX = 0
    } else {
      let sign: CGFloat = translation.x >= 0 ? 1 : -1
      let progress = min(absX / max(scrubDistanceThreshold, 1), 1.0)
      visualOffsetX = sign * progress * maxVisualNudge
    }

    return ScrubUpdate(
      didCrossThreshold: didCrossThreshold,
      isArmed: isArmed,
      visualOffsetX: visualOffsetX
    )
  }

  mutating func finish(
    translation: CGPoint,
    velocity: CGPoint,
    canSwap: Bool
  ) -> FinishOutcome {
    defer { isArmed = false }
    guard canSwap else {
      return FinishOutcome(shouldSwap: false, shouldFireSelectionTick: false)
    }

    let absX = abs(translation.x)
    let absY = abs(translation.y)
    let isFastHorizontalFlick =
      absX >= minimumFlickDistance
      && absX > absY
      && abs(velocity.x) >= flickVelocityThreshold

    let shouldSwap = isArmed || isFastHorizontalFlick
    let shouldFireSelectionTick = shouldSwap && !isArmed
    return FinishOutcome(
      shouldSwap: shouldSwap,
      shouldFireSelectionTick: shouldFireSelectionTick
    )
  }

  mutating func cancel() {
    isArmed = false
  }
}

#if os(iOS)
  // MARK: - UIKit Quick-Swap Feed Selector Control

  /// Dedicated horizontal pan recognizer for `FeedSwitcherQuickSwapControl` that takes priority
  /// over the root shell's `DrawerPanGestureRecognizer` when touches originate on the Feed selector.
  final class FeedSwitcherPanGestureRecognizer: UIPanGestureRecognizer {
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
      if preventedGestureRecognizer is DrawerPanGestureRecognizer {
        return true
      }
      return super.canPrevent(preventedGestureRecognizer)
    }
  }

  /// UIKit control backing the Home navigation bar's "Feed selector" button (`>= 44×44pt`).
  ///
  /// - Standard tap opens the Custom Feed Switcher drawer (`onOpenDrawer`).
  /// - Horizontal flick or short scrub-release swaps active ↔ previous feeds (`onQuickSwap`),
  ///   firing `PlatformHaptics.selection()` as the threshold crosses.
  @MainActor
  final class FeedSwitcherQuickSwapControl: UIControl, UIGestureRecognizerDelegate {
    private let iconImageView = UIImageView()
    private let onOpenDrawer: @MainActor () -> Void
    private let onQuickSwap: @MainActor () -> Void
    private var gestureLogic = FeedSwitcherScrubGestureLogic()
    private lazy var panRecognizer = FeedSwitcherPanGestureRecognizer(
      target: self,
      action: #selector(handlePan(_:))
    )

    var previousFeedName: String? {
      didSet {
        guard previousFeedName != oldValue else { return }
        updateAccessibility()
      }
    }

    var canSwap: Bool {
      isEnabled && previousFeedName != nil
    }

    override var isEnabled: Bool {
      didSet {
        panRecognizer.isEnabled = isEnabled
        iconImageView.alpha = isEnabled ? 1.0 : 0.45
        updateAccessibility()
      }
    }

    override var isHighlighted: Bool {
      didSet {
        guard !gestureLogic.isArmed else { return }
        let targetAlpha: CGFloat = isHighlighted ? 0.55 : (isEnabled ? 1.0 : 0.45)
        CatbirdUIMotion.animate(.instant, animated: true) {
          self.iconImageView.alpha = targetAlpha
        }
      }
    }

    override var intrinsicContentSize: CGSize {
      CGSize(width: ControlHeight.minHitTarget, height: ControlHeight.minHitTarget)
    }

    init(
      onOpenDrawer: @escaping @MainActor () -> Void,
      onQuickSwap: @escaping @MainActor () -> Void
    ) {
      self.onOpenDrawer = onOpenDrawer
      self.onQuickSwap = onQuickSwap
      super.init(
        frame: CGRect(
          origin: .zero,
          size: CGSize(width: ControlHeight.minHitTarget, height: ControlHeight.minHitTarget)
        )
      )
      setupView()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    private func setupView() {
      backgroundColor = .clear
      isOpaque = false
      isAccessibilityElement = true
      accessibilityTraits = [.button]
      accessibilityLabel = String(
        localized: "Feed selector",
        comment: "Accessibility label for the Home leading drawer toolbar button."
      )

      let symbolConfig = UIImage.SymbolConfiguration(pointSize: IconSize.md, weight: .semibold)
      iconImageView.image = UIImage(
        systemName: "square.grid.3x3.fill",
        withConfiguration: symbolConfig
      )?.withRenderingMode(.alwaysTemplate)
      iconImageView.contentMode = .center
      iconImageView.isUserInteractionEnabled = false
      iconImageView.isAccessibilityElement = false
      addSubview(iconImageView)

      addTarget(self, action: #selector(handleTap), for: .touchUpInside)

      panRecognizer.maximumNumberOfTouches = 1
      panRecognizer.cancelsTouchesInView = true
      panRecognizer.delaysTouchesBegan = false
      panRecognizer.delegate = self
      addGestureRecognizer(panRecognizer)

      updateAccessibility()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      iconImageView.frame = bounds
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
      intrinsicContentSize
    }

    override func tintColorDidChange() {
      super.tintColorDidChange()
      iconImageView.tintColor = tintColor
    }

    private func updateAccessibility() {
      if let previousFeedName, !previousFeedName.isEmpty, isEnabled {
        accessibilityHint = String(
          localized: "Opens feed selection drawer. Flick sideways to switch to \(previousFeedName).",
          comment: "Accessibility hint for the Feed selector when a previous feed is available for quick swap."
        )
        let swapActionName = String(
          localized: "Switch to \(previousFeedName)",
          comment: "Accessibility custom action to quick-swap back to the previous feed."
        )
        accessibilityCustomActions = [
          UIAccessibilityCustomAction(name: swapActionName) { [weak self] _ in
            guard let self, self.canSwap else { return false }
            PlatformHaptics.selection()
            self.onQuickSwap()
            return true
          }
        ]
      } else {
        accessibilityHint = String(
          localized: "Opens feed selection drawer",
          comment: "Accessibility hint for the Home leading drawer toolbar button."
        )
        accessibilityCustomActions = nil
      }
    }

    @objc private func handleTap() {
      guard isEnabled else { return }
      onOpenDrawer()
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
      let translation = recognizer.translation(in: self)
      let velocity = recognizer.velocity(in: self)
      let reduceMotion = CatbirdUIMotion.isReduceMotionEnabled

      switch recognizer.state {
      case .began, .changed:
        let update = gestureLogic.update(
          translation: translation,
          canSwap: canSwap,
          reduceMotion: reduceMotion
        )
        if update.didCrossThreshold {
          PlatformHaptics.selection()
        }
        iconImageView.transform = CGAffineTransform(translationX: update.visualOffsetX, y: 0)
      case .ended:
        let outcome = gestureLogic.finish(
          translation: translation,
          velocity: velocity,
          canSwap: canSwap
        )
        resetIconTransform()
        if outcome.shouldFireSelectionTick {
          PlatformHaptics.selection()
        }
        if outcome.shouldSwap {
          onQuickSwap()
        }
      case .cancelled, .failed:
        gestureLogic.cancel()
        resetIconTransform()
      default:
        break
      }
    }

    private func resetIconTransform() {
      CatbirdUIMotion.animate(.instant, animated: true) {
        self.iconImageView.transform = .identity
      }
    }

    // MARK: - UIGestureRecognizerDelegate

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard gestureRecognizer === panRecognizer else {
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
      }
      guard canSwap else { return false }
      let velocity = panRecognizer.velocity(in: self)
      return abs(velocity.x) > abs(velocity.y)
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      gestureRecognizer === panRecognizer && otherGestureRecognizer is DrawerPanGestureRecognizer
    }
  }
#endif
