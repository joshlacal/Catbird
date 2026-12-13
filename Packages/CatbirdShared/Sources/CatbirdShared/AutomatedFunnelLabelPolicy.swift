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

/// Trust and user-preference context for evaluating `automated-funnel` labels.
public struct AutomatedFunnelEvaluationContext: Equatable, Hashable, Sendable {
  public let subscribedLabelerDIDs: Set<String>
  public let ignoredLabelerDIDs: Set<String>
  public let globallyIgnored: Bool
  public let explicitlyEnabledLabelerDIDs: Set<String>

  public static let `default` = AutomatedFunnelEvaluationContext()

  public init(
    subscribedLabelerDIDs: Set<String> = [],
    ignoredLabelerDIDs: Set<String> = [],
    globallyIgnored: Bool = false,
    explicitlyEnabledLabelerDIDs: Set<String> = []
  ) {
    self.subscribedLabelerDIDs = subscribedLabelerDIDs
    self.ignoredLabelerDIDs = ignoredLabelerDIDs
    self.globallyIgnored = globallyIgnored
    self.explicitlyEnabledLabelerDIDs = explicitlyEnabledLabelerDIDs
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

    init(_ context: AutomatedFunnelEvaluationContext) {
      self.subscribed = Set(context.subscribedLabelerDIDs.compactMap { NotificationSpamShield.canonicalDID($0) })
      self.ignored = Set(context.ignoredLabelerDIDs.compactMap { NotificationSpamShield.canonicalDID($0) })
      self.enabled = Set(context.explicitlyEnabledLabelerDIDs.compactMap { NotificationSpamShield.canonicalDID($0) })
      self.globallyIgnored = context.globallyIgnored
    }

    func permits(src: String) -> Bool {
      guard defaultTrustedLabelerDIDs.contains(src) || subscribed.contains(src) else { return false }
      if ignored.contains(src) { return false }
      return !globallyIgnored || enabled.contains(src)
    }
  }

  /// Returns `true` when `labels` contain at least one active, non-negated, non-expired
  /// `automated-funnel` label from a trusted labeler (first-party Catbird or
  /// user-subscribed) that has not been ignored by the viewer.
  public static func hasActiveLabel(
    in labels: [AutomatedFunnelLabelRecord],
    context: AutomatedFunnelEvaluationContext = .default,
    now: Date = Date()
  ) -> Bool {
    guard !labels.isEmpty else { return false }
    let normalized = NormalizedContext(context)
    let negatedKeys = activeNegatedKeys(in: labels, now: now)
    return labels.contains { label in
      isActivePositiveLabel(label, negatedKeys: negatedKeys, context: normalized, now: now)
    }
  }

  /// Returns `true` when a thread reply should be sunk below normal human replies
  /// behind the collapsible automated-funnel disclosure row.
  ///
  /// Exempts the viewer's own replies and replies from accounts the viewer explicitly follows.
  public static func shouldSinkThreadReply(
    authorDID: String?,
    authorLabels: [AutomatedFunnelLabelRecord],
    postLabels: [AutomatedFunnelLabelRecord],
    viewerDID: String?,
    isAuthorFollowedByViewer: Bool,
    context: AutomatedFunnelEvaluationContext = .default,
    now: Date = Date()
  ) -> Bool {
    if isAuthorFollowedByViewer || isSameAccount(authorDID, viewerDID) { return false }
    if authorLabels.isEmpty && postLabels.isEmpty { return false }

    let combined =
      authorLabels.isEmpty
      ? postLabels
      : (postLabels.isEmpty ? authorLabels : authorLabels + postLabels)

    return hasActiveLabel(in: combined, context: context, now: now)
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
    now: Date
  ) -> Set<LabelKey> {
    var negatedKeys = Set<LabelKey>()
    for label in labels where label.neg {
      guard isAutomatedFunnelLabelValue(label.val),
        !isExpired(label.exp, now: now),
        let src = NotificationSpamShield.canonicalDID(label.src)
      else { continue }
      negatedKeys.insert(LabelKey(src: src, uri: canonicalSubjectURI(label.uri), val: labelValue))
    }
    return negatedKeys
  }

  private static func isActivePositiveLabel(
    _ label: AutomatedFunnelLabelRecord,
    negatedKeys: Set<LabelKey>,
    context: NormalizedContext,
    now: Date
  ) -> Bool {
    guard !label.neg,
      isAutomatedFunnelLabelValue(label.val),
      !isExpired(label.exp, now: now),
      let src = NotificationSpamShield.canonicalDID(label.src),
      context.permits(src: src)
    else { return false }
    let key = LabelKey(src: src, uri: canonicalSubjectURI(label.uri), val: labelValue)
    return !negatedKeys.contains(key)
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
