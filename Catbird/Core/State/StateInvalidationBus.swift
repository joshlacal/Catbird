import Foundation
import OSLog
import Petrel

/// Events that can trigger state invalidation across the app
enum StateInvalidationEvent {
  case postCreated(AppBskyFeedDefs.PostView)
  case postEdited(AppBskyFeedDefs.PostView)
  case replyCreated(AppBskyFeedDefs.PostView, parentUri: String)
  case postLiked(uri: String)
  case postUnliked(uri: String)
  case postReposted(uri: String)
  case postUnreposted(uri: String)
  case accountSwitched
  case authenticationCompleted  // Fired when authentication becomes available
  case feedUpdated(FetchType)
  case profileUpdated(did: String)
  case threadUpdated(rootUri: String)
  case chatMessageReceived
  case notificationsUpdated
  case feedListChanged  // New event for when feeds are added/removed
  case mlsConversationListChanged
}

/// Central event bus for coordinating state invalidation across the app
/// This solves the core issue where views don't refresh after mutations
@MainActor
final class StateInvalidationBus {
  // MARK: - Properties
  
  private let logger = Logger(OSLog.stateInvalidation)
  
  /// Weak wrapper for subscribers
  private struct WeakSubscriber {
    weak var value: (any StateInvalidationSubscriber)?
  }

  private final class MLSConversationListSubscriber: StateInvalidationSubscriber {
    let continuation: AsyncStream<Void>.Continuation

    init(continuation: AsyncStream<Void>.Continuation) {
      self.continuation = continuation
    }

    func isInterestedIn(_ event: StateInvalidationEvent) -> Bool {
      if case .mlsConversationListChanged = event { return true }
      return false
    }

    func handleStateInvalidation(_ event: StateInvalidationEvent) async {
      continuation.yield()
    }
  }

  /// Zero-allocation throttle key avoiding String interpolation on hot event bursts.
  private enum ThrottleKey: Hashable {
    case postCreated
    case postEdited(String)
    case replyCreated
    case postLiked
    case postUnliked
    case postReposted
    case postUnreposted
    case accountSwitched
    case authenticationCompleted
    case feedUpdated(String)
    case profileUpdated(String)
    case threadUpdated(String)
    case chatMessageReceived
    case notificationsUpdated
    case feedListChanged
    case mlsConversationListChanged
  }

  /// Subscribers to state invalidation events
  private var subscribers: [WeakSubscriber] = []
  
  /// Bounded ring buffer of recent events for debugging (keep last 50 events without O(N) front shifts)
  private let maxHistorySize = 50
  private var historyRing: [StateInvalidationEvent?] = Array(repeating: nil, count: 50)
  private var historyWriteIndex = 0
  private var historyCount = 0
  
  /// Monotonic throttling to prevent overeager invalidation
  private let clock = ContinuousClock()
  private var lastEventTimes: [ThrottleKey: ContinuousClock.Instant] = Dictionary(minimumCapacity: 32)
  private let throttleDuration: Duration = .milliseconds(500)
  
  // MARK: - Subscription Management
  
  /// Compacts deallocated subscriber entries
  private func compact() {
    subscribers.removeAll { $0.value == nil }
  }
  
  /// Subscribe to state invalidation events
  func subscribe(_ subscriber: StateInvalidationSubscriber) {
    compact()
    guard !subscribers.contains(where: { $0.value === subscriber }) else {
      logger.debug("Subscriber already subscribed: \(type(of: subscriber))")
      return
    }
    subscribers.append(WeakSubscriber(value: subscriber))
    logger.debug("New subscriber added: \(type(of: subscriber))")
  }
  
  /// Unsubscribe from state invalidation events
  func unsubscribe(_ subscriber: StateInvalidationSubscriber) {
    subscribers.removeAll { $0.value == nil || $0.value === subscriber }
    logger.debug("Subscriber removed: \(type(of: subscriber))")
  }

  func withMLSConversationListChanges(
    bufferingPolicy: AsyncStream<Void>.Continuation.BufferingPolicy = .bufferingNewest(1),
    _ observe: @MainActor (AsyncStream<Void>) async -> Void
  ) async {
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: bufferingPolicy)
    let subscriber = MLSConversationListSubscriber(continuation: continuation)
    subscribe(subscriber)
    // Task cancellation can finish stream iteration from another executor. Keep bus
    // cleanup on the main actor by tying it to the observing task's scope.
    defer {
      unsubscribe(subscriber)
      continuation.finish()
    }
    await observe(stream)
  }

  // MARK: - Event Broadcasting
  
  /// Notify all subscribers of a state invalidation event
  @MainActor
  func notify(_ event: StateInvalidationEvent) {
    let key = throttleKey(event)
    let now = clock.now
    
    // Check if we should throttle this event
    if let lastTime = lastEventTimes[key],
       lastTime.duration(to: now) < throttleDuration {
      logger.debug("Throttling event: \(self.eventDescription(event))")
      return
    }
    
    lastEventTimes[key] = now
    logger.debug("Broadcasting event: \(self.eventDescription(event))")
    
    // Record in O(1) ring buffer
    historyRing[historyWriteIndex] = event
    historyWriteIndex = (historyWriteIndex + 1) % maxHistorySize
    if historyCount < maxHistorySize {
      historyCount += 1
    }
    
    // Notify interested subscribers and track dead weak slots in a single pass
    var hasNilSubscriber = false
    for entry in subscribers {
      guard let subscriber = entry.value else {
        hasNilSubscriber = true
        continue
      }
      if subscriber.isInterestedIn(event) {
        Task { @MainActor in
          await subscriber.handleStateInvalidation(event)
        }
      }
    }
    if hasNilSubscriber {
      compact()
    }
  }
  
  // MARK: - Convenience Methods
  
  /// Convenience method for post creation events
  @MainActor
  func notifyPostCreated(_ post: AppBskyFeedDefs.PostView) {
    notify(.postCreated(post))
  }

  /// Convenience method for confirmed post edit events
  @MainActor
  func notifyPostEdited(_ post: AppBskyFeedDefs.PostView) {
    notify(.postEdited(post))
  }
  
  /// Convenience method for reply creation events
  @MainActor
  func notifyReplyCreated(_ reply: AppBskyFeedDefs.PostView, parentUri: String) {
    notify(.replyCreated(reply, parentUri: parentUri))
  }
  
  /// Convenience method for account switching
  @MainActor
  func notifyAccountSwitched() {
    notify(.accountSwitched)
  }
  
  /// Convenience method for authentication completion
  @MainActor
  func notifyAuthenticationCompleted() {
    notify(.authenticationCompleted)
  }
  
  /// Convenience method for feed updates
  @MainActor
  func notifyFeedUpdated(_ fetchType: FetchType) {
    notify(.feedUpdated(fetchType))
  }
  
  /// Convenience method for profile updates
  @MainActor
  func notifyProfileUpdated(_ did: String) {
    notify(.profileUpdated(did: did))
  }
  
  /// Convenience method for thread updates
  @MainActor
  func notifyThreadUpdated(_ rootUri: String) {
    notify(.threadUpdated(rootUri: rootUri))
  }
  
  // MARK: - Debugging
  
  /// Get recent event history for debugging
  func getEventHistory() -> [StateInvalidationEvent] {
    guard historyCount > 0 else { return [] }
    var ordered: [StateInvalidationEvent] = []
    ordered.reserveCapacity(historyCount)
    let startIndex = historyCount == maxHistorySize ? historyWriteIndex : 0
    for offset in 0..<historyCount {
      let idx = (startIndex + offset) % maxHistorySize
      if let event = historyRing[idx] {
        ordered.append(event)
      }
    }
    return ordered
  }
  
  /// Get current subscriber count
  var subscriberCount: Int {
    compact()
    return subscribers.count
  }
  
  /// Clear event history
  func clearHistory() {
    for idx in 0..<maxHistorySize {
      historyRing[idx] = nil
    }
    historyWriteIndex = 0
    historyCount = 0
    logger.debug("Event history cleared")
  }
  
  /// Clear throttle cache (useful for testing)
  func clearThrottleCache() {
    lastEventTimes.removeAll(keepingCapacity: true)
  }
  
  // MARK: - Private Helpers
  
  /// Generate a zero-allocation key for throttling similar events
  private func throttleKey(_ event: StateInvalidationEvent) -> ThrottleKey {
    switch event {
    case .postCreated:
      return .postCreated
    case .postEdited(let post):
      return .postEdited(post.uri.uriString())
    case .replyCreated:
      return .replyCreated
    case .postLiked:
      return .postLiked
    case .postUnliked:
      return .postUnliked
    case .postReposted:
      return .postReposted
    case .postUnreposted:
      return .postUnreposted
    case .accountSwitched:
      return .accountSwitched
    case .authenticationCompleted:
      return .authenticationCompleted
    case .feedUpdated(let fetchType):
      return .feedUpdated(fetchType.identifier)
    case .profileUpdated(let did):
      return .profileUpdated(did)
    case .threadUpdated(let rootUri):
      return .threadUpdated(rootUri)
    case .chatMessageReceived:
      return .chatMessageReceived
    case .notificationsUpdated:
      return .notificationsUpdated
    case .feedListChanged:
      return .feedListChanged
    case .mlsConversationListChanged:
      return .mlsConversationListChanged
    }
  }

  private func eventDescription(_ event: StateInvalidationEvent) -> String {
    switch event {
    case .postCreated(let post):
      return "postCreated(uri: \(post.uri))"
    case .postEdited(let post):
      return "postEdited(uri: \(post.uri), cid: \(post.cid.string))"
    case .replyCreated(let reply, let parentUri):
      return "replyCreated(uri: \(reply.uri), parent: \(parentUri))"
    case .postLiked(let uri):
      return "postLiked(uri: \(uri))"
    case .postUnliked(let uri):
      return "postUnliked(uri: \(uri))"
    case .postReposted(let uri):
      return "postReposted(uri: \(uri))"
    case .postUnreposted(let uri):
      return "postUnreposted(uri: \(uri))"
    case .accountSwitched:
      return "accountSwitched"
    case .authenticationCompleted:
      return "authenticationCompleted"
    case .feedUpdated(let fetchType):
      return "feedUpdated(type: \(fetchType.identifier))"
    case .profileUpdated(let did):
      return "profileUpdated(did: \(did))"
    case .threadUpdated(let rootUri):
      return "threadUpdated(root: \(rootUri))"
    case .chatMessageReceived:
      return "chatMessageReceived"
    case .notificationsUpdated:
      return "notificationsUpdated"
    case .feedListChanged:
      return "feedListChanged"
    case .mlsConversationListChanged:
      return "mlsConversationListChanged"
    }
  }
}

/// Protocol for objects that want to receive state invalidation events
protocol StateInvalidationSubscriber: AnyObject {
  /// Handle a state invalidation event
  @MainActor
  func handleStateInvalidation(_ event: StateInvalidationEvent) async
  
  /// Check if this subscriber is interested in a specific event
  /// Default implementation returns true for backward compatibility
  @MainActor
  func isInterestedIn(_ event: StateInvalidationEvent) -> Bool
}

/// Default implementation that maintains backward compatibility
extension StateInvalidationSubscriber {
  func isInterestedIn(_ event: StateInvalidationEvent) -> Bool {
    return true // By default, receive all events (current behavior)
  }
}

/// Extension to add debugging capabilities
extension StateInvalidationBus {
  /// Generate a debug report of the current state
  func generateDebugReport() -> String {
    let history = getEventHistory()
    var report = "=== StateInvalidationBus Debug Report ===\n"
    report += "Subscribers: \(subscriberCount)\n"
    report += "Recent Events (\(history.count)):\n"
    
    for (index, event) in history.enumerated() {
      report += "  \(index + 1). \(eventDescription(event))\n"
    }
    
    return report
  }
}
