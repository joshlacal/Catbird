import Foundation

/// Decides when an open conversation counts as read.
///
/// A conversation is read only while its transcript is on screen, scrolled to the
/// bottom, and its scene is active. Four moments re-check that condition and mark
/// the conversation read when it holds:
/// 1. the first settle at the bottom after opening, debounced so a mis-tap
///    followed by an immediate back swipe marks nothing;
/// 2. scrolling back into the bottom;
/// 3. a new incoming message arriving while already at the bottom and active;
/// 4. the scene becoming active while the transcript is already at the bottom.
///
/// The gate is a value type: callers feed it conditions and events and carry out
/// the effects it returns (start or cancel the debounce, publish eligibility,
/// mark the conversation read).
struct ChatReadGate: Equatable, Sendable {
  /// How long the transcript must stay settled at the bottom after opening
  /// before the conversation is marked read.
  static let settleDelay: Duration = .milliseconds(300)

  struct Conditions: Equatable, Sendable {
    var isOnScreen = false
    var isAtBottom = false
    var isSceneActive = false

    /// The single predicate: on screen, at the bottom, scene active.
    var allowsRead: Bool { isOnScreen && isAtBottom && isSceneActive }
  }

  enum Trigger: Equatable, Sendable {
    case firstSettle
    case scrolledToBottom
    case incomingMessage
    case sceneBecameActive
  }

  enum Effect: Equatable, Sendable {
    /// Start the debounce; call `settleElapsed()` when it ends.
    case scheduleSettle
    /// Cancel a running debounce.
    case cancelSettle
    /// Whether arrivals may be marked read as they land (the data source may
    /// clear them without waiting for a trigger).
    case setEligible(Bool)
    case markRead(Trigger)
  }

  private(set) var conditions = Conditions()
  /// True once the first settle completed during this on-screen visit.
  private(set) var hasSettled = false
  private(set) var isSettlePending = false

  /// Arrivals may be marked read without a trigger.
  var isEligible: Bool { hasSettled && conditions.allowsRead }

  init() {}

  mutating func update(_ next: Conditions) -> [Effect] {
    let previous = conditions
    let wasEligible = isEligible
    conditions = next
    var effects: [Effect] = []

    // Leaving the screen ends the visit; coming back settles again.
    if !next.isOnScreen {
      hasSettled = false
    }

    if !hasSettled {
      if next.allowsRead, !isSettlePending {
        isSettlePending = true
        effects.append(.scheduleSettle)
      } else if !next.allowsRead, isSettlePending {
        isSettlePending = false
        effects.append(.cancelSettle)
      }
    } else if next.allowsRead, !previous.allowsRead {
      let becameActive = !previous.isSceneActive && next.isSceneActive
      effects.append(.markRead(becameActive ? .sceneBecameActive : .scrolledToBottom))
    }

    if isEligible != wasEligible {
      effects.insert(.setEligible(isEligible), at: 0)
    }
    return effects
  }

  /// The debounce started by `.scheduleSettle` ran to the end.
  mutating func settleElapsed() -> [Effect] {
    guard isSettlePending else { return [] }
    isSettlePending = false
    guard conditions.allowsRead else { return [] }
    hasSettled = true
    return [.setEligible(true), .markRead(.firstSettle)]
  }

  /// A message from someone else was added to the transcript.
  func incomingMessageArrived() -> [Effect] {
    isEligible ? [.markRead(.incomingMessage)] : []
  }
}

/// Decides whether a Bluesky conversation needs another `updateRead` call.
///
/// `ChatManager` keeps no local unread count for messages that land while the
/// conversation is read-eligible, so the newest incoming message is tracked as
/// well: a new one is acknowledged even when the local count is already zero.
struct ChatReadAckRule: Equatable, Sendable {
  private(set) var acknowledgedIncomingID: String?
  private(set) var hasBaseline = false

  init() {}

  /// Returns true when the read call should be sent now, and records what it covers.
  mutating func shouldSend(localUnreadCount: Int, newestIncomingID: String?) -> Bool {
    defer {
      hasBaseline = true
      acknowledgedIncomingID = newestIncomingID
    }
    if localUnreadCount > 0 { return true }
    // Nothing unread at the first check: whatever is newest was already read.
    guard hasBaseline else { return false }
    guard let newestIncomingID else { return false }
    return newestIncomingID != acknowledgedIncomingID
  }

  /// The read call recorded by `shouldSend` did not reach the server: forget
  /// what it covered, so the next check sends again.
  mutating func sendFailed() {
    acknowledgedIncomingID = nil
  }

  /// A retried read call was accepted: it covers `newestIncomingID`.
  mutating func retrySucceeded(newestIncomingID: String?) {
    acknowledgedIncomingID = newestIncomingID
  }
}
