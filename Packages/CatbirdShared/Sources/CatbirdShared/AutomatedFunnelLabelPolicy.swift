import Foundation

/// Lightweight, Foundation-only representation of an ATProto label record so
/// `AutomatedFunnelLabelPolicy` stays pure, dependency-free, and testable in `CatbirdShared`.
public struct AutomatedFunnelLabelRecord: Equatable, Hashable, Sendable {
  public let src: String
  public let uri: String
  public let val: String
  public let neg: Bool
  public let exp: Date?

  public init(
    src: String,
    uri: String,
    val: String,
    neg: Bool = false,
    exp: Date? = nil
  ) {
    self.src = src
    self.uri = uri
    self.val = val
    self.neg = neg
    self.exp = exp
  }
}

/// Trust and user-preference context for evaluating Catbird anti-spam labels.
public struct AutomatedFunnelEvaluationContext: Equatable, Hashable, Sendable {
  public let subscribedLabelerDIDs: Set<String>
  public let ignoredLabelerDIDs: Set<String>
  public let globallyIgnored: Bool
  public let explicitlyEnabledLabelerDIDs: Set<String>
  public let ignoredLabelsByLabeler: [String: Set<String>]
  public let globallyIgnoredLabels: Set<String>
  public let explicitlyEnabledLabelsByLabeler: [String: Set<String>]

  public static let `default` = AutomatedFunnelEvaluationContext()

  public init(
    subscribedLabelerDIDs: Set<String> = [],
    ignoredLabelerDIDs: Set<String> = [],
    globallyIgnored: Bool = false,
    explicitlyEnabledLabelerDIDs: Set<String> = [],
    ignoredLabelsByLabeler: [String: Set<String>] = [:],
    globallyIgnoredLabels: Set<String> = [],
    explicitlyEnabledLabelsByLabeler: [String: Set<String>] = [:]
  ) {
    self.subscribedLabelerDIDs = subscribedLabelerDIDs
    self.ignoredLabelerDIDs = ignoredLabelerDIDs
    self.globallyIgnored = globallyIgnored
    self.explicitlyEnabledLabelerDIDs = explicitlyEnabledLabelerDIDs
    self.ignoredLabelsByLabeler = ignoredLabelsByLabeler
    self.globallyIgnoredLabels = globallyIgnoredLabels
    self.explicitlyEnabledLabelsByLabeler = explicitlyEnabledLabelsByLabeler
  }
}

/// Evaluates the ATProto `automated-funnel` label emitted by Catbird's V8
/// synthetic reply-funnel detector (`did:web:intel.catbird.blue`) or any
/// user-subscribed labeler.
///
/// Honors `neg == true` negation, `exp` expiry, labeler trust, explicit user
/// `.ignore` overrides, viewer-follows exemption, and viewer-self exemption.
public enum AutomatedFunnelLabelPolicy {
  /// Canonical ATProto label value locked with `catbird-intel` V8 labeler.
  public static let labelValue = "automated-funnel"

  /// All 7 first-party Catbird anti-spam label values emitted by `catbird-intel`.
  public static let allCatbirdSpamLabelValues: Set<String> = [
    "impostor-staff",
    "follow-spam",
    "automated-funnel",
    "solicitation-funnel",
    "cloaked-reply",
    "mention-spam",
    "compromised-account"
  ]

  /// Catbird spam label values that soft-sink and display soft warning badges on thread replies.
  /// Explicitly excludes `follow-spam` and `impostor-staff`, which carry `blurs: "none"` and must never hide posts or replies.
  public static let threadSunkSpamLabelValues: Set<String> = [
    "automated-funnel",
    "solicitation-funnel",
    "cloaked-reply",
    "mention-spam",
    "compromised-account"
  ]

  /// Deterministic display order when an account carries multiple Catbird spam labels.
  public static let spamLabelPriorityOrder: [String] = [
    "impostor-staff",
    "compromised-account",
    "cloaked-reply",
    "mention-spam",
    "solicitation-funnel",
    "automated-funnel",
    "follow-spam"
  ]

  /// Primary first-party Catbird intel labeler DID emitting `automated-funnel`.
  public static let primaryLabelerDID = "did:web:intel.catbird.blue"

  /// First-party Catbird labelers trusted for `automated-funnel` alongside
  /// any user-subscribed labelers.
  public static let defaultTrustedLabelerDIDs: Set<String> = NotificationSpamShield.catbirdSpamLabelerDIDs

  /// Profile header callout copy rendered above the bio on labeled profiles.
  public static let profileBioCalloutCopy =
    "Heads up: this account mass-replies across unrelated threads to drive clicks to an external link."

  /// Disclosure title for sunk automated-funnel replies in a thread.
  public static func hiddenRepliesDisclosureTitle(count: Int) -> String {
    count == 1
      ? "1 automated promo-funnel reply hidden"
      : "\(count) automated promo-funnel replies hidden"
  }

  /// Normalizes a label value (`trim + lowercase`) and checks whether it matches `automated-funnel`.
  public static func isAutomatedFunnelLabelValue(_ rawValue: String) -> Bool {
    rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == labelValue
  }

  private struct LabelKey: Hashable {
    let src: String
    let uri: String
    let val: String
  }

  private struct NormalizedContext {
    let subscribed: Set<String>
    let ignored: Set<String>
    let enabled: Set<String>
    let globallyIgnored: Bool
    let ignoredByLabeler: [String: Set<String>]
    let globallyIgnoredLabels: Set<String>
    let enabledByLabeler: [String: Set<String>]

    init(_ context: AutomatedFunnelEvaluationContext) {
      self.subscribed = Set(context.subscribedLabelerDIDs.compactMap { NotificationSpamShield.canonicalDID($0) })
      self.ignored = Set(context.ignoredLabelerDIDs.compactMap { NotificationSpamShield.canonicalDID($0) })
      self.enabled = Set(context.explicitlyEnabledLabelerDIDs.compactMap { NotificationSpamShield.canonicalDID($0) })
      self.globallyIgnored = context.globallyIgnored
      var normIgnored: [String: Set<String>] = [:]
      for (did, values) in context.ignoredLabelsByLabeler {
        guard let canonical = NotificationSpamShield.canonicalDID(did) else { continue }
        let normalizedValues = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        normIgnored[canonical, default: []].formUnion(normalizedValues)
      }
      self.ignoredByLabeler = normIgnored
      self.globallyIgnoredLabels = Set(
        context.globallyIgnoredLabels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
      )
      var normEnabled: [String: Set<String>] = [:]
      for (did, values) in context.explicitlyEnabledLabelsByLabeler {
        guard let canonical = NotificationSpamShield.canonicalDID(did) else { continue }
        let normalizedValues = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        normEnabled[canonical, default: []].formUnion(normalizedValues)
      }
      self.enabledByLabeler = normEnabled
    }

    func permits(src: String, val: String) -> Bool {
      guard defaultTrustedLabelerDIDs.contains(src) || subscribed.contains(src) else { return false }
      if val == labelValue {
        if ignored.contains(src) { return false }
        if globallyIgnored && !enabled.contains(src) { return false }
      }
      if ignoredByLabeler[src]?.contains(val) == true { return false }
      if globallyIgnoredLabels.contains(val) && enabledByLabeler[src]?.contains(val) != true {
        return false
      }
      return true
    }
  }

  /// Returns active, non-negated, non-expired Catbird spam label values matching `allowedValues`
  /// from trusted labelers that have not been ignored by the viewer, ordered by `spamLabelPriorityOrder`.
  public static func activeCatbirdSpamLabels(
    in labels: [AutomatedFunnelLabelRecord],
    allowedValues: Set<String> = allCatbirdSpamLabelValues,
    context: AutomatedFunnelEvaluationContext = .default,
    now: Date = Date()
  ) -> [String] {
    guard !labels.isEmpty, !allowedValues.isEmpty else { return [] }
    let normalized = NormalizedContext(context)
    let negatedKeys = activeNegatedKeys(in: labels, allowedValues: allowedValues, now: now)
    var matched = Set<String>()
    for label in labels {
      if let activeVal = activePositiveLabelValue(
        label,
        allowedValues: allowedValues,
        negatedKeys: negatedKeys,
        context: normalized,
        now: now
      ) {
        matched.insert(activeVal)
      }
    }
    guard !matched.isEmpty else { return [] }
    var ordered = spamLabelPriorityOrder.filter { matched.contains($0) }
    let remaining = matched.subtracting(ordered).sorted()
    ordered.append(contentsOf: remaining)
    return ordered
  }

  /// Returns `true` when `labels` contain at least one active, non-negated, non-expired
  /// `automated-funnel` label from a trusted labeler (first-party Catbird or
  /// user-subscribed) that has not been ignored by the viewer.
  public static func hasActiveLabel(
    in labels: [AutomatedFunnelLabelRecord],
    context: AutomatedFunnelEvaluationContext = .default,
    now: Date = Date()
  ) -> Bool {
    !activeCatbirdSpamLabels(in: labels, allowedValues: [labelValue], context: context, now: now).isEmpty
  }

  /// Returns active thread-sinkable Catbird spam label values for a reply post,
  /// excluding `follow-spam`, viewer-followed authors, and viewer-self replies.
  public static func activeThreadSpamLabels(
    authorDID: String?,
    authorLabels: [AutomatedFunnelLabelRecord],
    postLabels: [AutomatedFunnelLabelRecord],
    viewerDID: String?,
    isAuthorFollowedByViewer: Bool,
    context: AutomatedFunnelEvaluationContext = .default,
    now: Date = Date()
  ) -> [String] {
    if isAuthorFollowedByViewer || isSameAccount(authorDID, viewerDID) { return [] }
    if authorLabels.isEmpty && postLabels.isEmpty { return [] }

    let combined =
      authorLabels.isEmpty
      ? postLabels
      : (postLabels.isEmpty ? authorLabels : authorLabels + postLabels)

    return activeCatbirdSpamLabels(
      in: combined,
      allowedValues: threadSunkSpamLabelValues,
      context: context,
      now: now
    )
  }

  /// Returns `true` when a thread reply should be sunk below normal human replies
  /// behind the collapsible disclosure row.
  ///
  /// Sinks replies carrying active `automated-funnel`, `solicitation-funnel`, `cloaked-reply`,
  /// `mention-spam`, or `compromised-account` labels. Never hides `follow-spam`-only replies,
  /// viewer-self replies, or replies from accounts the viewer explicitly follows.
  public static func shouldSinkThreadReply(
    authorDID: String?,
    authorLabels: [AutomatedFunnelLabelRecord],
    postLabels: [AutomatedFunnelLabelRecord],
    viewerDID: String?,
    isAuthorFollowedByViewer: Bool,
    context: AutomatedFunnelEvaluationContext = .default,
    now: Date = Date()
  ) -> Bool {
    !activeThreadSpamLabels(
      authorDID: authorDID,
      authorLabels: authorLabels,
      postLabels: postLabels,
      viewerDID: viewerDID,
      isAuthorFollowedByViewer: isAuthorFollowedByViewer,
      context: context,
      now: now
    ).isEmpty
  }

  /// Returns active Catbird spam label values that should drive a non-destructive profile callout.
  /// Exempts the viewer's own profile and accounts the viewer explicitly follows.
  public static func activeProfileCalloutSpamLabels(
    profileDID: String?,
    labels: [AutomatedFunnelLabelRecord],
    viewerDID: String?,
    isCurrentUser: Bool = false,
    isFollowedByViewer: Bool = false,
    context: AutomatedFunnelEvaluationContext = .default,
    now: Date = Date()
  ) -> [String] {
    if isCurrentUser || isFollowedByViewer || isSameAccount(profileDID, viewerDID) {
      return []
    }
    return activeCatbirdSpamLabels(
      in: labels,
      allowedValues: allCatbirdSpamLabelValues,
      context: context,
      now: now
    )
  }

  /// Returns `true` when the profile header should display the inline bio context callout
  /// for an active `automated-funnel` label.
  ///
  /// Exempts the viewer's own profile and accounts the viewer explicitly follows.
  public static func shouldShowProfileBioCallout(
    profileDID: String?,
    labels: [AutomatedFunnelLabelRecord],
    viewerDID: String?,
    isCurrentUser: Bool = false,
    isFollowedByViewer: Bool = false,
    context: AutomatedFunnelEvaluationContext = .default,
    now: Date = Date()
  ) -> Bool {
    if isCurrentUser || isFollowedByViewer || isSameAccount(profileDID, viewerDID) {
      return false
    }
    return hasActiveLabel(in: labels, context: context, now: now)
  }

  private static func activeNegatedKeys(
    in labels: [AutomatedFunnelLabelRecord],
    allowedValues: Set<String>,
    now: Date
  ) -> Set<LabelKey> {
    var negatedKeys = Set<LabelKey>()
    for label in labels where label.neg {
      let normalizedVal = label.val.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard allowedValues.contains(normalizedVal),
        !isExpired(label.exp, now: now),
        let src = NotificationSpamShield.canonicalDID(label.src)
      else { continue }
      negatedKeys.insert(LabelKey(src: src, uri: canonicalSubjectURI(label.uri), val: normalizedVal))
    }
    return negatedKeys
  }

  private static func activePositiveLabelValue(
    _ label: AutomatedFunnelLabelRecord,
    allowedValues: Set<String>,
    negatedKeys: Set<LabelKey>,
    context: NormalizedContext,
    now: Date
  ) -> String? {
    guard !label.neg else { return nil }
    let normalizedVal = label.val.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard allowedValues.contains(normalizedVal),
      !isExpired(label.exp, now: now),
      let src = NotificationSpamShield.canonicalDID(label.src),
      context.permits(src: src, val: normalizedVal)
    else { return nil }
    let key = LabelKey(src: src, uri: canonicalSubjectURI(label.uri), val: normalizedVal)
    return negatedKeys.contains(key) ? nil : normalizedVal
  }

  private static func isExpired(_ exp: Date?, now: Date) -> Bool {
    guard let exp else { return false }
    return exp <= now
  }

  private static func isSameAccount(_ lhs: String?, _ rhs: String?) -> Bool {
    guard let normLHS = NotificationSpamShield.canonicalDID(lhs),
      let normRHS = NotificationSpamShield.canonicalDID(rhs)
    else { return false }
    return normLHS == normRHS
  }

  private static func canonicalSubjectURI(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if let atURI = NotificationSpamShield.canonicalATURI(trimmed) {
      return atURI
    }
    if trimmed.lowercased().hasPrefix("did:"),
      let did = NotificationSpamShield.canonicalDID(trimmed)
    {
      return did
    }
    return trimmed
  }
}
