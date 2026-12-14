import CatbirdShared
import Foundation
import Petrel

/// Projects in-app notification visibility without changing push, pagination, or read state.
enum NotificationListVisibilityPolicy {
  static func allows(
    _ notification: AppBskyNotificationListNotifications.Notification,
    preferences: NotificationPreferences,
    accountDID: String? = nil
  ) -> Bool {
    guard categoryAllows(notification, preferences: preferences) else { return false }
    let follows = notification.author.viewer?.following != nil
    let hideBots =
      preferences.filterAutomatedAccounts == .all
      || (preferences.filterAutomatedAccounts == .notFollowing && !follows)
    let hideSpam = preferences.filterSuspectedSpam && !follows
    guard hideBots || hideSpam, socialReasons.contains(notification.reason),
      let labels = notification.author.labels, !labels.isEmpty
    else { return true }

    let actor = notification.author.did.didString()
    guard actor != accountDID else { return true }
    let now = Date()
    return !labels.contains { label in
      guard label.neg != true, label.exp?.date ?? .distantFuture > now else { return false }
      let source = label.src.didString()
      let bot = hideBots && label.val == "bot" && source == actor
      let spam = hideSpam && spamValues.contains(label.val) && NotificationSpamShield.isCatbirdSpamLabeler(source)
      guard bot || spam else { return false }
      let target = label.uri.uriString()
      guard target == actor || target == "at://\(actor)/app.bsky.actor.profile/self" else { return false }
      return !labels.contains {
        $0.neg == true && $0.src == label.src && $0.uri == label.uri && $0.val == label.val
          && ($0.exp?.date ?? .distantFuture) > now
      }
    }
  }

  private static func categoryAllows(
    _ notification: AppBskyNotificationListNotifications.Notification,
    preferences: NotificationPreferences
  ) -> Bool {
    switch notification.reason {
    case "follow": allows(preferences.follow, author: notification.author)
    case "like": allows(preferences.like, author: notification.author)
    case "like-via-repost": allows(preferences.likeViaRepost, author: notification.author)
    case "mention": allows(preferences.mention, author: notification.author)
    case "quote": allows(preferences.quote, author: notification.author)
    case "reply": allows(preferences.reply, author: notification.author)
    case "repost": allows(preferences.repost, author: notification.author)
    case "repost-via-repost": allows(preferences.repostViaRepost, author: notification.author)
    case "starterpack-joined": preferences.starterpackJoined.list
    case "subscribed-post": preferences.subscribedPost.list
    case "unverified": preferences.unverified.list
    case "verified": preferences.verified.list
    default: true
    }
  }

  /// Returns a filtered projection without changing the original groups or their members.
  /// Callers must group notifications by their hydrated subject before projecting them.
  static func visibleGroups(
    _ groups: [GroupedNotification],
    preferences: NotificationPreferences,
    accountDID: String? = nil
  ) -> [GroupedNotification] {
    let visible = groups.enumerated().compactMap { index, group -> (index: Int, group: GroupedNotification)? in
      let notifications = group.notifications.filter {
        allows($0, preferences: preferences, accountDID: accountDID)
      }
      guard !notifications.isEmpty else { return nil }
      if notifications.count == group.notifications.count {
        return (index, group)
      }

      let projected = GroupedNotification(
        id: group.id,
        type: group.type,
        notifications: notifications,
        subjectPost: group.subjectPost,
        parentPost: group.parentPost,
        pageNumber: group.pageNumber
      )
      return (index, projected)
    }

    return visible.sorted { lhs, rhs in
      if lhs.group.pageNumber != rhs.group.pageNumber {
        return lhs.group.pageNumber < rhs.group.pageNumber
      }
      let lhsDate = lhs.group.latestNotification.indexedAt.date
      let rhsDate = rhs.group.latestNotification.indexedAt.date
      if lhsDate != rhsDate {
        return lhsDate > rhsDate
      }
      return lhs.index < rhs.index
    }.map { $0.group }
  }

  private static let socialReasons: Set<String> = [
    "follow", "like", "like-via-repost", "mention", "quote", "reply", "repost",
    "repost-via-repost", "starterpack-joined", "subscribed-post", "contact-match"
  ]

  private static let spamValues = NotificationSpamShield.spamLabelValues.union([AutomatedFunnelLabelPolicy.labelValue])

  private static func allows(
    _ preference: AppBskyNotificationDefs.FilterablePreference,
    author: AppBskyActorDefs.ProfileView
  ) -> Bool {
    guard preference.list else { return false }
    // Unknown include values follow the upstream fallback to "all".
    guard preference.include == "follows" else { return true }
    // Missing relationship data cannot establish that the viewer follows this author.
    return author.viewer?.following != nil
  }
}
