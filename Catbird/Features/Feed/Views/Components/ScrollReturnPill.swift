#if os(iOS)
  import OSLog
  import SwiftUI
  import UIKit

  /// Live drag state shared between `ScrollReturnPillHost`'s UIKit pan recognizer and `ScrollReturnPill`.
  @MainActor
  @Observable
  final class ScrollReturnSwipeState {
    var dragOffset: CGSize = .zero
    var isDragging = false
    var suppressNextTap = false

    func reset() {
      dragOffset = .zero
      isDragging = false
      suppressNextTap = false
    }
  }

  /// The reading position a scroll-to-top left behind, offered back for a short while.
  @MainActor
  @Observable
  final class ScrollReturnOffer {
    /// How long the offer stays up after a jump to the top starts.
    static let lifetime: Duration = .seconds(6)
    /// A scroll-to-top from closer than this many viewport heights is easy to undo by hand.
    static let minDistanceInViewports: CGFloat = 1.5
    /// Scrolling this many viewport heights back down means the person has moved on.
    static let dismissDistanceInViewports: CGFloat = 1
    /// Pulling down past the top of the feed by this many points fades the offer out completely.
    /// It is well short of the pull that starts a refresh, so the offer is gone before new posts
    /// can land above the post it would return to.
    static let pullFadeDistance: CGFloat = 48

    let swipeState = ScrollReturnSwipeState()
    private(set) var isVisible = false
    private(set) var presentationID = 0
    /// 0 when the feed is not pulled past its top, rising to 1 at `pullFadeDistance`.
    private(set) var pullFade: CGFloat = 0
    @ObservationIgnored private(set) var anchor: FeedViewportAnchor?
    /// The anchor post's position among the feed's posts when the offer was made.
    @ObservationIgnored private(set) var anchorPostOrdinal: Int?
    @ObservationIgnored private var expiry: Task<Void, Never>?

    /// Offers a way back to `anchor`, the post at `postOrdinal` among the feed's posts.
    func present(
      returningTo anchor: FeedViewportAnchor,
      postOrdinal: Int,
      lifetime: Duration = ScrollReturnOffer.lifetime
    ) {
      swipeState.reset()
      self.anchor = anchor
      anchorPostOrdinal = postOrdinal
      pullFade = 0
      presentationID += 1
      isVisible = true
      expiry?.cancel()
      expiry = Task { @MainActor [weak self] in
        guard (try? await Task.sleep(for: lifetime)) != nil, !Task.isCancelled else { return }
        self?.dismiss()
      }
    }

    /// Ends the offer once the feed changed under its post: the post is gone, or posts were
    /// added or removed above it, as a refresh does. Returning then would land somewhere the
    /// person never was.
    func dismissIfFeedChanged(anchorPostOrdinal currentOrdinal: Int?) {
      guard anchor != nil, currentOrdinal == nil || currentOrdinal != anchorPostOrdinal else { return }
      dismiss()
    }

    /// Follows a pull past the top of the feed. While the finger is down the offer fades in
    /// proportion to the pull and ends at `pullFadeDistance`; once it lifts, the feed springing
    /// back only brings the offer back, so a bounce from a fling never fades it.
    func trackPull(overscroll: CGFloat, isTouching: Bool) {
      guard isVisible else { return }
      let progress = min(1, max(0, overscroll) / Self.pullFadeDistance)
      if isTouching {
        if progress >= 1 {
          dismiss()
        } else {
          pullFade = progress
        }
      } else if progress < pullFade {
        pullFade = progress
      }
    }

    func dismiss() {
      expiry?.cancel()
      expiry = nil
      anchor = nil
      anchorPostOrdinal = nil
      isVisible = false
    }

    /// Hands the anchor to the caller and ends the offer.
    func take() -> FeedViewportAnchor? {
      let taken = anchor
      dismiss()
      return taken
    }
  }

  /// Pure gesture physics for swiping `ScrollReturnPill` away.
  enum ScrollReturnSwipePhysics: Sendable {
    /// Tracks horizontal and downward drags 1:1 while softly rubber-banding upward drags.
    static func trackedOffset(for translation: CGSize) -> CGSize {
      let vertical = translation.height >= 0 ? translation.height : translation.height * 0.2
      return CGSize(width: translation.width, height: vertical)
    }

    /// Normalized 0...1 dismissal progress used to fade and subtly scale the pill while dragging.
    static func dismissProgress(for offset: CGSize) -> CGFloat {
      let horizontal = abs(offset.width) / 110
      let vertical = max(0, offset.height) / 80
      return min(1, max(horizontal, vertical))
    }

    /// Returns `true` when a left, right, downward, or diagonal-downward drag or flick should dismiss.
    static func shouldDismiss(translation: CGSize, velocity: CGSize) -> Bool {
      let downward = max(0, translation.height)
      let downwardVelocity = max(0, velocity.height)
      let horizontal = abs(translation.width)
      let horizontalVelocity = abs(velocity.width)

      if downward >= 24 || (downward > 6 && downwardVelocity >= 250) {
        return true
      }
      if horizontal >= 36 || (horizontal > 10 && horizontalVelocity >= 350) {
        return true
      }
      if hypot(horizontal, downward) >= 38 {
        return true
      }
      if downward > 6 && hypot(horizontalVelocity, downwardVelocity) >= 420 {
        return true
      }
      return false
    }

    /// Destination offset that glides the pill off along the swipe direction while fading out.
    static func exitOffset(for offset: CGSize, velocity: CGSize) -> CGSize {
      let horizontalScore = abs(offset.width) + abs(velocity.width) * 0.08
      let downwardScore = max(0, offset.height) + max(0, velocity.height) * 0.08

      if horizontalScore >= downwardScore {
        let primary = offset.width != 0 ? offset.width : velocity.width
        let direction: CGFloat = primary >= 0 ? 1 : -1
        return CGSize(
          width: direction * max(abs(offset.width) + 120, 180),
          height: max(0, offset.height) + max(0, velocity.height) * 0.05
        )
      }

      return CGSize(
        width: offset.width + velocity.width * 0.05,
        height: max(offset.height + 90, 120)
      )
    }
  }

  /// Floating control shown at the bottom of a feed, level with the compose FAB, after a scroll-to-top from far down.
  struct ScrollReturnPill: View {
    let offer: ScrollReturnOffer
    let onReturn: () -> Void

    var body: some View {
      ZStack(alignment: .leading) {
        if offer.isVisible {
          ScrollReturnPillContent(swipeState: offer.swipeState, onReturn: onReturn) {
            offer.dismiss()
          }
          .opacity(1 - offer.pullFade)
          .id(offer.presentationID)
          .transition(.scale(scale: 0.9).combined(with: .opacity))
        }
      }
      // Keep intrinsic height at FAB.circleSize so dismissing does not collapse the hosting
      // view's centerY origin mid-exit and the pill matches the compose FAB height.
      .frame(minHeight: FAB.circleSize)
      .allowsHitTesting(offer.isVisible)
      .accessibilityHidden(!offer.isVisible)
      .catbirdAnimation(offer.isVisible ? MotionIntent.enter : MotionIntent.exit, value: offer.isVisible)
    }
  }

  private struct ScrollReturnPillContent: View {
    let swipeState: ScrollReturnSwipeState
    let onReturn: () -> Void
    let onDismiss: () -> Void

    private var glassStyle: CatbirdGlassStyle {
      #if compiler(>=6.2)
        if #available(iOS 26.0, *) { return .clear }
      #endif
      // The prominent fallback uses solid accent behind the on-accent labels.
      return .prominent
    }

    private var dismissProgress: CGFloat {
      ScrollReturnSwipePhysics.dismissProgress(for: swipeState.dragOffset)
    }

    var body: some View {
      Button {
        guard !swipeState.isDragging && !swipeState.suppressNextTap else { return }
        PlatformHaptics.light()
        onReturn()
      } label: {
        HStack(spacing: Space.sm) {
          ScrollReturnArrowBadge()
          Text(
            "Back to where you were",
            comment: "Button shown after jumping to the top of a feed; returns to the previous reading position"
          )
          .multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, Space.xs)
      }
      .buttonStyle(
        .catbird(
          .onAccent,
          size: .md,
          haptic: false,
          leadingAccessoryInset: true,
          suppressPress: swipeState.isDragging
        )
      )
      .frame(minHeight: FAB.circleSize)
      .catbirdGlass(glassStyle, in: Capsule(style: .continuous), interactive: true, tinted: true)
      .catbirdElevation(.floating)
      .scaleEffect(1 - dismissProgress * 0.06)
      .opacity(1 - dismissProgress * 0.55)
      .offset(swipeState.dragOffset)
      .accessibilityIdentifier("feed.scroll-return")
      .accessibilityHint(
        Text(
          "Returns to the post you were reading before scrolling to the top. Swipe to dismiss.",
          comment: "Accessibility hint for the return-to-reading-position button")
      )
      .accessibilityAction(
        named: Text("Dismiss", comment: "VoiceOver action to dismiss the return-to-reading-position button")
      ) {
        onDismiss()
      }
    }
  }

  private struct ScrollReturnArrowBadge: View {
    @Environment(\.catbirdTheme) private var theme
    @ScaledMetric(relativeTo: .subheadline) private var scaledDiameter: CGFloat = ControlHeight.md

    private var diameter: CGFloat {
      min(scaledDiameter, ControlHeight.lg)
    }

    var body: some View {
      ZStack {
        Circle()
          .fill(theme.onAccent)
        Image(systemName: "arrow.down")
          .catbirdSymbol(.inline, weight: .bold)
          .foregroundStyle(theme.accentChrome)
      }
      .frame(width: diameter, height: diameter)
      .accessibilityHidden(true)
    }
  }

  /// UIKit pan recognizer that tracks full displacement from touch-down and takes precedence
  /// over ancestor scroll and side-drawer pans while swiping the pill away.
  private final class ScrollReturnDismissPanGestureRecognizer: UIPanGestureRecognizer {
    private static let recognitionDistance: CGFloat = 12
    private var initialWindowPoint: CGPoint?
    private var latestWindowPoint: CGPoint?
    private var initialTimestamp: TimeInterval = 0
    private var latestTimestamp: TimeInterval = 0

    override init(target: Any?, action: Selector?) {
      super.init(target: target, action: action)
      maximumNumberOfTouches = 1
      cancelsTouchesInView = true
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
      if let touch = touches.first {
        let point = touch.location(in: view?.window)
        initialWindowPoint = point
        latestWindowPoint = point
        initialTimestamp = touch.timestamp
        latestTimestamp = touch.timestamp
      }
      super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
      if let touch = touches.first {
        latestWindowPoint = touch.location(in: view?.window)
        latestTimestamp = touch.timestamp
      }
      super.touchesMoved(touches, with: event)
      if state == .possible, let start = initialWindowPoint, let end = latestWindowPoint {
        if hypot(end.x - start.x, end.y - start.y) >= Self.recognitionDistance {
          state = .began
        }
      }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
      if let touch = touches.first {
        latestWindowPoint = touch.location(in: view?.window)
        latestTimestamp = touch.timestamp
      }
      if state == .possible, let start = initialWindowPoint, let end = latestWindowPoint {
        if hypot(end.x - start.x, end.y - start.y) >= Self.recognitionDistance {
          state = .ended
          return
        }
      }
      super.touchesEnded(touches, with: event)
    }

    override func reset() {
      super.reset()
      initialWindowPoint = nil
      latestWindowPoint = nil
      initialTimestamp = 0
      latestTimestamp = 0
    }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
      false
    }

    override func shouldBeRequiredToFail(by otherGestureRecognizer: UIGestureRecognizer) -> Bool {
      otherGestureRecognizer !== self && otherGestureRecognizer is UIPanGestureRecognizer
    }

    /// Full window-space translation since touch-down so fast short flicks do not lose distance to pan hysteresis.
    func totalTranslation() -> CGSize {
      let pan = super.translation(in: view?.window ?? view)
      guard let start = initialWindowPoint, let end = latestWindowPoint else {
        return CGSize(width: pan.x, height: pan.y)
      }
      let rawX = end.x - start.x
      let rawY = end.y - start.y
      let x = abs(rawX) >= abs(pan.x) ? rawX : pan.x
      let y = abs(rawY) >= abs(pan.y) ? rawY : pan.y
      return CGSize(width: x, height: y)
    }

    /// Effective window-space velocity, falling back to average touch velocity on single-step flicks.
    func effectiveVelocity() -> CGSize {
      let pan = super.velocity(in: view?.window ?? view)
      let elapsed = latestTimestamp - initialTimestamp
      guard let start = initialWindowPoint, let end = latestWindowPoint, elapsed > 0.001 else {
        return CGSize(width: pan.x, height: pan.y)
      }
      let avgX = (end.x - start.x) / elapsed
      let avgY = (end.y - start.y) / elapsed
      let x = abs(pan.x) >= abs(avgX) ? pan.x : avgX
      let y = abs(pan.y) >= abs(avgY) ? pan.y : avgY
      return CGSize(width: x, height: y)
    }
  }

  /// Hosts `ScrollReturnPill` over a UIKit feed at the bottom-leading edge, vertically aligned with the compose FAB.
  @MainActor
  final class ScrollReturnPillHost: NSObject, UIGestureRecognizerDelegate {
    let offer = ScrollReturnOffer()
    private var hostingController: UIHostingController<AnyView>?
    private var centerYConstraint: NSLayoutConstraint?
    private var bottomConstraint: NSLayoutConstraint?
    private var lastResolvedBottomInset: CGFloat = -1
    private var settleTask: Task<Void, Never>?

    /// Computes the bottom clearance above `parentBounds.maxY` so the pill rests on the exact
    /// same horizontal plane as the Compose FAB's `.restsOnTabBar()` clearance.
    static func resolvedBottomInset(
      parentBounds: CGRect,
      parentSafeAreaBottom: CGFloat,
      tabBarFrameInParent: CGRect?,
      windowSafeAreaBottom: CGFloat
    ) -> CGFloat {
      let minInset = max(0, windowSafeAreaBottom)
      let fallbackSafeBottom = max(max(0, parentSafeAreaBottom), minInset)
      guard let tabBarFrame = tabBarFrameInParent,
        !tabBarFrame.isEmpty, !tabBarFrame.isNull,
        !parentBounds.isEmpty,
        tabBarFrame.midY > parentBounds.midY,
        tabBarFrame.minY < parentBounds.maxY,
        tabBarFrame.intersects(parentBounds)
      else {
        return fallbackSafeBottom
      }
      let occluded = max(0, parentBounds.maxY - tabBarFrame.minY)
      // When `.ignoresSafeArea()` strips the feed controller's bottom safe area down to the
      // home indicator (or 0), lift to the visible tab bar's top edge just like the FAB overlay.
      if parentSafeAreaBottom <= minInset + 1 {
        return max(occluded, minInset)
      }
      return TabBarClearance.bottomInset(
        viewBounds: parentBounds,
        safeAreaBottom: parentSafeAreaBottom,
        tabBarFrame: tabBarFrame,
        minimumInset: minInset
      )
    }

    /// Installs the pill over `parent`, or re-renders it when the account's theme and font
    /// settings (applied by `environment`) have been replaced.
    func install(
      in parent: UIViewController,
      environment: (ScrollReturnPill) -> AnyView,
      onReturn: @escaping () -> Void
    ) {
      let rootView = environment(ScrollReturnPill(offer: offer, onReturn: onReturn))
      if let hostingController {
        hostingController.rootView = rootView
        updateClearance(in: parent)
        return
      }
      let hosting = UIHostingController(rootView: rootView)
      hosting.sizingOptions = .intrinsicContentSize
      hosting.safeAreaRegions = []
      hosting.view.backgroundColor = .clear
      hosting.view.clipsToBounds = false
      hosting.view.translatesAutoresizingMaskIntoConstraints = false

      let panRecognizer = ScrollReturnDismissPanGestureRecognizer(
        target: self,
        action: #selector(handleDismissPan(_:))
      )
      panRecognizer.delegate = self
      hosting.view.addGestureRecognizer(panRecognizer)

      parent.addChild(hosting)
      parent.view.addSubview(hosting.view)

      let initialBottomInset = Self.computeBottomInset(in: parent)
      lastResolvedBottomInset = initialBottomInset

      let centerY = hosting.view.centerYAnchor.constraint(
        equalTo: parent.view.bottomAnchor,
        constant: -(initialBottomInset + FAB.edgeInset + FAB.circleSize / 2)
      )
      centerY.priority = .defaultHigh

      let bottom = hosting.view.bottomAnchor.constraint(
        lessThanOrEqualTo: parent.view.bottomAnchor,
        constant: -(initialBottomInset + FAB.edgeInset)
      )

      NSLayoutConstraint.activate([
        hosting.view.leadingAnchor.constraint(
          equalTo: parent.view.safeAreaLayoutGuide.leadingAnchor,
          constant: FAB.edgeInset),
        hosting.view.trailingAnchor.constraint(
          lessThanOrEqualTo: parent.view.safeAreaLayoutGuide.trailingAnchor,
          constant: -(FAB.edgeInset + FAB.circleSize + Space.md)),
        bottom,
        hosting.view.topAnchor.constraint(
          greaterThanOrEqualTo: parent.view.safeAreaLayoutGuide.topAnchor,
          constant: Space.sm),
        centerY
      ])
      hosting.didMove(toParent: parent)
      hostingController = hosting
      centerYConstraint = centerY
      bottomConstraint = bottom
    }

    /// Syncs the pill's vertical anchor with the visible tab bar so it stays level with the compose FAB.
    func updateClearance(in parent: UIViewController) {
      guard let centerYConstraint, let bottomConstraint else { return }
      let bottomInset = Self.computeBottomInset(in: parent)
      guard abs(bottomInset - lastResolvedBottomInset) > 0.5 else { return }
      lastResolvedBottomInset = bottomInset
      centerYConstraint.constant = -(bottomInset + FAB.edgeInset + FAB.circleSize / 2)
      bottomConstraint.constant = -(bottomInset + FAB.edgeInset)
    }

    private(set) var hasScheduledSettleCheckForTesting = false

    /// Re-checks clearance after the tab bar finishes sliding/settling on appear.
    /// Direct UIKit shell hosts own safe-area insets synchronously and skip the 450ms settle timer.
    func scheduleSettleClearanceCheck(in parent: UIViewController) {
      updateClearance(in: parent)
      settleTask?.cancel()
      settleTask = nil
      hasScheduledSettleCheckForTesting = false
      if Self.isHostedInDirectUIKitShell(parent) {
        return
      }
      hasScheduledSettleCheckForTesting = true
      settleTask = Task { @MainActor [weak self, weak parent] in
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled, let self, let parent else { return }
        self.hasScheduledSettleCheckForTesting = false
        self.updateClearance(in: parent)
      }
    }

    private static func isHostedInDirectUIKitShell(_ controller: UIViewController) -> Bool {
      var cursor: UIViewController? = controller
      while let current = cursor {
        if current is HomeFeedViewController
          || current is FeedScreenViewController
          || current is CatbirdMainTabBarController
          || current is CatbirdRootShellViewController
        {
          return true
        }
        cursor = current.parent
      }
      return false
    }

    func bringToFront() {
      guard let view = hostingController?.view else { return }
      view.superview?.bringSubviewToFront(view)
    }

    private static func computeBottomInset(in parent: UIViewController) -> CGFloat {
      guard let parentView = parent.view else { return 0 }
      let tabBarFrameInParent: CGRect? = {
        guard let tabBar = parent.tabBarController?.tabBar,
          tabBar.window != nil, !tabBar.isHidden, tabBar.alpha > 0.01
        else {
          return nil
        }
        return tabBar.convert(tabBar.bounds, to: parentView)
      }()
      let windowSafeBottom = parentView.window?.safeAreaInsets.bottom ?? parentView.safeAreaInsets.bottom
      return resolvedBottomInset(
        parentBounds: parentView.bounds,
        parentSafeAreaBottom: parentView.safeAreaInsets.bottom,
        tabBarFrameInParent: tabBarFrameInParent,
        windowSafeAreaBottom: windowSafeBottom
      )
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
      offer.isVisible
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      offer.isVisible
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      // Let SwiftUI's hosting tap and interactive Liquid Glass recognizers receive touch-down
      // while keeping ancestor pan recognizers (feed scroll, side drawer) excluded.
      !(otherGestureRecognizer is UIPanGestureRecognizer)
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      otherGestureRecognizer !== gestureRecognizer && otherGestureRecognizer is UIPanGestureRecognizer
    }

    private static let logger = Logger(subsystem: "blue.catbird", category: "ScrollReturnPill")

    // MARK: - Swipe-to-dismiss

    @objc private func handleDismissPan(_ recognizer: ScrollReturnDismissPanGestureRecognizer) {
      let translation = recognizer.totalTranslation()
      let reduceMotion = UIAccessibility.isReduceMotionEnabled

      switch recognizer.state {
      case .began, .changed:
        offer.swipeState.isDragging = true
        offer.swipeState.suppressNextTap = true
        offer.swipeState.dragOffset = ScrollReturnSwipePhysics.trackedOffset(for: translation)

      case .ended:
        offer.swipeState.isDragging = false
        let velocity = recognizer.effectiveVelocity()
        let shouldDismiss = ScrollReturnSwipePhysics.shouldDismiss(translation: translation, velocity: velocity)
        Self.logger.debug(
          "ScrollReturnPill swipe ended: dx=\(translation.width, privacy: .public) dy=\(translation.height, privacy: .public) vx=\(velocity.width, privacy: .public) vy=\(velocity.height, privacy: .public) dismiss=\(shouldDismiss, privacy: .public)"
        )
        if shouldDismiss {
          PlatformHaptics.soft()
          Motion.withAnimation(MotionIntent.exit, reduceMotion: reduceMotion) {
            if !reduceMotion {
              let baseOffset = ScrollReturnSwipePhysics.trackedOffset(for: translation)
              offer.swipeState.dragOffset = ScrollReturnSwipePhysics.exitOffset(
                for: baseOffset,
                velocity: velocity
              )
            }
            offer.dismiss()
          }
        } else {
          Motion.withAnimation(MotionIntent.enter, reduceMotion: reduceMotion) {
            offer.swipeState.dragOffset = .zero
          }
        }
        Task { @MainActor [weak self] in
          try? await Task.sleep(for: .milliseconds(80))
          self?.offer.swipeState.suppressNextTap = false
        }

      case .cancelled, .failed:
        offer.swipeState.isDragging = false
        Motion.withAnimation(MotionIntent.enter, reduceMotion: reduceMotion) {
          offer.swipeState.dragOffset = .zero
        }
        Task { @MainActor [weak self] in
          try? await Task.sleep(for: .milliseconds(80))
          self?.offer.swipeState.suppressNextTap = false
        }

      default:
        break
      }
    }
  }
#endif
