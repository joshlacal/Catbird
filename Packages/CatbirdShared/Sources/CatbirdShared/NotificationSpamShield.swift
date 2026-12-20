import Foundation

/// Local zero-latency classification of spam labels and structural reply-cloaking signals
/// shared by the main Catbird app, `NotificationManager`, and `NotificationServiceExtension`.
///
/// Zero external dependencies so `NotificationServiceExtension` stays under its 15 MB RSS cap
/// and evaluates incoming pushes synchronously in microseconds before label propagation lands.
public enum NotificationSpamSignal: Equatable, Hashable, Sendable {
  /// Carried an active Catbird or Bluesky moderation spam label (e.g. `cloaked-reply`,
  /// `mention-spam`, `solicitation-funnel`, `compromised-account`, `spam`).
  case spamLabel(String)
  /// V1 self-URI reply cloak: a post's `reply.parent.uri` or `reply.root.uri` points to itself.
  case selfURIReplyCloak
  /// V2 own-repo reply cold-mention cloak: an unfollowed author replies inside their own repo
  /// (`reply.parent.uri` authority == author DID) while mentioning an unrelated user.
  case ownRepoColdMentionCloak

  public var reasonCode: String {
    switch self {
    case .spamLabel:
      return "spam_label"
    case .selfURIReplyCloak:
      return "self_uri_reply_cloak"
    case .ownRepoColdMentionCloak:
      return "own_repo_cold_mention_cloak"
    }
  }
}

public struct NotificationSpamVerdict: Equatable, Hashable, Sendable {
  public let signal: NotificationSpamSignal?

  public init(signal: NotificationSpamSignal?) {
    self.signal = signal
  }

  public static let allow = NotificationSpamVerdict(signal: nil)

  public var isSuppressed: Bool { signal != nil }
  public var reasonCode: String? { signal?.reasonCode }
}

public enum NotificationSpamShield {
  /// UserInfo key set by `NotificationServiceExtension` when folding a spam/cloaked social push.
  public static let suppressedForSpamCloakKey = "suppressedForSpamCloak"
  /// UserInfo key naming the matched `NotificationSpamSignal.reasonCode`.
  public static let spamCloakReasonKey = "spamCloakReason"
  /// Passive thread group used when NSE folds spam pushes without the managed filtering entitlement.
  public static let foldedThreadIdentifier = "catbird-spam-folded"

  /// Spam labels emitted by Catbird's anti-spam labeler (`catbird-intel`) and Bluesky moderation.
  public static let spamLabelValues: Set<String> = [
    "spam",
    "cloaked-reply",
    "mention-spam",
    "solicitation-funnel",
    "compromised-account",
    "follow-spam",
    "catbird-spam"
  ]

  /// Follow-spam label value emitted by V10 follow-spam detection.
  /// Applies only to follow notifications (never hides posts or replies).
  public static let followSpamLabelValue = "follow-spam"

  /// First-party Catbird labeler DIDs trusted for Catbird spam labels alongside the user's
  /// subscribed labelers and `moderation.bsky.app`.
  public static let catbirdSpamLabelerDIDs: Set<String> = [
    "did:web:labeler.catbird.blue",
    "did:web:intel.catbird.blue",
    "did:web:catbird.blue"
  ]

  /// Non-social push types (encrypted chat, DMs, device security alerts, circles) that must
  /// never be evaluated as public Bluesky mention/reply spam.
  private static let exemptPushTypes: Set<String> = [
    "chat",
    "chat_message",
    "mls_message",
    "mls_message_request",
    "mls_device_added",
    "deviceadded",
    "circle_activity"
  ]

  public static func isSpamLabelValue(_ rawValue: String) -> Bool {
    spamLabelValues.contains(rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
  }

  /// Whether a spam label value applies to a notification with the given `reason`.
  /// `follow-spam` applies only to `"follow"` notifications so it never hides replies or mentions.
  public static func spamLabelApplies(_ rawValue: String, toNotificationReason rawReason: String?) -> Bool {
    let normalized = rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard spamLabelValues.contains(normalized) else { return false }
    if normalized == followSpamLabelValue {
      let reason = rawReason?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
      return reason == "follow"
    }
    return true
  }

  public static func isCatbirdSpamLabeler(_ did: String) -> Bool {
    guard let normalized = canonicalDID(did) else { return false }
    return catbirdSpamLabelerDIDs.contains(normalized)
  }

  /// Normalizes a DID string (trims whitespace, drops any `#fragment`, lowercases).
  public static func canonicalDID(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let root = String(trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !root.isEmpty else { return nil }
    return root.lowercased()
  }

  /// Normalizes an `at://` URI's scheme and authority casing while preserving the record path.
  public static func canonicalATURI(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count > 5, trimmed.prefix(5).lowercased() == "at://" else { return nil }
    let remainder = trimmed.dropFirst(5)
    guard !remainder.isEmpty else { return nil }
    if let slashIndex = remainder.firstIndex(of: "/") {
      let authority = remainder[..<slashIndex].lowercased()
      guard !authority.isEmpty else { return nil }
      let path = remainder[slashIndex...]
      return "at://\(authority)\(path)"
    }
    return "at://\(remainder.lowercased())"
  }

  /// Extracts the lowercased authority (DID or handle) from an `at://` URI.
  public static func atURIAuthority(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count > 5, trimmed.prefix(5).lowercased() == "at://" else { return nil }
    let remainder = trimmed.dropFirst(5)
    let authority = remainder.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first
    guard let authority, !authority.isEmpty else { return nil }
    return String(authority).lowercased()
  }

  // swiftlint:disable function_parameter_count - Public API matches ATProto push/notification fields
  /// Evaluates local zero-latency structural cloak signals on a notification or push.
  ///
  /// - V1 (`selfURIReplyCloak`): `reply.parent.uri == postURI` or `reply.root.uri == postURI`.
  ///   Deterministic protocol abuse with zero legitimate occurrences; fires even when followed.
  /// - V2 (`ownRepoColdMentionCloak`): `reason == "mention"`, the author is NOT followed by
  ///   the recipient, the reply parent (or thread root when parent is unavailable on a push)
  ///   belongs to `authorDID`, and the recipient is neither the author nor the thread root
  ///   author. Legitimate OP self-threads (`subscribed-post`, followed authors) and direct
  ///   replies (`reason == "reply"`, or replies in a thread started by the recipient) pass.
  public static func evaluateStructuralCloak(
    reason: String,
    postURI: String?,
    authorDID: String?,
    replyParentURI: String?,
    replyRootURI: String?,
    recipientDID: String?,
    isAuthorFollowed: Bool
  ) -> NotificationSpamSignal? {
    // swiftlint:enable function_parameter_count
    let normalizedReason = reason.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let normPostURI = canonicalATURI(postURI)
    let normParentURI = canonicalATURI(replyParentURI)
    let normRootURI = canonicalATURI(replyRootURI)

    // V1: Self-URI reply cloak (reply.parent == post.uri or reply.root == post.uri).
    if let normPostURI, normParentURI == normPostURI || normRootURI == normPostURI {
      return .selfURIReplyCloak
    }

    // V2: Own-repo reply cold-mention cloak. Only applies to unsolicited mentions, preserving
    // direct replies (`reply`), quotes (`quote`), and OP self-thread subscriptions (`subscribed-post`).
    guard normalizedReason == "mention" else { return nil }
    guard !isAuthorFollowed else { return nil }

    guard let normAuthor = canonicalDID(authorDID) ?? atURIAuthority(postURI) else {
      return nil
    }

    if let normRecipient = canonicalDID(recipientDID) {
      if normAuthor == normRecipient { return nil }
      if atURIAuthority(replyRootURI) == normRecipient { return nil }
      if atURIAuthority(replyParentURI) == normRecipient { return nil }
    }

    if let parentAuthority = atURIAuthority(replyParentURI) {
      return parentAuthority == normAuthor ? .ownRepoColdMentionCloak : nil
    }

    // Push payloads from Nest currently include `threadRootUri` without `replyParentUri`.
    // When a cold mention arrives inside an own-repo thread root (`at://<authorDID>/...`),
    // treat it as an own-repo cold-mention cloak.
    if let rootAuthority = atURIAuthority(replyRootURI), rootAuthority == normAuthor {
      return .ownRepoColdMentionCloak
    }

    return nil
  }

  /// Evaluates an APNs / foreground `userInfo` dictionary for Catbird spam labels or structural
  /// reply-cloaking signals. Safe to call in both `NotificationServiceExtension` and
  /// `NotificationManager.foregroundPresentationOptions`.
  public static func evaluatePushUserInfo(
    _ userInfo: [AnyHashable: Any],
    recipientDID: String? = nil,
    isAuthorFollowed: Bool = false
  ) -> NotificationSpamVerdict {
    if let prefolded = prefoldedSpamVerdict(from: userInfo) {
      return prefolded
    }

    if let rawType = stringValue(userInfo, keys: ["type", "kind"])?.lowercased(),
      exemptPushTypes.contains(rawType)
    {
      return .allow
    }

    let reason = stringValue(userInfo, keys: ["reason", "notification_type", "type"]) ?? ""
    if let spamLabel = firstActiveSpamLabel(in: userInfo, reason: reason) {
      return NotificationSpamVerdict(signal: .spamLabel(spamLabel))
    }

    guard !reason.isEmpty, !exemptPushTypes.contains(reason.lowercased()) else {
      return .allow
    }

    let actorDID = stringValue(userInfo, keys: ["actorDid", "actor_did", "senderDid", "sender_did"])
    let eventPath = stringValue(userInfo, keys: ["eventPath", "event_path"])
    let derivedEventURI =
      (actorDID != nil && eventPath?.isEmpty == false)
      ? "at://\(actorDID!)/\(eventPath!)"
      : nil
    let postURI =
      stringValue(userInfo, keys: ["postUri", "post_uri", "uri", "notifUri", "notif_uri"])
      ?? derivedEventURI
      ?? stringValue(userInfo, keys: ["subjectUri", "subject_uri", "subject"])

    let recordReply = extractRecordReplyURIs(from: userInfo)
    let replyParentURI =
      stringValue(userInfo, keys: ["replyParentUri", "reply_parent_uri", "parentUri", "parent_uri"])
      ?? recordReply.parent
    let replyRootURI =
      stringValue(userInfo, keys: ["replyRootUri", "reply_root_uri", "threadRootUri", "thread_root_uri", "rootUri", "root_uri"])
      ?? recordReply.root

    let resolvedRecipient =
      recipientDID ?? stringValue(userInfo, keys: ["recipientDid", "recipient_did", "did"])
    let followed =
      isAuthorFollowed
      || boolValue(userInfo, keys: ["actorFollowed", "actor_followed", "isFollowed", "is_followed"])

    let signal = evaluateStructuralCloak(
      reason: reason,
      postURI: postURI,
      authorDID: actorDID,
      replyParentURI: replyParentURI,
      replyRootURI: replyRootURI,
      recipientDID: resolvedRecipient,
      isAuthorFollowed: followed
    )
    return signal.map { NotificationSpamVerdict(signal: $0) } ?? .allow
  }
}

// MARK: - UserInfo Extraction Helpers

extension NotificationSpamShield {
  fileprivate struct PushLabelKey: Hashable {
    let src: String
    let uri: String
    let val: String
  }

  fileprivate static func prefoldedSpamVerdict(
    from userInfo: [AnyHashable: Any]
  ) -> NotificationSpamVerdict? {
    guard (userInfo[suppressedForSpamCloakKey] as? Bool) == true else { return nil }
    switch (userInfo[spamCloakReasonKey] as? String)?.lowercased() {
    case "self_uri_reply_cloak":
      return NotificationSpamVerdict(signal: .selfURIReplyCloak)
    case "own_repo_cold_mention_cloak":
      return NotificationSpamVerdict(signal: .ownRepoColdMentionCloak)
    default:
      return NotificationSpamVerdict(signal: .spamLabel("spam"))
    }
  }

  fileprivate static func stringValue(_ dict: [AnyHashable: Any], keys: [String]) -> String? {
    for key in keys {
      if let raw = dict[key] as? String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
      }
    }
    return nil
  }

  fileprivate static func boolValue(_ dict: [AnyHashable: Any], keys: [String]) -> Bool {
    for key in keys {
      if let boolVal = dict[key] as? Bool {
        if boolVal { return true }
      } else if let num = dict[key] as? NSNumber {
        if num.boolValue { return true }
      } else if let str = dict[key] as? String {
        let lowered = str.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowered == "true" || lowered == "1" { return true }
      }
    }
    return false
  }

  fileprivate static func firstActiveSpamLabel(
    in userInfo: [AnyHashable: Any],
    reason: String?
  ) -> String? {
    let labelKeys = [
      "labels",
      "spamLabels",
      "spam_labels",
      "catbirdLabels",
      "catbird_labels",
      "spamLabel",
      "spam_label",
      "label"
    ]
    for key in labelKeys {
      guard let raw = userInfo[key] else { continue }
      if let matched = firstActiveSpamLabel(inRawValue: raw, reason: reason) {
        return matched
      }
    }
    return nil
  }

  fileprivate static func firstActiveSpamLabel(inRawValue raw: Any, reason: String?) -> String? {
    if let single = raw as? String {
      return
        single
        .split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        .first { spamLabelApplies($0, toNotificationReason: reason) }
    }
    if let strings = raw as? [String] {
      return
        strings
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        .first { spamLabelApplies($0, toNotificationReason: reason) }
    }
    if let objects = raw as? [[String: Any]] {
      return firstActiveSpamLabel(inObjects: objects, reason: reason)
    }
    return nil
  }

  fileprivate static func firstActiveSpamLabel(inObjects objects: [[String: Any]], reason: String?) -> String? {
    var negated = Set<PushLabelKey>()
    var positives: [PushLabelKey] = []
    for obj in objects {
      guard
        let val = (obj["val"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
        !val.isEmpty
      else { continue }
      let src = (obj["src"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
      let uri = (obj["uri"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let key = PushLabelKey(src: src, uri: uri, val: val)
      if (obj["neg"] as? Bool) == true {
        negated.insert(key)
      } else {
        positives.append(key)
      }
    }
    return positives.first { !negated.contains($0) && spamLabelApplies($0.val, toNotificationReason: reason) }?.val
  }

  fileprivate static func extractRecordReplyURIs(
    from userInfo: [AnyHashable: Any]
  ) -> (parent: String?, root: String?) {
    let recordDict: [String: Any]?
    if let dict = userInfo["record"] as? [String: Any] {
      recordDict = dict
    } else if let jsonString = userInfo["record"] as? String,
              let data = jsonString.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
      recordDict = parsed
    } else {
      recordDict = nil
    }

    guard let reply = recordDict?["reply"] as? [String: Any] else {
      return (nil, nil)
    }
    let parent = (reply["parent"] as? [String: Any])?["uri"] as? String
    let root = (reply["root"] as? [String: Any])?["uri"] as? String
    return (parent, root)
  }
}
