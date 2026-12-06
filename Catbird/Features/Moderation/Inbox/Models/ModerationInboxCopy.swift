import Foundation
import Petrel
import PetrelOzone

/// Plain-language wording for every server string the Moderation Inbox shows.
///
/// The service sends short machine values (`atRisk`, `takendown`, `reportResolved`). Nothing here
/// shows those values to a person. Every function has a safe, true fallback for values this version
/// of the app does not know yet, so a new server value never produces a blank row or raw jargon.
enum ModerationInboxCopy {

  // MARK: Standing

  /// Short label for the account standing.
  static func standingTitle(_ standing: String) -> String {
    switch standing {
    case "good":
      return String(localized: "Good standing", comment: "Moderation inbox: account standing is fine")
    case "warning":
      return String(localized: "Warning", comment: "Moderation inbox: account has a warning")
    case "atRisk":
      return String(localized: "At risk", comment: "Moderation inbox: account is close to a restriction")
    default:
      return String(localized: "Account standing", comment: "Moderation inbox: unknown standing label")
    }
  }

  /// One or two sentences explaining what the standing means.
  static func standingMessage(_ standing: String) -> String {
    switch standing {
    case "good":
      return String(localized: "Your account is in good standing.", comment: "Moderation inbox: standing message")
    case "warning":
      return String(
        localized: "Your account has a warning because of earlier moderation actions. Further actions could limit your account.",
        comment: "Moderation inbox: standing message")
    case "atRisk":
      return String(
        localized: "Your account is at risk of being restricted because of earlier moderation actions.",
        comment: "Moderation inbox: standing message")
    default:
      return String(
        localized: "Bluesky has recorded a change to your account standing.",
        comment: "Moderation inbox: fallback standing message")
    }
  }

  // MARK: Enforcement

  /// What is currently happening to an account or post, or nil when nothing is.
  static func enforcementSentence(state: String, scope: String?, expiresAt: Date?) -> String? {
    let until = expiresAt.map { formatted($0) }
    switch state {
    case "none":
      return nil
    case "labeled":
      return String(
        localized: "A label has been added. It may change how this is shown to others.",
        comment: "Moderation inbox: enforcement state")
    case "removed":
      return String(
        localized: "This was removed.", comment: "Moderation inbox: enforcement state")
    case "suspended":
      if let until {
        return String(
          localized: "Your account is suspended until \(until).",
          comment: "Moderation inbox: temporary suspension, %@ is a date")
      }
      return String(localized: "Your account is suspended.", comment: "Moderation inbox: enforcement state")
    case "takendown":
      return String(
        localized: "This was taken down\(scopeSuffix(scope)).",
        comment: "Moderation inbox: enforcement state, suffix names where it applies")
    default:
      return String(
        localized: "A moderation action applies to this.",
        comment: "Moderation inbox: fallback enforcement sentence")
    }
  }

  /// True when an account-level suspension or takedown is active right now.
  static func isActive(_ state: String) -> Bool {
    state == "suspended" || state == "takendown" || state == "removed"
  }

  private static func scopeSuffix(_ scope: String?) -> String {
    switch scope {
    case "network":
      return String(localized: " across Bluesky", comment: "Moderation inbox: scope suffix")
    case "app":
      return String(localized: " in the Bluesky app", comment: "Moderation inbox: scope suffix")
    case "labelOnly":
      return String(localized: " with a label only", comment: "Moderation inbox: scope suffix")
    default:
      return ""
    }
  }

  /// Short name for an action type, for example in a row title.
  static func actionTitle(type: String?) -> String {
    switch type {
    case "takedown", "takendown":
      return String(localized: "Taken down", comment: "Moderation inbox: action title")
    case "suspension", "suspend", "suspended":
      return String(localized: "Account suspended", comment: "Moderation inbox: action title")
    case "label", "labeled":
      return String(localized: "Label added", comment: "Moderation inbox: action title")
    case "strike":
      return String(localized: "Strike recorded", comment: "Moderation inbox: action title")
    case "warn", "warning":
      return String(localized: "Warning issued", comment: "Moderation inbox: action title")
    default:
      return String(localized: "Moderation action", comment: "Moderation inbox: fallback action title")
    }
  }

  // MARK: Appeals

  /// One sentence describing where an appeal stands, or nil when there is none.
  static func appealSentence(
    state: String, outcome: String?, appealableUntil: Date?
  ) -> String? {
    switch state {
    case "none":
      if let appealableUntil {
        let date = formatted(appealableUntil)
        return String(
          localized: "You can appeal until \(date).",
          comment: "Moderation inbox: appeal window, %@ is a date")
      }
      return nil
    case "pending":
      return String(
        localized: "Your appeal was sent. When it has been reviewed, the result will appear here.",
        comment: "Moderation inbox: appeal pending")
    case "resolved":
      switch outcome {
      case "approved":
        return String(localized: "Your appeal was approved.", comment: "Moderation inbox: appeal outcome")
      case "denied":
        return String(localized: "Your appeal was reviewed and the decision stands.", comment: "Moderation inbox: appeal outcome")
      default:
        return String(localized: "Your appeal was reviewed.", comment: "Moderation inbox: appeal outcome")
      }
    case "superseded":
      return String(
        localized: "A newer decision replaced this one.", comment: "Moderation inbox: appeal superseded")
    case "expired":
      return String(
        localized: "The time to appeal this has passed.", comment: "Moderation inbox: appeal expired")
    default:
      return nil
    }
  }

  /// Short badge text for an appeal state, or nil to show nothing.
  static func appealBadge(state: String, outcome: String?) -> String? {
    switch state {
    case "pending": return String(localized: "Appeal sent", comment: "Moderation inbox: badge")
    case "resolved":
      return outcome == "approved"
        ? String(localized: "Appeal approved", comment: "Moderation inbox: badge")
        : String(localized: "Appeal reviewed", comment: "Moderation inbox: badge")
    case "expired": return String(localized: "Appeal closed", comment: "Moderation inbox: badge")
    default: return nil
    }
  }

  /// Plain sentence for a failed appeal. `errorName` is the server error code.
  static func appealErrorMessage(errorName: String?) -> String {
    switch errorName {
    case "AlreadyAppealed":
      return String(
        localized: "You have already appealed this. When it has been reviewed, the result will appear here.",
        comment: "Moderation inbox: appeal error")
    case "NotAppealable":
      return String(
        localized: "This cannot be appealed.", comment: "Moderation inbox: appeal error")
    case "AppealWindowExpired":
      return String(
        localized: "The time to appeal this has passed.", comment: "Moderation inbox: appeal error")
    case "InvalidAppealSubject":
      return String(
        localized: "We could not find what you are trying to appeal. Pull to refresh and try again.",
        comment: "Moderation inbox: appeal error")
    default:
      return String(
        localized: "Your appeal could not be sent. Check your connection and try again.",
        comment: "Moderation inbox: appeal error fallback")
    }
  }

  // MARK: Activity

  /// Title and detail for an Activity row.
  static func notificationText(reason: String) -> (title: String, detail: String) {
    switch reason {
    case "reportResolved":
      return (
        String(localized: "Report reviewed", comment: "Moderation inbox: activity title"),
        String(localized: "A report you sent has been reviewed.", comment: "Moderation inbox: activity detail"))
    case "reportReopened":
      return (
        String(localized: "Report reopened", comment: "Moderation inbox: activity title"),
        String(localized: "A report you sent is being looked at again.", comment: "Moderation inbox: activity detail"))
    case "actionTaken":
      return (
        String(localized: "Action on your account", comment: "Moderation inbox: activity title"),
        String(localized: "Moderators took an action on your account or one of your posts.", comment: "Moderation inbox: activity detail"))
    case "actionReversed":
      return (
        String(localized: "Action reversed", comment: "Moderation inbox: activity title"),
        String(localized: "A moderation action on your account was reversed.", comment: "Moderation inbox: activity detail"))
    case "appealResolved":
      return (
        String(localized: "Appeal reviewed", comment: "Moderation inbox: activity title"),
        String(localized: "Your appeal has been reviewed.", comment: "Moderation inbox: activity detail"))
    case "standingChanged":
      return (
        String(localized: "Standing changed", comment: "Moderation inbox: activity title"),
        String(localized: "Your account standing changed.", comment: "Moderation inbox: activity detail"))
    default:
      return (
        String(localized: "Moderation update", comment: "Moderation inbox: fallback activity title"),
        String(localized: "There is an update about your account or your reports.", comment: "Moderation inbox: fallback activity detail"))
    }
  }

  // MARK: Reports

  /// Single canonical reason-title table shared between `ReportCategory` (`ReportFormView`)
  /// and Moderation Inbox rows/details. Accepts both modern `tools.ozone.report.defs#reason*`
  /// and legacy `com.atproto.moderation.defs#reason*` values as well as short forms.
  static func reportReason(_ reason: ComAtprotoModerationDefs.ReasonType) -> String {
    reportReason(reason.rawValue)
  }

  static func reportReason(_ reasonType: String) -> String {
    let tail = reasonType.split(separator: "#").last.map(String.init) ?? reasonType
    let key = tail.hasPrefix("reason") ? String(tail.dropFirst("reason".count)) : tail
    switch key.lowercased() {
    // Misleading / Spam
    case "spam", "misleadingspam":
      return String(localized: "Spam", comment: "Moderation report reason.")
    case "misleadingbot":
      return String(localized: "Bot Account", comment: "Moderation report reason.")
    case "misleadingimpersonation":
      return String(localized: "Impersonation", comment: "Moderation report reason.")
    case "misleadingscam":
      return String(localized: "Scam or Fraud", comment: "Moderation report reason.")
    case "misleadingelections":
      return String(localized: "Election Misinformation", comment: "Moderation report reason.")
    case "misleadingother":
      return String(localized: "Other Misleading Behavior", comment: "Moderation report reason.")
    case "misleading":
      return String(localized: "Misleading", comment: "Moderation report reason.")

    // Harassment & Hate
    case "harassmenttargeted":
      return String(localized: "Targeted Harassment", comment: "Moderation report reason.")
    case "harassmenthatespeech":
      return String(localized: "Hate Speech", comment: "Moderation report reason.")
    case "harassmentdoxxing":
      return String(localized: "Doxxing / Private Info", comment: "Moderation report reason.")
    case "harassmenttroll":
      return String(localized: "Trolling / Incitement", comment: "Moderation report reason.")
    case "harassmentother":
      return String(localized: "Other Harassment", comment: "Moderation report reason.")
    case "rude":
      return String(localized: "Rude or harassing", comment: "Moderation report reason.")

    // Violence & Physical Harm
    case "violencethreats":
      return String(localized: "Threats of Violence", comment: "Moderation report reason.")
    case "violencegraphiccontent":
      return String(localized: "Graphic Violence or Gore", comment: "Moderation report reason.")
    case "violenceglorification":
      return String(localized: "Glorification of Violence", comment: "Moderation report reason.")
    case "violenceextremistcontent":
      return String(localized: "Violent Extremism / Terrorism", comment: "Moderation report reason.")
    case "violencetrafficking":
      return String(localized: "Human Trafficking", comment: "Moderation report reason.")
    case "violenceanimal":
      return String(localized: "Animal Cruelty", comment: "Moderation report reason.")
    case "violenceother":
      return String(localized: "Other Violence", comment: "Moderation report reason.")

    // Adult & Sexual Content
    case "sexualncii":
      return String(localized: "Non-Consensual Intimate Imagery", comment: "Moderation report reason.")
    case "sexualdeepfake":
      return String(localized: "Sexually Explicit Deepfakes", comment: "Moderation report reason.")
    case "sexualunlabeled":
      return String(localized: "Unlabeled Adult Content", comment: "Moderation report reason.")
    case "sexualabusecontent":
      return String(localized: "Sexual Violence / Assault", comment: "Moderation report reason.")
    case "sexualanimal":
      return String(localized: "Bestiality", comment: "Moderation report reason.")
    case "sexualother":
      return String(localized: "Other Sexual Content", comment: "Moderation report reason.")
    case "sexual":
      return String(localized: "Unwanted sexual content", comment: "Moderation report reason.")

    // Child Safety
    case "childsafetycsam":
      return String(localized: "Child Sexual Abuse Material (CSAM)", comment: "Moderation report reason.")
    case "childsafetygroom":
      return String(localized: "Grooming / Exploitation", comment: "Moderation report reason.")
    case "childsafetyprivacy":
      return String(localized: "Child Privacy Violation", comment: "Moderation report reason.")
    case "childsafetyharassment":
      return String(localized: "Harassment of a Minor", comment: "Moderation report reason.")
    case "childsafetyother":
      return String(localized: "Other Child Safety Concern", comment: "Moderation report reason.")

    // Self-Harm
    case "selfharmcontent":
      return String(localized: "Suicide or Self-Harm", comment: "Moderation report reason.")
    case "selfharmed":
      return String(localized: "Eating Disorders", comment: "Moderation report reason.")
    case "selfharmstunts":
      return String(localized: "Dangerous Stunts", comment: "Moderation report reason.")
    case "selfharmsubstances":
      return String(localized: "Substance Abuse", comment: "Moderation report reason.")
    case "selfharmother":
      return String(localized: "Other Self-Harm", comment: "Moderation report reason.")

    // Rule Breaking & Security
    case "rulesitesecurity":
      return String(localized: "Site Security & Malware", comment: "Moderation report reason.")
    case "ruleprohibitedsales":
      return String(localized: "Prohibited Goods", comment: "Moderation report reason.")
    case "rulebanevasion":
      return String(localized: "Ban Evasion", comment: "Moderation report reason.")
    case "ruleother":
      return String(localized: "Other Policy Violation", comment: "Moderation report reason.")
    case "violation":
      return String(localized: "Breaks the rules", comment: "Moderation report reason.")

    // General
    case "other":
      return String(localized: "Other Issue", comment: "Moderation report reason.")
    case "appeal":
      return String(localized: "Appeal", comment: "Moderation report reason.")
    default:
      return String(localized: "Report", comment: "Moderation report reason fallback.")
    }
  }

  static func reportStatus(_ status: String) -> String {
    switch status {
    case "pending": return String(localized: "Waiting for review", comment: "Report status")
    case "resolved": return String(localized: "Reviewed", comment: "Report status")
    default: return String(localized: "In progress", comment: "Report status fallback")
    }
  }

  /// Sentence for how a reviewed report ended.
  static func resolutionSentence(outcome: String, actionTaken: String?) -> String {
    switch outcome {
    case "actionTaken":
      return String(
        localized: "Moderators reviewed your report and took action.",
        comment: "Report resolution")
    case "noAction":
      return String(
        localized: "Moderators reviewed your report and did not take action.",
        comment: "Report resolution")
    default:
      return String(
        localized: "Moderators reviewed your report.", comment: "Report resolution fallback")
    }
  }

  // MARK: Notice

  static func notAvailableSummary() -> String {
    String(localized: "Not available for your account yet", comment: "Moderation inbox entry row")
  }

  // MARK: Formatting

  static func formatted(_ date: Date) -> String {
    date.formatted(date: .abbreviated, time: .omitted)
  }
}
