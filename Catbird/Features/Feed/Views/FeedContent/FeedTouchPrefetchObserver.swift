//
//  FeedTouchPrefetchObserver.swift
//  Catbird
//

import CoreGraphics
import Foundation
import Petrel

#if os(iOS)
  import AVFoundation
  import UIKit
#endif

// MARK: - Stationary Touch-Down Prefetch State Machine

/// Arms a 60ms monotonic dwell timer (`ContinuousClock`) on primary feed post touch-down and fires
/// a speculative thread prefetch only if the touch remains stationary (<= 5pt cumulative travel),
/// the scroll view is not dragging/decelerating, and no context-menu long-press activates.
@MainActor
final class FeedTouchPrefetchController {
  nonisolated static let defaultDwellDuration: Duration = .milliseconds(60)
  nonisolated static let defaultMaxTranslation: CGFloat = 5.0

  private struct ActiveTouch {
    let id: UUID
    let uri: ATProtocolURI
    let startPoint: CGPoint
    var lastPoint: CGPoint
    var cumulativeTranslation: CGFloat
    var didTriggerPrefetch: Bool
  }

  let dwellDuration: Duration
  let maxTranslation: CGFloat

  private let sleep: @Sendable (Duration) async throws -> Void
  private let isScrollActive: () -> Bool
  private let isContextMenuActive: () -> Bool
  private let onTriggerPrefetch: (ATProtocolURI) -> Void

  private var activeTouch: ActiveTouch?
  private var armTask: Task<Void, Never>?

  var isArmed: Bool { armTask != nil }

  init(
    dwellDuration: Duration = FeedTouchPrefetchController.defaultDwellDuration,
    maxTranslation: CGFloat = FeedTouchPrefetchController.defaultMaxTranslation,
    sleep: @escaping @Sendable (Duration) async throws -> Void = { duration in
      try await ContinuousClock().sleep(for: duration)
    },
    isScrollActive: @escaping () -> Bool = { false },
    isContextMenuActive: @escaping () -> Bool = { false },
    onTriggerPrefetch: @escaping (ATProtocolURI) -> Void
  ) {
    self.dwellDuration = dwellDuration
    self.maxTranslation = maxTranslation
    self.sleep = sleep
    self.isScrollActive = isScrollActive
    self.isContextMenuActive = isContextMenuActive
    self.onTriggerPrefetch = onTriggerPrefetch
  }

  isolated deinit {
    armTask?.cancel()
  }

  func touchBegan(at point: CGPoint, uri: ATProtocolURI) {
    abort()
    guard !isScrollActive(), !isContextMenuActive() else { return }

    let touchID = UUID()
    activeTouch = ActiveTouch(
      id: touchID,
      uri: uri,
      startPoint: point,
      lastPoint: point,
      cumulativeTranslation: 0,
      didTriggerPrefetch: false
    )

    let sleep = self.sleep
    let dwellDuration = self.dwellDuration
    armTask = Task { @MainActor [weak self] in
      do {
        try await sleep(dwellDuration)
      } catch {
        return
      }
      guard !Task.isCancelled,
        let self,
        var current = self.activeTouch,
        current.id == touchID,
        !current.didTriggerPrefetch
      else {
        return
      }
      guard current.cumulativeTranslation <= self.maxTranslation,
        !self.isScrollActive(),
        !self.isContextMenuActive()
      else {
        self.abort()
        return
      }
      current.didTriggerPrefetch = true
      self.activeTouch = current
      self.armTask = nil
      self.onTriggerPrefetch(current.uri)
    }
  }

  func touchMoved(to point: CGPoint) {
    guard isArmed, var current = activeTouch, !current.didTriggerPrefetch else { return }
    guard !isScrollActive(), !isContextMenuActive() else {
      abort()
      return
    }
    let step = hypot(point.x - current.lastPoint.x, point.y - current.lastPoint.y)
    current.cumulativeTranslation += step
    current.lastPoint = point
    let netDisplacement = hypot(point.x - current.startPoint.x, point.y - current.startPoint.y)
    activeTouch = current

    if current.cumulativeTranslation > maxTranslation || netDisplacement > maxTranslation {
      abort()
    }
  }

  func touchEnded() {
    abort()
  }

  func touchCancelled() {
    abort()
  }

  func scrollDidStart() {
    abort()
  }

  func contextMenuDidActivate() {
    abort()
  }

  /// Cancels any pending 60ms dwell timer without cancelling an already-dispatched speculative
  /// thread prefetch task (so tap-up still consumes it directly).
  func abort() {
    armTask?.cancel()
    armTask = nil
    activeTouch = nil
  }
}

#if os(iOS)
  // MARK: - Interactive Sub-Control Filter

  enum FeedTouchPrefetchHitFilter {
    private static let excludedIdentifierTokens: [String] = [
      "avatar",
      "like",
      "repost",
      "reply",
      "share",
      "bookmark",
      "options",
      "menu",
      "embed",
      "media",
      "video",
      "image",
      "gallery",
      "quote",
      "link"
    ]

    /// Returns `true` when `hitView` (inside a hosted feed post cell's `container`) belongs to an
    /// inner interactive sub-control (Like/Repost/Reply/Avatar/Embed/Media/Link button) that should
    /// never arm a thread prefetch.
    @MainActor
    static func isExcludedInteractiveSubcontrol(
      hitView: UIView?,
      within container: UIView
    ) -> Bool {
      var cursor = hitView
      while let view = cursor, view !== container {
        if view is UIControl { return true }
        if view is UIScrollView { return true }
        if view.layer is AVPlayerLayer { return true }
        if view is FeedPostAvatarView
          || view is FeedActionBarView
          || view is PostOptionsMenuButtonView
          || view is FeedPostVideoEmbedView
          || view is FeedPostImageGridView
          || view is FeedPostExternalEmbedView
          || view is FeedPostQuoteCardView
          || view is FeedPostGalleryCarouselView
          || view is FeedPostRepostBannerView
        {
          return true
        }
        let traits = view.accessibilityTraits
        if traits.contains(.button)
          || traits.contains(.link)
          || traits.contains(.image)
          || traits.contains(.startsMediaSession)
        {
          return true
        }
        if let identifier = view.accessibilityIdentifier?.lowercased(),
          excludedIdentifierTokens.contains(where: { identifier.contains($0) })
        {
          return true
        }
        if hasActiveContextMenuOrLongPress(on: view) {
          return true
        }
        cursor = view.superview
      }
      return false
    }

    /// Detects an active long-press or context-menu gesture on `view` or its ancestors.
    @MainActor
    static func hasActiveContextMenuOrLongPress(on view: UIView?) -> Bool {
      var cursor = view
      while let current = cursor {
        if let recognizers = current.gestureRecognizers {
          for recognizer in recognizers where recognizer.state == .began || recognizer.state == .changed {
            if recognizer is UILongPressGestureRecognizer {
              return true
            }
            let typeName = String(describing: type(of: recognizer))
            if typeName.contains("ContextMenu") || typeName.contains("LongPress") {
              return true
            }
          }
        }
        cursor = current.superview
      }
      return false
    }
  }

  // MARK: - Non-Interfering UIKit Touch Observer

  /// Passive `UIGestureRecognizer` attached to the feed collection view (`cancelsTouchesInView = false`,
  /// `delaysTouchesBegan = false`, `delaysTouchesEnded = false`) that observes stationary post
  /// touch-downs without competing with cell taps, scrolls, swipe actions, or context menus.
  @MainActor
  final class FeedTouchPrefetchGestureRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private let controller: FeedTouchPrefetchController
    private let resolveTargetURI: @MainActor (CGPoint, UITouch, UIEvent) -> ATProtocolURI?
    private weak var trackedTouch: UITouch?

    init(
      controller: FeedTouchPrefetchController,
      resolveTargetURI: @escaping @MainActor (CGPoint, UITouch, UIEvent) -> ATProtocolURI?
    ) {
      self.controller = controller
      self.resolveTargetURI = resolveTargetURI
      super.init(target: nil, action: nil)
      cancelsTouchesInView = false
      delaysTouchesBegan = false
      delaysTouchesEnded = false
      delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
      super.touchesBegan(touches, with: event)
      guard let hostView = view else { return }

      // Multi-touch (e.g., pinch or two-finger gesture) never arms a thread prefetch.
      guard touches.count == 1, numberOfTouches <= 1, let touch = touches.first else {
        trackedTouch = nil
        controller.abort()
        state = .failed
        return
      }

      if FeedTouchPrefetchHitFilter.hasActiveContextMenuOrLongPress(on: touch.view ?? hostView) {
        trackedTouch = nil
        controller.contextMenuDidActivate()
        state = .failed
        return
      }

      let location = touch.location(in: hostView)
      guard let uri = resolveTargetURI(location, touch, event) else {
        trackedTouch = nil
        controller.abort()
        state = .failed
        return
      }

      trackedTouch = touch
      controller.touchBegan(at: location, uri: uri)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
      super.touchesMoved(touches, with: event)
      guard let hostView = view, let trackedTouch, touches.contains(trackedTouch) else { return }

      if FeedTouchPrefetchHitFilter.hasActiveContextMenuOrLongPress(on: trackedTouch.view ?? hostView) {
        self.trackedTouch = nil
        controller.contextMenuDidActivate()
        state = .failed
        return
      }

      controller.touchMoved(to: trackedTouch.location(in: hostView))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
      super.touchesEnded(touches, with: event)
      if let trackedTouch, touches.contains(trackedTouch) {
        self.trackedTouch = nil
        controller.touchEnded()
        state = .failed
      } else if numberOfTouches <= touches.count {
        trackedTouch = nil
        controller.touchEnded()
        state = .failed
      }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
      super.touchesCancelled(touches, with: event)
      trackedTouch = nil
      controller.touchCancelled()
      state = .failed
    }

    override func reset() {
      super.reset()
      trackedTouch = nil
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
      false
    }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
      false
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      true
    }
  }
#endif
