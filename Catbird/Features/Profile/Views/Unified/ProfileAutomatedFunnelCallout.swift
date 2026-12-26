import CatbirdShared
import SwiftUI

/// Non-destructive inline profile notice displayed above the bio when an account carries
/// one or more active Catbird anti-spam labels (such as `follow-spam`, `automated-funnel`,
/// `solicitation-funnel`, `cloaked-reply`, `mention-spam`, or `compromised-account`).
struct ProfileAutomatedFunnelCallout: View {
  let labelValues: [String]
  var onViewDetails: (() -> Void)?

  init(
    labelValues: [String] = [AutomatedFunnelLabelPolicy.labelValue],
    onViewDetails: (() -> Void)? = nil
  ) {
    self.labelValues = labelValues.isEmpty ? [AutomatedFunnelLabelPolicy.labelValue] : labelValues
    self.onViewDetails = onViewDetails
  }

  private var primaryLabelValue: String {
    labelValues.first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      ?? AutomatedFunnelLabelPolicy.labelValue
  }

  var body: some View {
    CatbirdNotice(
      tone: .warning,
      title: Text(Self.bannerTitle(for: primaryLabelValue)),
      message: Text(Self.bannerMessage(for: primaryLabelValue)),
      actionTitle: onViewDetails != nil
        ? Text("View Details", comment: "Button in profile spam notice banner to inspect applied Catbird labels.")
        : nil,
      action: onViewDetails
    )
    .accessibilityIdentifier("profile.automatedFunnelCallout")
  }

  static func bannerTitle(for labelValue: String) -> String {
    switch labelValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "impostor-staff":
      String(
        localized: "Unverified public-figure staff claim",
        comment: "Profile notice banner title when an account carries Catbird's impostor-staff label."
      )
    case "follow-spam":
      String(
        localized: "Suspected follow-spam bot",
        comment: "Profile notice banner title when an account carries Catbird's follow-spam label."
      )
    case AutomatedFunnelLabelPolicy.labelValue:
      String(
        localized: "Automated promo funnel",
        comment: "Profile notice banner title when an account carries Catbird's automated-funnel label."
      )
    case "solicitation-funnel":
      String(
        localized: "Solicitation funnel",
        comment: "Profile notice banner title when an account carries Catbird's solicitation-funnel label."
      )
    case "cloaked-reply":
      String(
        localized: "Cloaked reply spam",
        comment: "Profile notice banner title when an account carries Catbird's cloaked-reply label."
      )
    case "mention-spam":
      String(
        localized: "Mention spam",
        comment: "Profile notice banner title when an account carries Catbird's mention-spam label."
      )
    case "compromised-account":
      String(
        localized: "Possibly compromised account",
        comment: "Profile notice banner title when an account carries Catbird's compromised-account label."
      )
    default:
      String(
        localized: "Suspected spam account",
        comment: "Fallback profile notice banner title for Catbird anti-spam labels."
      )
    }
  }

  static func bannerMessage(for labelValue: String) -> String {
    switch labelValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "impostor-staff":
      String(
        localized:
          "Heads up: this account claims a management, PR, or assistant role for a public figure without mutual follow-back or a verified domain. Be cautious with unsolicited messages.",
        comment: "Profile notice banner message for Catbird's impostor-staff label."
      )
    case "follow-spam":
      String(
        localized:
          "This account exhibits bulk follow/unfollow spam patterns. Posts and replies are not hidden.",
        comment: "Profile notice banner message for Catbird's follow-spam label."
      )
    case AutomatedFunnelLabelPolicy.labelValue:
      AutomatedFunnelLabelPolicy.profileBioCalloutCopy
    case "solicitation-funnel":
      String(
        localized:
          "Heads up: this account repeatedly posts promotional or solicitation replies across unrelated threads.",
        comment: "Profile notice banner message for Catbird's solicitation-funnel label."
      )
    case "cloaked-reply":
      String(
        localized:
          "Heads up: this account used deceptive reply-threading patterns to trigger unsolicited mention notifications.",
        comment: "Profile notice banner message for Catbird's cloaked-reply label."
      )
    case "mention-spam":
      String(
        localized:
          "Heads up: this account sends high-volume unsolicited mentions across unrelated threads.",
        comment: "Profile notice banner message for Catbird's mention-spam label."
      )
    case "compromised-account":
      String(
        localized:
          "Heads up: this account shows signs of recent compromise or automated takeover activity.",
        comment: "Profile notice banner message for Catbird's compromised-account label."
      )
    default:
      AutomatedFunnelLabelPolicy.profileBioCalloutCopy
    }
  }
}
