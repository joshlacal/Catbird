import Foundation
import Petrel
import SwiftUI

/// Structured moderation or anti-spam warning surfaced on a message request
/// before the recipient accepts or replies.
struct MessageRequestModerationWarning: Hashable, Sendable {
  enum Severity: Int, Comparable, Hashable, Sendable {
    case caution = 1
    case highRisk = 2

    static func < (lhs: Self, rhs: Self) -> Bool {
      lhs.rawValue < rhs.rawValue
    }
  }

  // periphery:ignore - for tests: which label the warning came from
  let labelValue: String
  let severity: Severity
  let badgeTitle: String
  let bannerTitle: String
  let bannerMessage: String

  var tone: CatbirdTone {
    switch severity {
    case .highRisk: .danger
    case .caution: .warning
    }
  }
}

/// The warning shown above a request's message, before the recipient accepts.
struct MessageRequestModerationNotice: View {
  let warning: MessageRequestModerationWarning

  var body: some View {
    CatbirdNotice(
      tone: warning.tone,
      title: Text(warning.bannerTitle),
      message: Text(warning.bannerMessage)
    )
  }
}

// MARK: - Choosing the warning

extension MessageRequestPresentation {
  /// Evaluates non-self, unexpired, non-negated moderation & Catbird anti-spam labels on a request sender.
  /// A label the person set to be ignored in `prefs` gives no warning.
  static func moderationWarning(
    for labels: [ComAtprotoLabelDefs.Label],
    senderDID: String?,
    prefs: ModerationPrefs? = nil,
    now: Date = Date()
  ) -> MessageRequestModerationWarning? {
    let sender = canonicalDID(senderDID)
    let current = labels.compactMap { label in
      LabelKey(label, now: now).map { (key: $0, isNegation: label.neg == true) }
    }
    let negated = Set(current.filter(\.isNegation).map(\.key))
    let active = Set(
      current
        .filter { !$0.isNegation && $0.key.src != sender && !negated.contains($0.key) }
        .filter { !isIgnored($0.key, in: prefs) }
        .map(\.key.val)
    ).intersection(orderedWarningLabelValues)

    guard let value = orderedWarningLabelValues.first(where: active.contains),
      let spec = warningSpec(for: value)
    else { return nil }
    return MessageRequestModerationWarning(
      labelValue: value,
      severity: spec.severity,
      badgeTitle: spec.badgeTitle,
      bannerTitle: spec.bannerTitle,
      bannerMessage: spec.bannerMessage
    )
  }

  /// A label's source and value, normalized. Nil once the label has expired or when either is blank.
  private struct LabelKey: Hashable {
    let src: String
    let val: String

    init?(_ label: ComAtprotoLabelDefs.Label, now: Date) {
      if let expiry = label.exp?.date, expiry <= now { return nil }
      let value = label.val.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard !value.isEmpty, let source = canonicalDID(label.src.didString()) else { return nil }
      src = source
      val = value
    }
  }

  /// The setting for the label's own source wins over the general one.
  private static func isIgnored(_ label: LabelKey, in prefs: ModerationPrefs?) -> Bool {
    guard let prefs, !label.val.hasPrefix("!") else { return false }
    let own = prefs.labelers.first { canonicalDID($0.did.didString()) == label.src }?.labels[label.val]
    return (own ?? prefs.labels[label.val]) == .ignore
  }

  private static func canonicalDID(_ raw: String?) -> String? {
    guard let raw else { return nil }
    return raw.trimmingCharacters(in: .whitespacesAndNewlines)
      .split(separator: "#", maxSplits: 1, omittingEmptySubsequences: true).first
      .map { String($0).lowercased() }
  }
}

// MARK: - Warning text

extension MessageRequestPresentation {
  /// Every label that produces a warning, most serious first.
  private static let orderedWarningLabelValues: [String] = [
    "impostor-staff",
    "scam",
    "phishing",
    "unsafe-link",
    "security",
    "impersonation",
    "inauthentic",
    "solicitation-funnel",
    "cloaked-reply",
    "mention-spam",
    "compromised-account",
    "automated-funnel",
    "follow-spam",
    "spam",
    "catbird-spam",
    "engagement-farming",
    "misleading",
    "misinformation",
    "illicit",
    "threat",
    "!hide",
    "!warn"
  ]

  private struct WarningSpec {
    let severity: MessageRequestModerationWarning.Severity
    let badgeTitle: String
    let bannerTitle: String
    let bannerMessage: String
  }

  private static func warningSpec(for val: String) -> WarningSpec? {
    switch val {
    case "impostor-staff": impostorStaff
    case "scam", "phishing", "unsafe-link", "security": scam
    case "impersonation": impersonation
    case "inauthentic": inauthentic
    case "solicitation-funnel", "cloaked-reply", "mention-spam": solicitation
    case "compromised-account": compromised
    case "automated-funnel", "follow-spam", "spam", "catbird-spam", "engagement-farming": automated
    case "misleading", "misinformation", "illicit", "threat", "!hide", "!warn": general
    default: nil
    }
  }

  private static let impostorStaff = WarningSpec(
    severity: .highRisk,
    badgeTitle: String(
      localized: "Unverified Staff Claim",
      comment: "Warning badge on a message request when the sender carries the impostor-staff label"
    ),
    bannerTitle: String(
      localized: "Unverified public-figure staff claim",
      comment: "Warning banner title on message request detail for impostor-staff label"
    ),
    bannerMessage: String(
      localized:
        "This account claims a management, PR, or assistant role for a public figure without mutual follow-back or a verified domain. Be cautious with unsolicited requests.",
      comment: "Warning banner message on message request detail for impostor-staff label"
    )
  )

  private static let scam = WarningSpec(
    severity: .highRisk,
    badgeTitle: String(
      localized: "Scam Warning",
      comment: "Warning badge on a message request when the sender is flagged for scam or phishing"
    ),
    bannerTitle: String(
      localized: "Flagged for scam or deceptive activity",
      comment: "Warning banner title on message request detail for scam/phishing labels"
    ),
    bannerMessage: String(
      localized:
        "A moderation service flagged this account for scam, phishing, or unsafe link activity. Do not share personal information or move off-platform.",
      comment: "Warning banner message on message request detail for scam/phishing labels"
    )
  )

  private static let impersonation = WarningSpec(
    severity: .highRisk,
    badgeTitle: String(
      localized: "Impersonation Warning",
      comment: "Warning badge on a message request when the sender is flagged for impersonation"
    ),
    bannerTitle: String(
      localized: "Flagged for impersonation",
      comment: "Warning banner title on message request detail for impersonation label"
    ),
    bannerMessage: String(
      localized:
        "A moderation service flagged this account for pretending to be another person or organization.",
      comment: "Warning banner message on message request detail for impersonation label"
    )
  )

  private static let inauthentic = WarningSpec(
    severity: .highRisk,
    badgeTitle: String(
      localized: "Inauthentic Account",
      comment: "Warning badge on a message request when the sender is flagged as inauthentic"
    ),
    bannerTitle: String(
      localized: "Flagged as inauthentic",
      comment: "Warning banner title on message request detail for inauthentic label"
    ),
    bannerMessage: String(
      localized:
        "A moderation service flagged this account as a bot or person pretending to be someone else.",
      comment: "Warning banner message on message request detail for inauthentic label"
    )
  )

  private static let solicitation = WarningSpec(
    severity: .caution,
    badgeTitle: String(
      localized: "Solicitation Spam",
      comment: "Warning badge on a message request when the sender is flagged for solicitation spam"
    ),
    bannerTitle: String(
      localized: "Flagged for unsolicited spam outreach",
      comment: "Warning banner title on message request detail for solicitation spam labels"
    ),
    bannerMessage: String(
      localized:
        "Catbird flagged this account for mass solicitation or spam outreach across unrelated threads.",
      comment: "Warning banner message on message request detail for solicitation spam labels"
    )
  )

  private static let compromised = WarningSpec(
    severity: .caution,
    badgeTitle: String(
      localized: "Possibly Compromised",
      comment: "Warning badge on a message request when the sender account may be compromised"
    ),
    bannerTitle: String(
      localized: "Account may be compromised",
      comment: "Warning banner title on message request detail for compromised-account label"
    ),
    bannerMessage: String(
      localized:
        "This account recently showed signs of automated takeover activity. Verify their identity before replying.",
      comment: "Warning banner message on message request detail for compromised-account label"
    )
  )

  private static let automated = WarningSpec(
    severity: .caution,
    badgeTitle: String(
      localized: "Spam Warning",
      comment: "Warning badge on a message request when the sender is flagged for automated or spam behavior"
    ),
    bannerTitle: String(
      localized: "Flagged for automated or spam activity",
      comment: "Warning banner title on message request detail for automated/spam labels"
    ),
    bannerMessage: String(
      localized: "This account exhibits automated mass-outreach or spam patterns.",
      comment: "Warning banner message on message request detail for automated/spam labels"
    )
  )

  private static let general = WarningSpec(
    severity: .caution,
    badgeTitle: String(
      localized: "Moderation Warning",
      comment: "Generic moderation warning badge on a message request"
    ),
    bannerTitle: String(
      localized: "Moderation warning on this account",
      comment: "Generic moderation warning banner title on message request detail"
    ),
    bannerMessage: String(
      localized: "A moderation service applied a warning label to this sender’s account.",
      comment: "Generic moderation warning banner message on message request detail"
    )
  )
}
