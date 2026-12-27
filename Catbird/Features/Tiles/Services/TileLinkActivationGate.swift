import Foundation

// MARK: - TileLinkActivationGate

/// Enforces native user-gesture authorization, single-use consumption, post-cancel cooldown,
/// and per-tile sliding-window rate limiting for `tp-link` external link prompts.
struct TileLinkActivationGate {
  static let defaultGestureWindow: TimeInterval = 1.5
  static let defaultCancelCooldown: TimeInterval = 3.0
  static let defaultRateLimitWindow: TimeInterval = 30.0
  static let defaultMaxPromptsPerWindow = 5

  private let gestureWindow: TimeInterval
  private let cancelCooldown: TimeInterval
  private let rateLimitWindow: TimeInterval
  private let maxPromptsPerWindow: Int
  private let now: () -> Date

  private var lastGestureAt: Date?
  private var lastGestureConsumed = false
  private var cooldownUntil: Date?
  private var recentPromptTimestamps: [Date] = []

  init(
    gestureWindow: TimeInterval = TileLinkActivationGate.defaultGestureWindow,
    cancelCooldown: TimeInterval = TileLinkActivationGate.defaultCancelCooldown,
    rateLimitWindow: TimeInterval = TileLinkActivationGate.defaultRateLimitWindow,
    maxPromptsPerWindow: Int = TileLinkActivationGate.defaultMaxPromptsPerWindow,
    now: @escaping () -> Date = Date.init
  ) {
    self.gestureWindow = max(0, gestureWindow)
    self.cancelCooldown = max(0, cancelCooldown)
    self.rateLimitWindow = max(0, rateLimitWindow)
    self.maxPromptsPerWindow = max(1, maxPromptsPerWindow)
    self.now = now
  }

  /// Records a genuine native touch, pointer, or key interaction on the host WebView.
  mutating func recordNativeGesture() {
    lastGestureAt = now()
    lastGestureConsumed = false
  }

  /// Verifies and consumes the latest native gesture if within the recency window,
  /// outside any post-cancel cooldown, and below the per-tile sliding-window rate limit.
  /// `requiringGesture` is false only while an assistive technology that sends no touch
  /// is running; the cooldown and rate limit still apply.
  mutating func consumeGestureIfAllowed(requiringGesture: Bool = true) -> Bool {
    let timestamp = now()

    if let cooldownUntil {
      guard timestamp >= cooldownUntil else { return false }
    }

    if requiringGesture {
      guard let lastGestureAt, !lastGestureConsumed else { return false }
      if let cooldownUntil, lastGestureAt < cooldownUntil {
        return false
      }

      let elapsed = timestamp.timeIntervalSince(lastGestureAt)
      guard elapsed >= 0, elapsed <= gestureWindow else { return false }
    }

    pruneExpiredPrompts(relativeTo: timestamp)
    guard recentPromptTimestamps.count < maxPromptsPerWindow else { return false }

    lastGestureConsumed = true
    recentPromptTimestamps.append(timestamp)
    return true
  }

  /// Starts the post-cancel cooldown window and invalidates any unconsumed prior gesture.
  mutating func recordCancellation() {
    let timestamp = now()
    cooldownUntil = timestamp.addingTimeInterval(cancelCooldown)
    lastGestureConsumed = true
  }

  /// Clears all gesture, cooldown, and rate-limit state on teardown.
  mutating func reset() {
    lastGestureAt = nil
    lastGestureConsumed = false
    cooldownUntil = nil
    recentPromptTimestamps.removeAll()
  }

  private mutating func pruneExpiredPrompts(relativeTo timestamp: Date) {
    let window = rateLimitWindow
    recentPromptTimestamps.removeAll { prior in
      let age = timestamp.timeIntervalSince(prior)
      return age < 0 || age >= window
    }
  }
}
