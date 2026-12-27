import Foundation
import OSLog

/// Centralized logging configuration for Catbird
/// Provides standardized OSLog categories for consistent debugging across the app
extension OSLog {
  // MARK: - Subsystem

  /// Common subsystem identifier for all Catbird logs
  static let subsystem = "blue.catbird"

  // MARK: - Core System Categories

  /// State invalidation and event coordination
  static let stateInvalidation = OSLog(subsystem: subsystem, category: "StateInvalidation")

  // MARK: - Feed System Categories

  /// Feed model state changes
  static let feedModel = OSLog(subsystem: subsystem, category: "FeedModel")

  // MARK: - Post System Categories

  /// Post creation and management
  static let postManager = OSLog(subsystem: subsystem, category: "PostManager")
}

/// Convenience methods for common logging patterns
extension Logger {
  /// Log an error with context
  func logError(_ error: Error, context: String = "", additionalInfo: [String: Any] = [:]) {
    var message = "Error: \(error.localizedDescription)"
    if !context.isEmpty {
      message += " [Context: \(context)]"
    }
    if !additionalInfo.isEmpty {
      let infoString = additionalInfo.map { "\($0.key): \($0.value)" }.joined(separator: ", ")
      message += " [Info: \(infoString)]"
    }
    self.error("\(message)")
  }
}
