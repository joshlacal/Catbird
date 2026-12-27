import CatbirdShared
import Foundation
import Petrel

/// Projects in-app notification visibility without changing push, pagination, or read state.
enum NotificationListVisibilityPolicy {
  struct PartitionedGroups {
    let visible: [GroupedNotification]
    let filteredAutomated: [GroupedNotification]
    let filteredSpam: [GroupedNotification]
  }

  static func allows(
    _ notification: AppBskyNotificationListNotifications.Notification,
    preferences: NotificationPreferences,
    accountDID: String? = nil,
    now: Date = Date()
  ) -> Bool {
    guard categoryAllows(notification, preferences: preferences) else { return false }
    if isFilteredAutomatedAccount(notification, preferences: preferences, accountDID: accountDID, now: now) {
      return false
    }
    return matchedSuspectedSpamLabel(notification, preferences: preferences, accountDID: accountDID, now: now) == nil
  }

  /// Returns the matched Catbird spam label value when `filterSuspectedSpam` filters this notification,
  /// or `nil` when allowed. `follow-spam` matches only `"follow"` notifications so replies/mentions stay visible.
  static func matchedSuspectedSpamLabel(
    _ notification: AppBskyNotificationListNotifications.Notification,
    preferences: NotificationPreferences,
    accountDID: String? = nil,
    now: Date = Date()
  ) -> String? {
    let follows = notification.author.viewer?.following != nil
    let hideSpam = preferences.filterSuspectedSpam && !follows
    guard hideSpam, socialReasons.contains(notification.reason),
      let labels = notification.author.labels, !labels.isEmpty
    else { return nil }

    let actor = notification.author.did.didString()
    guard actor != accountDID else { return nil }
    let matched = labels.first { label in
      guard label.neg != true, label.exp?.date ?? .distantFuture > now else { return false }
      let source = label.src.didString()
      let val = label.val.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard spamValues.contains(val), NotificationSpamShield.isCatbirdSpamLabeler(source) else { return false }
      if val == NotificationSpamShield.followSpamLabelValue && notification.reason != "follow" {
        return false
      }
      let target = label.uri.uriString()
      guard target == actor || target == "at://\(actor)/app.bsky.actor.profile/self" else { return false }
      return !labels.contains {
        $0.neg == true && $0.src == label.src && $0.uri == label.uri && $0.val.lowercased() == val
          && ($0.exp?.date ?? .distantFuture) > now
      }
    }
    return matched?.val.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  /// Returns `true` when `filterAutomatedAccounts` filters this notification based on
  /// an active self-declared `"bot"` label on the author.
  static func isFilteredAutomatedAccount(
    _ notification: AppBskyNotificationListNotifications.Notification,
    preferences: NotificationPreferences,
    accountDID: String? = nil,
    now: Date = Date()
  ) -> Bool {
    let follows = notification.author.viewer?.following != nil
    let hideBots =
      preferences.filterAutomatedAccounts == .all
      || (preferences.filterAutomatedAccounts == .notFollowing && !follows)
    guard hideBots, socialReasons.contains(notification.reason),
      let labels = notification.author.labels, !labels.isEmpty
    else { return false }

    let actor = notification.author.did.didString()
    guard actor != accountDID else { return false }
    return labels.contains { label in
      guard label.neg != true, label.exp?.date ?? .distantFuture > now else { return false }
      let source = label.src.didString()
      guard label.val == "bot", source == actor else { return false }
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

  /// Partitions groups into visible inbox rows and inspectable `filteredAutomated` / `filteredSpam`
  /// groups caught by Activity Filters, without changing the original groups or their members.
  static func partitionGroups(
    _ groups: [GroupedNotification],
    preferences: NotificationPreferences,
    accountDID: String? = nil,
    now: Date = Date()
  ) -> PartitionedGroups {
    var visibleEntries: [(index: Int, group: GroupedNotification)] = []
    var automatedEntries: [(index: Int, group: GroupedNotification)] = []
    var spamEntries: [(index: Int, group: GroupedNotification)] = []

    for (index, group) in groups.enumerated() {
      let projected = projectGroup(group, preferences: preferences, accountDID: accountDID, now: now)
      if let visible = projected.visible {
        visibleEntries.append((index, visible))
      }
      if let automated = projected.automated {
        automatedEntries.append((index, automated))
      }
      if let spam = projected.spam {
        spamEntries.append((index, spam))
      }
    }

    return PartitionedGroups(
      visible: sortProjectedEntries(visibleEntries),
      filteredAutomated: sortProjectedEntries(automatedEntries),
      filteredSpam: sortProjectedEntries(spamEntries)
    )
  }

  private struct ProjectedGroup {
    let visible: GroupedNotification?
    let automated: GroupedNotification?
    let spam: GroupedNotification?
  }

  private static func projectGroup(
    _ group: GroupedNotification,
    preferences: NotificationPreferences,
    accountDID: String?,
    now: Date
  ) -> ProjectedGroup {
    var kept: [AppBskyNotificationListNotifications.Notification] = []
    var caughtAutomated: [AppBskyNotificationListNotifications.Notification] = []
    var caughtSpam: [AppBskyNotificationListNotifications.Notification] = []

    for item in group.notifications {
      guard categoryAllows(item, preferences: preferences) else { continue }
      if isFilteredAutomatedAccount(item, preferences: preferences, accountDID: accountDID, now: now) {
        caughtAutomated.append(item)
      } else if matchedSuspectedSpamLabel(item, preferences: preferences, accountDID: accountDID, now: now) != nil {
        caughtSpam.append(item)
      } else {
        kept.append(item)
      }
    }

    let visible = projectedGroup(from: group, items: kept, idSuffix: nil)
    let automated = projectedGroup(from: group, items: caughtAutomated, idSuffix: "_filteredAutomated")
    let spam = projectedGroup(from: group, items: caughtSpam, idSuffix: "_filteredSpam")
    return ProjectedGroup(visible: visible, automated: automated, spam: spam)
  }

  private static func projectedGroup(
    from group: GroupedNotification,
    items: [AppBskyNotificationListNotifications.Notification],
    idSuffix: String?
  ) -> GroupedNotification? {
    guard !items.isEmpty else { return nil }
    if items.count == group.notifications.count {
      return group
    }
    return GroupedNotification(
      id: idSuffix.map { "\(group.id)\($0)" } ?? group.id,
      type: group.type,
      notifications: items,
      subjectPost: group.subjectPost,
      parentPost: group.parentPost,
      pageNumber: group.pageNumber
    )
  }

  /// Returns a filtered projection without changing the original groups or their members.
  /// Callers must group notifications by their hydrated subject before projecting them.
  static func visibleGroups(
    _ groups: [GroupedNotification],
    preferences: NotificationPreferences,
    accountDID: String? = nil
  ) -> [GroupedNotification] {
    partitionGroups(groups, preferences: preferences, accountDID: accountDID).visible
  }

  private static func sortProjectedEntries(
    _ entries: [(index: Int, group: GroupedNotification)]
  ) -> [GroupedNotification] {
    entries.sorted { lhs, rhs in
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

extension NotificationsViewModel {
  static func projectNotificationGroups(
    _ groups: [GroupedNotification],
    preferences: NotificationPreferences,
    policy: ModerationPolicy,
    accountDID: String? = nil,
    now: Date = Date()
  ) -> (visible: [GroupedNotification], foldedSpam: [GroupedNotification]) {
    let preferencePartition = NotificationListVisibilityPolicy.partitionGroups(
      groups,
      preferences: preferences,
      accountDID: accountDID,
      now: now
    )
    let partitioned = NotificationModeration.partitionGroups(
      preferencePartition.visible,
      policy: policy,
      now: now
    )
    let foldedSpam = mergeFoldedGroups(
      NotificationModeration.filterPolicyDroppedGroups(preferencePartition.filteredAutomated, policy: policy),
      NotificationModeration.filterPolicyDroppedGroups(preferencePartition.filteredSpam, policy: policy),
      partitioned.foldedSpam
    )
    return (partitioned.visible, foldedSpam)
  }

  static func mergeFoldedGroups(_ sources: [GroupedNotification]...) -> [GroupedNotification] {
    var seen = Set<String>()
    var combined: [GroupedNotification] = []
    for source in sources {
      for group in source where seen.insert(group.id).inserted {
        combined.append(group)
      }
    }
    guard combined.count > 1 else { return combined }
    return combined.enumerated().sorted { lhs, rhs in
      if lhs.element.pageNumber != rhs.element.pageNumber {
        return lhs.element.pageNumber < rhs.element.pageNumber
      }
      let lhsDate = lhs.element.latestNotification.indexedAt.date
      let rhsDate = rhs.element.latestNotification.indexedAt.date
      if lhsDate != rhsDate {
        return lhsDate > rhsDate
      }
      return lhs.offset < rhs.offset
    }.map(\.element)
  }
}
