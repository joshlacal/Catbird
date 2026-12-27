import CatbirdShared
import Foundation
import Petrel

/// What the notifications list needs from the engine: which groups it shows
/// and which authors it moderates. Mirrors `shouldFilterNotif`
/// (`state/queries/notifications/util.ts`) and the subject-post filter in
/// `state/queries/notifications/feed.ts` upstream, augmented with Catbird's
/// zero-latency anti-spam label & structural reply-cloak shield.
enum NotificationModeration {
  typealias Notification = AppBskyNotificationListNotifications.Notification

  /// Partitions groups into clean visible inbox rows and groups folded by the
  /// spam/cloak shield. Standard moderation drops (such as `!hide` or adult-off)
  /// remain completely hidden and do not appear in `foldedSpam`.
  static func partitionGroups(
    _ groups: [GroupedNotification],
    policy: ModerationPolicy,
    now: Date = Date()
  ) -> (visible: [GroupedNotification], foldedSpam: [GroupedNotification]) {
    var visible: [GroupedNotification] = []
    var foldedSpam: [GroupedNotification] = []
    visible.reserveCapacity(groups.count)

    for group in groups {
      let subjectForPost = subjectPostForModeration(in: group)

      if let post = subjectForPost, policy.listFilter(post: post) {
        let postReason = group.notifications.first?.reason
        if !hasNonSpamPolicyFilter(for: post, reason: postReason, policy: policy),
          hasSpamLabel(in: post.labels, reason: postReason, policy: policy, now: now)
            || hasSpamLabel(in: post.author.labels, reason: postReason, policy: policy, now: now)
        {
          if let surviving = keepingNonHardDroppedNotifications(in: group, policy: policy) {
            foldedSpam.append(surviving)
          }
        }
        continue
      }

      var kept: [Notification] = []
      var folded: [Notification] = []
      kept.reserveCapacity(group.notifications.count)

      for item in group.notifications {
        if isHardDroppedByPolicy(item, policy: policy) {
          continue
        }
        if spamSignal(for: item, subjectPost: subjectForPost, policy: policy, now: now) != nil {
          folded.append(item)
        } else if !isPolicyListFiltered(item, policy: policy) {
          kept.append(item)
        }
      }

      if !kept.isEmpty {
        if kept.count == group.notifications.count {
          visible.append(group)
        } else {
          visible.append(
            GroupedNotification(
              id: group.id, type: group.type, notifications: kept,
              subjectPost: group.subjectPost, parentPost: group.parentPost, pageNumber: group.pageNumber)
          )
        }
      }

      if !folded.isEmpty {
        if folded.count == group.notifications.count {
          foldedSpam.append(group)
        } else {
          foldedSpam.append(
            GroupedNotification(
              id: "\(group.id)_foldedSpam", type: group.type, notifications: folded,
              subjectPost: group.subjectPost, parentPost: group.parentPost, pageNumber: group.pageNumber)
          )
        }
      }
    }

    return (visible, foldedSpam)
  }

  /// The group as the list shows it: `nil` when it is dropped or folded as spam,
  /// else the group with only the notifications whose authors and structure pass.
  static func visibleGroup(_ group: GroupedNotification, policy: ModerationPolicy, now: Date = Date()) -> GroupedNotification? {
    partitionGroups([group], policy: policy, now: now).visible.first
  }

  /// Evaluates Catbird's zero-latency spam label and structural reply-cloak shield
  /// for one notification (and optional hydrated `subjectPost`).
  static func spamSignal(
    for notification: Notification,
    subjectPost: AppBskyFeedDefs.PostView? = nil,
    policy: ModerationPolicy,
    now: Date = Date()
  ) -> NotificationSpamSignal? {
    // 1. Active Catbird / Bluesky spam labels on notification, author, or hydrated subject post.
    let labelSets: [[ComAtprotoLabelDefs.Label]?] = [
      notification.labels,
      notification.author.labels,
      subjectPost?.labels,
      subjectPost?.author.labels
    ]
    for labels in labelSets {
      if let val = firstTrustedActiveSpamLabel(in: labels, reason: notification.reason, policy: policy, now: now) {
        return .spamLabel(val)
      }
    }

    // 2. Local zero-latency structural cloak signals (V1 self-URI + V2 own-repo cold mention).
    let feedPost =
      notification.record.decoded(AppBskyFeedPost.self)
      ?? subjectPost?.record.decoded(AppBskyFeedPost.self)
    return NotificationSpamShield.evaluateStructuralCloak(
      reason: notification.reason,
      postURI: notification.uri.uriString(),
      authorDID: notification.author.did.didString(),
      replyParentURI: feedPost?.reply?.parent.uri.uriString(),
      replyRootURI: feedPost?.reply?.root.uri.uriString(),
      recipientDID: policy.accountDID,
      isAuthorFollowed: notification.author.viewer?.following != nil
    )
  }

  /// A notification is dropped/folded when it trips the spam/cloak shield, when its
  /// author carries `!hide`, and otherwise when the author's account and profile
  /// labels and the notification's own labels filter it from lists, unless the
  /// viewer follows the author.
  ///
  /// Upstream also drops authors labelled `!takedown`. That value has no
  /// definition in the engine and the AppView delivers no notifications from
  /// accounts it has taken down, so it is not evaluated here.
  static func isListFiltered(_ notification: Notification, policy: ModerationPolicy, now: Date = Date()) -> Bool {
    if spamSignal(for: notification, policy: policy, now: now) != nil {
      return true
    }
    return isPolicyListFiltered(notification, policy: policy)
  }

  private static func isPolicyListFiltered(_ notification: Notification, policy: ModerationPolicy) -> Bool {
    let list = decision(for: notification, policy: policy).ui(.contentList)
    if list.filters.contains(where: { $0.labelCause?.labelDef.identifier == "!hide" }) { return true }
    if notification.author.viewer?.following != nil { return false }
    return list.filter
  }

  static var automatedAccountReasonTitle: String {
    String(
      localized: "Automated Account",
      comment: "Folded notification badge for an account filtered as an automated bot."
    )
  }

  /// Returns human-readable reason pill titles explaining why `group` was folded
  /// (e.g. `"Automated Account"`, `"Follow Spam"`, `"Automated Promo Funnel"`, `"Cloaked Reply"`).
  static func foldedReasonTitles(
    for group: GroupedNotification,
    policy: ModerationPolicy,
    preferences: NotificationPreferences,
    accountDID: String? = nil,
    now: Date = Date()
  ) -> [String] {
    let subjectForPost: AppBskyFeedDefs.PostView?
    switch group.type {
    case .reply, .mention, .quote:
      subjectForPost = group.subjectPost
    default:
      subjectForPost = nil
    }

    var seen = Set<String>()
    var reasons: [String] = []

    func appendReason(_ title: String) {
      if seen.insert(title).inserted {
        reasons.append(title)
      }
    }

    for item in group.notifications {
      if NotificationListVisibilityPolicy.isFilteredAutomatedAccount(
        item,
        preferences: preferences,
        accountDID: accountDID,
        now: now
      ) {
        appendReason(automatedAccountReasonTitle)
      }
      if let matchedVal = NotificationListVisibilityPolicy.matchedSuspectedSpamLabel(
        item,
        preferences: preferences,
        accountDID: accountDID,
        now: now
      ) {
        appendReason(AccountLabelPresentation.builtInName(matchedVal))
      }
      if let signal = spamSignal(for: item, subjectPost: subjectForPost, policy: policy, now: now) {
        appendReason(reasonTitle(for: signal))
      }
    }

    if reasons.isEmpty, let post = subjectForPost {
      let postReason = group.notifications.first?.reason
      if let val = firstTrustedActiveSpamLabel(in: post.labels, reason: postReason, policy: policy, now: now)
        ?? firstTrustedActiveSpamLabel(in: post.author.labels, reason: postReason, policy: policy, now: now)
      {
        appendReason(AccountLabelPresentation.builtInName(val))
      }
    }

    return reasons
  }

  static func reasonTitle(for signal: NotificationSpamSignal) -> String {
    switch signal {
    case .spamLabel(let val):
      AccountLabelPresentation.builtInName(val)
    case .selfURIReplyCloak:
      String(localized: "Cloaked Reply", comment: "Folded spam badge for a self-URI reply cloak.")
    case .ownRepoColdMentionCloak:
      String(localized: "Cold-Mention Cloak", comment: "Folded spam badge for an own-repo cold-mention cloak.")
    }
  }

  private static func hasSpamLabel(
    in labels: [ComAtprotoLabelDefs.Label]?,
    reason: String?,
    policy: ModerationPolicy,
    now: Date
  ) -> Bool {
    firstTrustedActiveSpamLabel(in: labels, reason: reason, policy: policy, now: now) != nil
  }

  private static func firstTrustedActiveSpamLabel(
    in labels: [ComAtprotoLabelDefs.Label]?,
    reason: String?,
    policy: ModerationPolicy,
    now: Date
  ) -> String? {
    guard let labels, !labels.isEmpty else { return nil }

    struct LabelKey: Hashable {
      let src: String
      let uri: String
      let val: String
    }

    var negatedKeys = Set<LabelKey>()
    for label in labels where label.neg == true {
      negatedKeys.insert(
        LabelKey(
          src: label.src.didString().lowercased(),
          uri: label.uri.uriString(),
          val: label.val.lowercased()
        )
      )
    }

    for label in labels {
      if label.neg == true { continue }
      if let exp = label.exp, exp.date <= now { continue }

      let val = label.val.lowercased()
      guard NotificationSpamShield.spamLabelApplies(val, toNotificationReason: reason) else { continue }

      let srcDID = label.src.didString()
      let key = LabelKey(src: srcDID.lowercased(), uri: label.uri.uriString(), val: val)
      if negatedKeys.contains(key) { continue }

      let subscribedLabeler = policy.prefs.labelers.first {
        $0.did.didString().caseInsensitiveCompare(srcDID) == .orderedSame
      }
      let isTrusted = subscribedLabeler != nil || NotificationSpamShield.isCatbirdSpamLabeler(srcDID)
      guard isTrusted else { continue }

      // Respect an explicit user preference to ignore this spam label.
      let explicitPref = subscribedLabeler?.labels[val] ?? policy.prefs.labels[val]
      if explicitPref == .ignore { continue }

      return val
    }
    return nil
  }

  /// `moderateNotification` upstream: the author's account and profile labels
  /// plus the labels on the notification record.
  static func decision(for notification: Notification, policy: ModerationPolicy) -> ModerationDecision {
    var decision = policy.decide(profile: notification.author)
    if let labels = notification.labels, !labels.isEmpty {
      let options = policy.options()
      for label in labels {
        decision.addLabel(.content, label, options: options)
      }
    }
    return decision
  }

  /// `ui(.avatar)` for a notification author: a concealed avatar is drawn as
  /// the neutral placeholder and never requested.
  static func concealsAvatar(of author: AppBskyActorDefs.ProfileView, policy: ModerationPolicy) -> Bool {
    policy.decide(profile: author).ui(.avatar).blur
  }
}

extension NotificationModeration {
  /// Removes groups and notifications that must be completely dropped by `ModerationPolicy`
  /// (such as `!hide`, adult-off, or non-spam label hides) before activity-filtered groups
  /// are placed in the inspectable Filtered drawer.
  static func filterPolicyDroppedGroups(
    _ groups: [GroupedNotification],
    policy: ModerationPolicy
  ) -> [GroupedNotification] {
    var surviving: [GroupedNotification] = []
    surviving.reserveCapacity(groups.count)

    for group in groups {
      if let post = subjectPostForModeration(in: group),
        hasNonSpamPolicyFilter(for: post, reason: group.notifications.first?.reason, policy: policy)
      {
        continue
      }

      if let filtered = keepingNonHardDroppedNotifications(in: group, policy: policy) {
        surviving.append(filtered)
      }
    }

    return surviving
  }

  private static func subjectPostForModeration(in group: GroupedNotification) -> AppBskyFeedDefs.PostView? {
    switch group.type {
    case .reply, .mention, .quote:
      return group.subjectPost
    default:
      return nil
    }
  }

  private static func keepingNonHardDroppedNotifications(
    in group: GroupedNotification,
    policy: ModerationPolicy
  ) -> GroupedNotification? {
    let kept = group.notifications.filter { !isHardDroppedByPolicy($0, policy: policy) }
    guard !kept.isEmpty else { return nil }
    if kept.count == group.notifications.count {
      return group
    }
    return GroupedNotification(
      id: group.id, type: group.type, notifications: kept,
      subjectPost: group.subjectPost, parentPost: group.parentPost, pageNumber: group.pageNumber)
  }

  private static func hasNonSpamPolicyFilter(
    for post: AppBskyFeedDefs.PostView,
    reason: String?,
    policy: ModerationPolicy
  ) -> Bool {
    guard policy.listFilter(post: post) else { return false }
    let filters = policy.decide(post: post).ui(.contentList).filters
    return filters.contains { !isFoldableSpamFilterCause($0, reason: reason) }
  }

  private static func isHardDroppedByPolicy(_ notification: Notification, policy: ModerationPolicy) -> Bool {
    let list = decision(for: notification, policy: policy).ui(.contentList)
    if list.filters.contains(where: { $0.labelCause?.labelDef.identifier == "!hide" }) { return true }
    if notification.author.viewer?.following != nil { return false }
    return list.filters.contains { !isFoldableSpamFilterCause($0, reason: notification.reason) }
  }

  private static func isFoldableSpamFilterCause(_ cause: ModerationCause, reason: String?) -> Bool {
    guard
      let identifier = cause.labelCause?.labelDef.identifier
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
    else {
      return false
    }
    return identifier == AutomatedFunnelLabelPolicy.labelValue
      || NotificationSpamShield.spamLabelApplies(identifier, toNotificationReason: reason)
  }
}
