import Foundation

/// Unread notification count payload shared between the main app and notification widget.
public struct NotificationWidgetData: Codable, Equatable, Sendable {
  public let count: Int
  public let lastUpdated: Date

  public init(count: Int, lastUpdated: Date) {
    self.count = count
    self.lastUpdated = lastUpdated
  }
}
