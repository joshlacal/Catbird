import Foundation

extension Notification.Name {
  static let followingExperienceDidChange = Notification.Name("blue.catbird.following.experienceChanged")
  static let notificationsExperienceDidChange = Notification.Name("blue.catbird.notifications.experienceChanged")
}

/// Each timeline has its own device-local choice. No server preferences or push rules change.
enum FeedExperiencePreferences {
  enum Timeline: String {
    case following, notifications

    func key(for accountDID: String) -> String {
      "blue.catbird.timeline.\(rawValue).classic.\(accountDID)"
    }

    var change: Notification.Name {
      switch self {
      case .following: .followingExperienceDidChange
      case .notifications: .notificationsExperienceDidChange
      }
    }
  }

  static func useClassicFollowing(for accountDID: String, in defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: Timeline.following.key(for: accountDID))
  }

  static func useClassicNotifications(for accountDID: String, in defaults: UserDefaults = .standard) -> Bool {
    defaults.bool(forKey: Timeline.notifications.key(for: accountDID))
  }

  static func setClassicFollowing(_ enabled: Bool, for accountDID: String, in defaults: UserDefaults = .standard) {
    setClassic(enabled, timeline: .following, for: accountDID, in: defaults)
  }

  static func setClassicNotifications(_ enabled: Bool, for accountDID: String, in defaults: UserDefaults = .standard) {
    setClassic(enabled, timeline: .notifications, for: accountDID, in: defaults)
  }

  private static func setClassic(
    _ enabled: Bool, timeline: Timeline, for accountDID: String, in defaults: UserDefaults
  ) {
    let key = timeline.key(for: accountDID)
    guard !accountDID.isEmpty, enabled != defaults.bool(forKey: key) else { return }
    defaults.set(enabled, forKey: key)
    NotificationCenter.default.post(name: timeline.change, object: accountDID)
  }
}
