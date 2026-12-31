import CatbirdMLSCore
import Foundation

/// The Messages tab badge: unread messages summed across conversations that are
/// not muted, for both Bluesky DMs and encrypted chats.
enum ChatUnreadBadge {
  static func total(_ conversations: [(unread: Int, isMuted: Bool)]) -> Int {
    conversations.reduce(0) { sum, convo in
      convo.isMuted ? sum : sum + max(0, convo.unread)
    }
  }

  /// Returns the effective unread count for badge calculation: server/MLS unread count
  /// when positive, otherwise 1 if manually marked unread, or 0.
  static func effectiveUnread(serverUnread: Int, isManuallyUnread: Bool) -> Int {
    if serverUnread > 0 {
      return serverUnread
    }
    return isManuallyUnread ? 1 : 0
  }
}

/// Where an encrypted chat's mute lives: an end date in the App Group defaults,
/// per account and conversation. Read by the list, the badge and the info screen.
enum MLSConversationMuteStore {
  static func key(accountDID: String, conversationID: String) -> String {
    "mls.mutedUntil.\(accountDID.lowercased()).\(conversationID)"
  }

  static var defaults: UserDefaults {
    UserDefaults(suiteName: MLSAppGroupStorage.appGroupIdentifier) ?? .standard
  }

  static func mutedUntil(
    accountDID: String,
    conversationID: String,
    in defaults: UserDefaults = Self.defaults
  ) -> Date? {
    let seconds = defaults.double(forKey: key(accountDID: accountDID, conversationID: conversationID))
    return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
  }

  static func isMuted(
    accountDID: String,
    conversationID: String,
    now: Date = Date(),
    in defaults: UserDefaults = Self.defaults
  ) -> Bool {
    guard let until = mutedUntil(accountDID: accountDID, conversationID: conversationID, in: defaults) else {
      return false
    }
    return until > now
  }

  /// Mutes until `until`, or unmutes when `until` is nil.
  static func setMuted(
    until: Date?,
    accountDID: String,
    conversationID: String,
    in defaults: UserDefaults = Self.defaults
  ) {
    let key = key(accountDID: accountDID, conversationID: conversationID)
    if let until {
      defaults.set(until.timeIntervalSince1970, forKey: key)
    } else {
      defaults.removeObject(forKey: key)
    }
  }
}
