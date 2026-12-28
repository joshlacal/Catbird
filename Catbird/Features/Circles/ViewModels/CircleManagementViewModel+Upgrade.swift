import Foundation
import Petrel

/// Structured member coverage counts from an encryption upgrade eligibility check.
struct CircleUpgradeCoverage: Equatable, Sendable {
  let eligibleCount: Int
  let excludedCount: Int
  let totalCount: Int

  var isEmptyRoster: Bool { totalCount == 0 }
  var allEligible: Bool { totalCount > 0 && excludedCount == 0 }
  var hasExclusions: Bool { excludedCount > 0 }
}

extension CircleManagementViewModel {
  /// Members the last upgrade dry run confirmed can carry over.
  var upgradeEligible: [DID] {
    if case .checked(let eligible, _) = upgradeEligibility { return eligible }
    return []
  }

  /// Structured coverage counts from the last upgrade eligibility check, or `nil`
  /// before a check completes or when the check itself failed.
  var upgradeCoverage: CircleUpgradeCoverage? {
    guard case .checked(let eligible, let ineligible) = upgradeEligibility else {
      return nil
    }
    return CircleUpgradeCoverage(
      eligibleCount: eligible.count,
      excludedCount: ineligible.count,
      totalCount: eligible.count + ineligible.count
    )
  }

  /// Whether the last upgrade eligibility check failed for a transient reason
  /// and can be retried from the confirmation sheet.
  var canRetryUpgradeEligibilityCheck: Bool {
    if case .checkFailed(.temporary) = upgradeEligibility {
      return true
    }
    return false
  }
}

extension CircleManagementCopy {
  static var upgradeNewSpaceSummary: String {
    String(
      localized: "Future posts will be end-to-end encrypted in a new Space.",
      comment: "Summary in the upgrade confirmation sheet explaining that future posts move to a new encrypted Space."
    )
  }

  static var upgradePlaintextRetentionSummary: String {
    String(
      localized: "Earlier plaintext posts stay in the original Space and are not moved.",
      comment:
        "Disclosure in the upgrade confirmation sheet explaining that existing plaintext posts stay in the old Space."
    )
  }

  static var upgradeMemberCoverageHeader: String {
    String(
      localized: "Member Coverage",
      comment: "Section header in the upgrade confirmation sheet showing which members can carry over."
    )
  }

  static var upgradeBeforeYouUpgradeHeader: String {
    String(
      localized: "Before You Upgrade",
      comment: "Section header in the upgrade confirmation sheet listing key disclosures before confirming."
    )
  }

  static var upgradeIrreversibleDisclosure: String {
    String(
      localized: "This upgrade cannot be undone.",
      comment: "Disclosure in the upgrade confirmation sheet explaining that upgrading to encryption is irreversible."
    )
  }

  static var upgradeKeysAutomaticDisclosure: String {
    String(
      localized: "Eligible members receive encryption keys automatically.",
      comment: "Disclosure in the upgrade confirmation sheet explaining how eligible members receive keys."
    )
  }

  static func upgradeAllMembersCarryOver(count: Int) -> String {
    if count == 1 {
      return String(
        localized: "1 member can carry over",
        comment: "Coverage summary when a Circle has one member and that member is eligible for encryption."
      )
    }
    return String(
      localized: "All \(count) members can carry over",
      comment:
        "Coverage summary when all current Circle members are eligible for encryption — %1$lld is the member count."
    )
  }

  static var upgradeAllMembersReadyDetail: String {
    String(
      localized: "Every current member has encrypted features enabled.",
      comment: "Subtitle under the all-eligible coverage summary in the upgrade confirmation sheet."
    )
  }

  static func upgradeReviewMembers(count: Int) -> String {
    if count == 1 {
      return String(
        localized: "Review 1 member",
        comment: "Disclosure row label to review the single eligible Circle member before upgrading."
      )
    }
    return String(
      localized: "Review \(count) members",
      comment: "Disclosure row label to review eligible Circle members before upgrading — %1$lld is the member count."
    )
  }

  static var upgradeEmptyCircleTitle: String {
    String(
      localized: "No members yet",
      comment: "Coverage summary title when upgrading a Circle that currently has zero members."
    )
  }

  static var upgradeEmptyCircleDetail: String {
    String(
      localized: "This Circle has no members yet. Future members will need encrypted features enabled to join.",
      comment: "Coverage summary detail when upgrading a Circle with zero members."
    )
  }

  static func upgradePartialCarryOver(eligibleCount: Int, totalCount: Int) -> String {
    String(
      localized: "\(eligibleCount) of \(totalCount) members can carry over",
      comment:
        "Coverage summary when only some Circle members are eligible — %1$lld is eligible count, %2$lld is total count."
    )
  }

  static func upgradeExcludedMembersDetail(excludedCount: Int) -> String {
    if excludedCount == 1 {
      return String(
        localized: "1 member hasn't enabled encrypted features yet and won't be included.",
        comment: "Subtitle explaining that one Circle member will be excluded from the encrypted upgrade."
      )
    }
    return String(
      localized: "\(excludedCount) members haven't enabled encrypted features yet and won't be included.",
      comment:
        "Subtitle explaining how many Circle members will be excluded from the upgrade — %1$lld is the excluded count."
    )
  }

  static var upgradeExcludedMemberBadge: String {
    String(
      localized: "Encrypted features not enabled",
      comment: "Detail label under an excluded member row in the upgrade confirmation sheet."
    )
  }

  static var upgradeCheckingEligibility: String {
    String(
      localized: "Checking member eligibility...",
      comment: "Status text shown in the upgrade confirmation sheet while eligibility is being checked."
    )
  }

  static var upgradeSpaceCreatedPendingActivation: String {
    String(
      localized: "Encrypted Space created. Retry activation below to finish.",
      comment:
        "Status text shown in the upgrade confirmation sheet when the new encrypted Space failed activation."
    )
  }

  static var upgradeRetryCheck: String {
    String(
      localized: "Retry Check",
      comment: "Button title to retry a failed member eligibility check in the upgrade confirmation sheet."
    )
  }

  static var upgradeProgressStatus: String {
    String(
      localized: "Upgrading Circle...",
      comment: "Progress label shown inside the upgrade confirmation sheet while the encryption upgrade runs."
    )
  }

  static var upgradeRetryAction: String {
    String(
      localized: "Retry Upgrade",
      comment: "Button title to retry a failed encryption upgrade inline inside the confirmation sheet."
    )
  }

  static var upgradeResumeAction: String {
    String(
      localized: "Resume Upgrade",
      comment: "Button title to resume an incomplete encryption upgrade inline inside the confirmation sheet."
    )
  }

  static var upgradeRetryActivationAction: String {
    String(
      localized: "Retry Activation",
      comment: "Button title to retry AppView activation after an encryption upgrade."
    )
  }

  static func upgradeActivationFailed(message: String) -> String {
    String(
      localized: "AppView activation failed: \(message)",
      comment:
        "Error message inside the upgrade sheet when AppView activation fails — %1$@ is the failure reason."
    )
  }

  static var upgradeReviewMembersTitle: String {
    String(
      localized: "Eligible Members",
      comment: "Navigation title for the list of eligible members carrying over to the encrypted Circle."
    )
  }

  static var upgradeReviewMembersFooter: String {
    String(
      localized: "These members will automatically receive encryption keys for the new Space.",
      comment: "Footer in the eligible members review screen explaining key distribution."
    )
  }
}
