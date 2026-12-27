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
      let subjectForPost: AppBskyFeedDefs.PostView?
      switch group.type {
      case .reply, .mention, .quote:
        subjectForPost = group.subjectPost
      default:
        subjectForPost = nil
      }

      // A spam signal may move an item to the drawer, but it cannot override a separate
      // moderation decision that removes the post or author from all lists.
      if let post = subjectForPost, policy.listFilter(post: post) {
        let reason = group.notifications.first?.reason
        let hasSpam =
          hasSpamLabel(in: post.labels, reason: reason, policy: policy, now: now)
          || hasSpamLabel(in: post.author.labels, reason: reason, policy: policy, now: now)
        guard hasSpam,
          policy.decide(post: post).ui(.contentList).filters.allSatisfy({
            NotificationSpamShield.spamLabelApplies($0.definition.identifier, toNotificationReason: reason)
          })
        else { continue }
      }

      var kept: [Notification] = []
      var folded: [Notification] = []
      kept.reserveCapacity(group.notifications.count)

      for item in group.notifications {
        if spamSignal(for: item, subjectPost: subjectForPost, policy: policy, now: now) != nil {
          if !isPolicyListFiltered(item, policy: policy, ignoringSpam: true) {
            folded.append(item)
          }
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

  private static func isPolicyListFiltered(
    _ notification: Notification, policy: ModerationPolicy, ignoringSpam: Bool = false
  ) -> Bool {
    let list = decision(for: notification, policy: policy).ui(.contentList)
    if list.filters.contains(where: { $0.definition.identifier == "!hide" }) { return true }
    if notification.author.viewer?.following != nil { return false }
    if ignoringSpam {
      return list.filters.contains {
        !NotificationSpamShield.spamLabelApplies($0.definition.identifier, toNotificationReason: notification.reason)
      }
    }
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
        $0.did.caseInsensitiveCompare(srcDID) == .orderedSame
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
        decision.addLabel(label, target: .content, options: options)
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
