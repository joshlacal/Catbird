//
//  SideDrawer.swift
//  Catbird
//
//  Created by Josh LaCalamito on 11/2/24.
//

import CatbirdShared
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

#if os(iOS)
class DrawerPanGestureRecognizer: UIPanGestureRecognizer {
  weak var coordinator: DrawerPanGesture.Coordinator?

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
      !coordinator.canRecognizeGesture(in: view) {
      return true
    }
    return false
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesBegan(touches, with: event)
    if let view = self.view,
      let coordinator = coordinator,
      !coordinator.canRecognizeGesture(in: view) {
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

struct DrawerPanGesture: UIGestureRecognizerRepresentable {
  let canRecognize: Bool
  let isOpenState: Bool
  let onChanged: (CGFloat) -> Void
  let onEnded: (CGFloat, CGFloat) -> Void
  var onCancelled: () -> Void = {}
  let canOpen: () -> Bool
  let isDrawerOpen: () -> Bool

  static func shouldEnableRecognizer(canRecognize: Bool, isOpenState: Bool) -> Bool {
    canRecognize || isOpenState
  }

  func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
    Coordinator(
      onChanged: onChanged,
      onEnded: onEnded,
      onCancelled: onCancelled,
      canOpen: canOpen,
      isDrawerOpen: isDrawerOpen
    )
  }

  func makeUIGestureRecognizer(context: Context) -> DrawerPanGestureRecognizer {
    let gesture = DrawerPanGestureRecognizer(
      target: context.coordinator,
      action: #selector(Coordinator.handlePan(_:))
    )
    applyState(to: gesture, coordinator: context.coordinator)
    return gesture
  }

  func updateUIGestureRecognizer(_ gestureRecognizer: DrawerPanGestureRecognizer, context: Context) {
    applyState(to: gestureRecognizer, coordinator: context.coordinator)
  }

  func applyState(to gestureRecognizer: DrawerPanGestureRecognizer, coordinator: Coordinator) {
    gestureRecognizer.coordinator = coordinator
    coordinator.onChanged = onChanged
    coordinator.onEnded = onEnded
    coordinator.onCancelled = onCancelled
    coordinator.canOpen = canOpen
    coordinator.isDrawerOpen = isDrawerOpen
    let shouldEnable = Self.shouldEnableRecognizer(canRecognize: canRecognize, isOpenState: isOpenState)
    if gestureRecognizer.isEnabled != shouldEnable {
      gestureRecognizer.isEnabled = shouldEnable
    }
  }

  class Coordinator: NSObject {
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

    func canRecognizeGesture(in view: UIView) -> Bool {
      return canOpen()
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
}

/// Live drag state for `SideDrawer`. Kept as a value type so the
/// track / settle transitions are unit-testable without hosting the view.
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

/// Overlay-style side drawer. The root content stays anchored at its natural
/// position; only the drawer slides in from the leading edge over it, like the
/// iOS notification shade but horizontal. A scrim fades in with drawer progress
/// to dim the content below.
struct SideDrawer<Content: View, DrawerContent: View>: View {
  let content: Content
  let drawer: DrawerContent
  let drawerWidth: CGFloat?
  let isHomeSelected: Bool
  let isEnabled: Bool
  @Binding private var isDrawerOpen: Bool
  @Binding private var isRootView: Bool

  @State private var drag = SideDrawerDragState()
  @State private var hasEverOpened: Bool = false
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy

  private var reduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }

  // A wide drawer travels farther, so it commits at a smaller fraction of its width.
  private var dragThreshold: CGFloat { horizontalSizeClass == .regular ? 0.2 : 0.3 }
  private var velocityThreshold: CGFloat { horizontalSizeClass == .regular ? 150 : 100 }

  init(
    isHomeSelected: Bool,
    isRootView: Binding<Bool>,
    isDrawerOpen: Binding<Bool>,
    isEnabled: Bool = true,
    drawerWidth: CGFloat? = nil,
    @ViewBuilder content: () -> Content,
    @ViewBuilder drawer: () -> DrawerContent
  ) {
    self.isHomeSelected = isHomeSelected
    self._isRootView = isRootView
    self._isDrawerOpen = isDrawerOpen
    self.isEnabled = isEnabled
    self._hasEverOpened = State(initialValue: isEnabled && isDrawerOpen.wrappedValue)
    // Resolve the default width from the receiving container during layout.
    self.drawerWidth = drawerWidth

    self.content = content()
    self.drawer = drawer()
  }

  static func allowsSwipeGesture(isEnabled: Bool, isHomeSelected: Bool, isRootView: Bool) -> Bool {
    isEnabled && isHomeSelected && isRootView
  }

  private var isOpen: Bool {
    Self.allowsSwipeGesture(isEnabled: isEnabled, isHomeSelected: isHomeSelected, isRootView: isRootView) && isDrawerOpen
  }

  private var canOpen: Bool {
    Self.allowsSwipeGesture(isEnabled: isEnabled, isHomeSelected: isHomeSelected, isRootView: isRootView)
  }

  /// Progress of the drawer from closed (0) to fully open (1), accounting for
  /// the live drag translation.
  private func drawerProgress(width: CGFloat) -> CGFloat {
    guard isEnabled, width > 0 else { return 0 }
    let base: CGFloat = isOpen ? width : 0
    let raw = base + drag.dragOffset
    return min(max(raw / width, 0), 1)
  }
  private func shouldMountDrawer(progress: CGFloat) -> Bool {
    isEnabled && (hasEverOpened || isOpen || drag.isDragging || progress > 0)
  }

  var body: some View {
    GeometryReader { geometry in
      let preferredWidth = drawerWidth ?? ContainerLayoutMetrics.drawerWidth(availableWidth: geometry.size.width)
      let adaptiveDrawerWidth = max(0, min(preferredWidth, geometry.size.width))
      let progress = drawerProgress(width: adaptiveDrawerWidth)
      let drawerOffset = -adaptiveDrawerWidth * (1 - progress)

      ZStack(alignment: .leading) {
        // Root content stays anchored and is never re-rendered for the drawer:
        // the backdrop below applies a real UIKit backdrop blur over it instead
        // of a SwiftUI .blur, which re-rasterizes the whole feed every frame.
        content
          .environment(\.containerViewportSize, geometry.size)

        if isEnabled {
          DrawerDismissBackdrop(
            progress: progress,
            metrics: ConcentricDrawerBackdropMetrics()
          ) {
            dismissDrawer()
          }
          .accessibilityHidden(progress == 0)
        }

        // The drawer frame owns the slide gesture and bounds. FeedsStartPage
        // owns the separate concentric glass panels inside that frame.
        if shouldMountDrawer(progress: progress) {
          ConcentricLiquidGlassDrawer(surfaceStyle: .clear) {
            drawer
              .environment(\.containerViewportSize, CGSize(width: adaptiveDrawerWidth, height: geometry.size.height))
              .environment(\.inSideDrawer, true)
              .background(Color.clear)
          }
            .frame(width: adaptiveDrawerWidth)
            .frame(maxHeight: .infinity, alignment: .top)
            .hoverEffect(.lift)
            .offset(x: drawerOffset)
            // Off-screen while closed; keep VoiceOver from reaching the hidden menu.
            .accessibilityHidden(progress == 0)
            .accessibilityAction(named: "Close Feeds Menu") {
              dismissDrawer()
            }
            .accessibilityAddTraits(isOpen ? .isModal : [])
        }
      }
      .accessibilityAction(named: "Open Feeds Menu") {
        guard !isOpen, canOpen else { return }
        hasEverOpened = true
        Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
          isDrawerOpen = true
        }
      }
      .animation(
        drag.isDragging ? nil : Motion.resolved(Motion.enter, reduceMotion: reduceMotion),
        value: isOpen
      )
      .gesture(
        DrawerPanGesture(
          canRecognize: canOpen,
          isOpenState: isOpen,
          onChanged: { translation in
            if !isDrawerOpen && !canOpen {
              return
            }
            if !hasEverOpened {
              var transaction = Transaction()
              transaction.disablesAnimations = true
              withTransaction(transaction) {
                hasEverOpened = true
              }
            }
            drag.track(translation: translation, isDrawerOpen: isDrawerOpen)
          },
          onEnded: { translation, velocity in
            let shouldOpen: Bool
            if isDrawerOpen {
              shouldOpen =
                !(translation < -adaptiveDrawerWidth * dragThreshold
                  || velocity < -velocityThreshold)
            } else {
              shouldOpen =
                canOpen
                && (translation > adaptiveDrawerWidth * dragThreshold
                  || velocity > velocityThreshold)
            }

            drag.isDragging = false
            Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
              isDrawerOpen = shouldOpen
              drag.settle()
            }
          },
          onCancelled: {
            // Revert to the resting state without committing a partial
            // open or close.
            drag.isDragging = false
            Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
              drag.settle()
            }
          },
          canOpen: { canOpen },
          isDrawerOpen: { isOpen }
        )
      )
      .onChange(of: isOpen) { _, newValue in
        if !newValue {
          drag.settle()
        } else {
          if !hasEverOpened { hasEverOpened = true }
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            UIAccessibility.post(notification: .screenChanged, argument: nil)
          }
        }

        let defaults = UserDefaults(suiteName: AppGroupConstants.suiteName) ?? UserDefaults.standard
        defaults.set(newValue, forKey: "drawer_was_open")
      }
      .sensoryFeedback(.impact(weight: .medium), trigger: isOpen) { _, _ in
        PlatformHaptics.isEnabled
      }
      .accessibilityElement(children: .contain)
    }
    // Ignoring the safe area lets the drawer extend to the device's true bezel
    // edge. Children that already manage their own safe area (NavigationStack,
    // TabView, etc.) are unaffected.
    .ignoresSafeArea()
      .onChange(of: isEnabled) { _, enabled in
        if !enabled {
          drag.settle()
          if isDrawerOpen {
            isDrawerOpen = false
          }
        }
      }
      .onChange(of: isHomeSelected) { _, homeSelected in
        if !homeSelected {
          drag.settle()
          if isDrawerOpen {
            isDrawerOpen = false
          }
        }
      }
  }

  /// Closes the drawer and clears any in-flight drag, so a dismissal can never
  /// leave a partial offset (and the scrim's hit-testing) behind.
  private func dismissDrawer() {
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      drag.settle()
      isDrawerOpen = false
    }
  }
}

/// Full-screen backdrop between the root content and the drawer: a real
/// backdrop blur plus a light scrim, both scaled by drawer progress.
/// `Animatable` so the open/close spring scrubs the blur frame-by-frame
/// instead of snapping to the final radius.
private struct DrawerDismissBackdrop: View, Animatable {
  var progress: CGFloat
  let metrics: ConcentricDrawerBackdropMetrics
  let close: () -> Void

    @Environment(\.themeManager) private var themeManager

  var animatableData: CGFloat {
    get { progress }
    set { progress = newValue }
  }

  var body: some View {
    ZStack {
        ProgressiveBlurView(
          fraction: metrics.blurFraction(for: progress),
          themeManager: themeManager
        )

      Color.black
        .opacity(metrics.scrimOpacity(for: progress))
    }
      .contentShape(Rectangle())
      .allowsHitTesting(progress > 0.01)
      .onTapGesture(perform: close)
      .accessibilityAction(named: "Close Feeds Menu", close)
      .accessibilityLabel(progress > 0.01 ? "Close drawer background" : "")
      .accessibilityAddTraits(progress > 0.01 ? .isButton : [])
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

/// Hosts a `UIVisualEffectView` whose blur is scrubbed by pausing a
  /// `UIViewPropertyAnimator` mid-flight in standard mode, or animates an opaque
  /// themed surface fill when Reduce Transparency or True Black is enabled.
private struct ProgressiveBlurView: UIViewRepresentable {
  var fraction: CGFloat
    var themeManager: ThemeManager?

  func makeUIView(context: Context) -> ProgressiveBlurUIView {
      ProgressiveBlurUIView(themeManager: themeManager)
  }

  func updateUIView(_ uiView: ProgressiveBlurUIView, context: Context) {
      uiView.themeManager = themeManager
    uiView.fraction = fraction
  }
}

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
    // Touches must fall through to the SwiftUI tap-to-dismiss gesture behind
    // this view.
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
    // SwiftUI-hosted window graph. Merely going inactive (Control Center, the
    // app switcher) must not touch the blur: the switcher snapshot and the
    // return animation would show the feed unblurred until didBecomeActive.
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
          animator, to: clampedTarget, timing: timing, generation: generation, completion: completion)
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

enum SideDrawerConstants {
  static let drawerInnerInset: CGFloat = 12
}
#endif

// MARK: - Environment Key

extension EnvironmentValues {
  /// True when a view is being rendered inside the side drawer's overlay
  /// surface. Child views can use this to opt out of their own opaque
  /// backgrounds so the drawer's Liquid Glass / material remains visible.
  @Entry var inSideDrawer = false
}

#if os(iOS)
#Preview {
  @Previewable @State var isRootView = true
  @Previewable @State var isDrawerOpen = true

  SideDrawer(
    isHomeSelected: true,
    isRootView: $isRootView,
    isDrawerOpen: $isDrawerOpen
  ) {
    ZStack {
      LinearGradient(
        colors: [Color.accentColor.opacity(0.25), .mint.opacity(0.2)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
      )

      VStack(spacing: 16) {
        Text("Timeline")
          .appFont(AppTextRole.largeTitle).fontWeight(.bold)

        Text("Main content stays anchored while the drawer slides over it.")
          .appFont(AppTextRole.body)
          .multilineTextAlignment(.center)
          .foregroundStyle(.secondary)
          .padding(.horizontal)

        Button(isDrawerOpen ? "Close Drawer" : "Open Drawer") {
          Motion.withAnimation(Motion.enter, reduceMotion: false) {
            isDrawerOpen.toggle()
          }
        }
        .buttonStyle(.catbird(.primary))
      }
      .padding()
    }
  } drawer: {
    VStack(alignment: .leading, spacing: 16) {
      Text("Feeds")
        .appFont(AppTextRole.title2).fontWeight(.semibold)

      Divider()

      Label("Following", systemImage: "person.2.fill")
      Label("Discover", systemImage: "sparkles")
      Label("Lists", systemImage: "list.bullet")
      Label("Bookmarks", systemImage: "bookmark.fill")

      Spacer()
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .padding(24)
    .ignoresSafeArea()
  }
  .ignoresSafeArea()
}
#endif
