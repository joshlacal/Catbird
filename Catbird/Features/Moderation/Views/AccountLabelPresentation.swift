import CatbirdShared
import Foundation
import Petrel

/// Display metadata from the issuing labeler's published label definitions.
struct AccountLabelPresentation {
  enum Severity { case information, warning, unspecified }
  let name: String
  let description: String?
  let issuer: String
  let severity: Severity
  /// The account applied this label to itself, so there is no labeler to name.
  let isSelfApplied: Bool

  /// "Issued by …" line, or a plain self-applied note instead of the account's raw DID.
  var attribution: String {
    isSelfApplied
      ? String(localized: "Self-applied by this account")
      : String(localized: "Issued by \(issuer)")
  }

  init(
    label: ComAtprotoLabelDefs.Label,
    labeler: AppBskyLabelerDefs.LabelerViewDetailed?,
    preferredLanguages: [String] = Locale.preferredLanguages
  ) {
    let definition =
      label.val.hasPrefix("!")
      ? nil
      : labeler?.policies.labelValueDefinitions?.first { $0.identifier == label.val }
    let strings = definition.flatMap { Self.localizedStrings($0.locales, preferredLanguages: preferredLanguages) }
    let normalizedVal = label.val.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    name = strings?.name ?? Self.builtInName(normalizedVal)
    description = strings?.description ?? Self.builtInDescription(normalizedVal)
    if let creator = labeler?.creator {
      issuer =
        creator.displayName.flatMap { $0.isEmpty ? nil : $0 }.map { "\($0) (@\(creator.handle))" }
        ?? "@\(creator.handle)"
    } else if NotificationSpamShield.isCatbirdSpamLabeler(label.src.didString()) {
      issuer = String(
        localized: "Catbird Anti-Spam",
        comment: "Issuer display name for Catbird's first-party anti-spam labeler."
      )
    } else {
      issuer = label.src.didString()
    }
    isSelfApplied = labeler == nil && ReportingService.subjectOwnerDID(label) == label.src.didString()
    switch definition?.severity {
    case "inform": severity = .information
    case "alert": severity = .warning
    default:
      severity = Self.isBuiltInSpamWarning(normalizedVal) ? .warning : .unspecified
    }
  }

  static func localizedStrings(
    _ locales: [ComAtprotoLabelDefs.LabelValueDefinitionStrings], preferredLanguages: [String]
  ) -> ComAtprotoLabelDefs.LabelValueDefinitionStrings? {
    for preference in preferredLanguages {
      let tag = preference.replacingOccurrences(of: "_", with: "-").lowercased()
      if let exact = locales.first(where: { $0.lang.languageTag.lowercased() == tag }) { return exact }
      let language = tag.split(separator: "-").first
      if let sameLanguage = locales.first(where: { $0.lang.languageTag.lowercased().split(separator: "-").first == language }) {
        return sameLanguage
      }
    }
    return locales.first(where: { $0.lang.languageTag.lowercased() == "en" }) ?? locales.first
  }

  static func accountLabels(
    _ labels: [ComAtprotoLabelDefs.Label], subjectDID: String, subscribedIssuers: Set<String>
  ) -> [ComAtprotoLabelDefs.Label] {
    let trustedIssuers = Set(subscribedIssuers.map { $0.lowercased() })
      .union(AutomatedFunnelLabelPolicy.defaultTrustedLabelerDIDs)
    struct NegationKey: Hashable {
      let src: String
      let uri: String
      let val: String
    }
    let now = Date()
    let negatedKeys = Set(
      labels.compactMap { label -> NegationKey? in
        guard label.neg == true else { return nil }
        if let exp = label.exp?.date, exp <= now { return nil }
        return NegationKey(
          src: label.src.didString().lowercased(),
          uri: label.uri.uriString(),
          val: label.val.lowercased()
        )
      }
    )
    var seen = Set<String>()
    return labels.filter { label in
      let srcDID = label.src.didString()
      let key = NegationKey(src: srcDID.lowercased(), uri: label.uri.uriString(), val: label.val.lowercased())
      let subjectURI = label.uri.uriString()
      let matchesSubject =
        subjectURI == subjectDID || subjectURI == "at://\(subjectDID)/app.bsky.actor.profile/self"
      // `!no-unauthenticated` only asks apps to hide the account from signed-out
      // viewers; it carries no information for a signed-in viewer.
      return label.val != "!no-unauthenticated"
        && ReportingService.isLabelActive(label, at: now)
        && !negatedKeys.contains(key)
        && matchesSubject
        && (srcDID == subjectDID || trustedIssuers.contains(srcDID.lowercased()))
        && seen.insert(label.id).inserted
    }
  }

  private static let builtInNamesByValue: [String: String] = [
    "porn": String(localized: "Adult Content"),
    "sexual": String(localized: "Sexually Suggestive"),
    "nudity": String(localized: "Non-Sexual Nudity"),
    "graphic-media": String(localized: "Graphic Media"),
    "!hide": String(localized: "Hidden by Moderation Service"),
    "!warn": String(localized: "Moderation Warning"),
    "!no-unauthenticated": String(localized: "Sign-In Required"),
    "bot": String(localized: "Automated Account"),
    AutomatedFunnelLabelPolicy.labelValue: String(
      localized: "Automated Promo Funnel",
      comment: "Built-in display name for Catbird automated-funnel spam label."
    ),
    "follow-spam": String(
      localized: "Follow Spam",
      comment: "Built-in display name for Catbird follow-spam label."
    ),
    "solicitation-funnel": String(
      localized: "Solicitation Funnel",
      comment: "Built-in display name for Catbird solicitation-funnel spam label."
    ),
    "cloaked-reply": String(
      localized: "Cloaked Reply",
      comment: "Built-in display name for Catbird cloaked-reply spam label."
    ),
    "mention-spam": String(
      localized: "Mention Spam",
      comment: "Built-in display name for Catbird mention-spam label."
    ),
    "compromised-account": String(
      localized: "Possibly Compromised",
      comment: "Built-in display name for Catbird compromised-account spam label."
    ),
    "impostor-staff": String(
      localized: "Unverified Staff Claim",
      comment: "Built-in display name for Catbird impostor-staff label."
    ),
    "spam": String(
      localized: "Spam",
      comment: "Built-in display name for generic spam moderation label."
    ),
    "catbird-spam": String(
      localized: "Suspected Spam",
      comment: "Built-in display name for Catbird generic spam label."
    )
  ]

  static func builtInName(_ value: String) -> String {
    let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return builtInNamesByValue[normalized] ?? value
  }

  static func builtInDescription(_ value: String) -> String? {
    switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case AutomatedFunnelLabelPolicy.labelValue:
      String(
        localized: "This account appears to mass-reply across unrelated threads to drive clicks to an external link.",
        comment: "Description for Catbird automated-funnel label in the label details sheet."
      )
    case "follow-spam":
      String(
        localized:
          "This account exhibits bulk follow and unfollow spam patterns targeting many accounts. Its posts and replies are not hidden.",
        comment: "Description for Catbird follow-spam label in the label details sheet."
      )
    case "solicitation-funnel":
      String(
        localized:
          "This account appears to post repeated promotional or solicitation replies across unrelated threads.",
        comment: "Description for Catbird solicitation-funnel label in the label details sheet."
      )
    case "cloaked-reply":
      String(
        localized: "This account used deceptive reply-threading patterns to trigger unsolicited mention notifications.",
        comment: "Description for Catbird cloaked-reply label in the label details sheet."
      )
    case "mention-spam":
      String(
        localized: "This account sent high-volume unsolicited mentions across unrelated conversations.",
        comment: "Description for Catbird mention-spam label in the label details sheet."
      )
    case "compromised-account":
      String(
        localized: "This account shows signs of recent compromise or automated takeover activity.",
        comment: "Description for Catbird compromised-account label in the label details sheet."
      )
    case "impostor-staff":
      String(
        localized:
          "This account claims to represent a public figure's management, PR, assistant, or official team without mutual follow-back or verified domain affiliation. Exercise caution with unsolicited messages.",
        comment: "Description for Catbird impostor-staff label in the label details sheet."
      )
    default:
      nil
    }
  }

  private static func isBuiltInSpamWarning(_ value: String) -> Bool {
    AutomatedFunnelLabelPolicy.allCatbirdSpamLabelValues.contains(value)
      || NotificationSpamShield.isSpamLabelValue(value)
  }
}
