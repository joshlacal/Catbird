import Foundation
import PetrelCatbird

// MARK: - Pace Wording

extension SceneOnboardingViewModel {
  /// The line under a pace option. A live server follows the same accounts at every pace and only
  /// changes what it delivers from them, so its options never state an account count.
  public func paceSubtitle(for option: BlueCatbirdOnboardingDefs.BundleControlsPace) -> String {
    guard isLiveEngine else {
      switch option {
      case .value_calm:
        return String(localized: "~18 accounts", comment: "Approximate account count subtitle for Calm pace option.")
      case .value_balanced, .unknown:
        return String(localized: "~25 accounts", comment: "Approximate account count subtitle for Balanced pace option.")
      case .value_lively:
        return String(localized: "~34 accounts", comment: "Approximate account count subtitle for Lively pace option.")
      }
    }
    switch option {
    case .value_calm:
      return originalsOnlyForHeavyReposters
        ? String(localized: "Fewer reposts", comment: "Pace option subtitle when heavy reposters are set to originals-only.")
        : String(localized: "Every post", comment: "Pace option subtitle when all posts and reposts are shown.")
    case .value_balanced, .value_lively, .unknown:
      return String(localized: "Every post", comment: "Pace option subtitle when all posts and reposts are shown.")
    }
  }

  /// A note under the pace options for a live server, which keeps the lineup the same at every pace.
  public var paceFootnote: String? {
    guard isLiveEngine else { return nil }
    return String(
      localized: "Pace changes how much you see from heavy reposters, never who you follow.",
      comment: "Explanatory footnote under pace options in scene onboarding."
    )
  }

  /// Plain display name for the currently selected daily feed pace.
  public var activePaceTitle: String {
    switch pace {
    case .value_calm:
      String(localized: "Calm", comment: "Active pace badge title for Calm pace.")
    case .value_balanced, .unknown:
      String(localized: "Balanced", comment: "Active pace badge title for Balanced pace.")
    case .value_lively:
      String(localized: "Lively", comment: "Active pace badge title for Lively pace.")
    }
  }

  /// Concrete explanation of what the currently selected pace does and when it takes effect.
  public var activePaceExplanation: String {
    if isLiveEngine {
      switch pace {
      case .value_calm:
        return originalsOnlyForHeavyReposters
          ? String(
            localized: "Calm is selected: busy reposters in your suggested accounts default to Originals-Only (hiding their reposts) once you save in Feeds & Accounts.",
            comment: "Explanation of Calm pace when live engine and repost filter are active."
          )
          : String(
            localized: "Calm is selected, but the repost filter below is off—turn it on to automatically hide reposts from frequent sharers when you save.",
            comment: "Explanation of Calm pace when live engine is active and repost filter is off."
          )
      case .value_balanced, .unknown:
        return String(
          localized: "Balanced is selected: suggested accounts keep a normal mix of posts and reposts. Changes apply when you save in Feeds & Accounts.",
          comment: "Explanation of Balanced pace when live engine is active."
        )
      case .value_lively:
        return String(
          localized: "Lively is selected: keeps all original posts and reposts from suggested accounts so your Home feed stays active. Changes apply when you save.",
          comment: "Explanation of Lively pace when live engine is active."
        )
      }
    }
    switch pace {
    case .value_calm:
      return String(
        localized: "Calm is selected: suggests a smaller lineup (~18 accounts) for a quieter daily Home feed when you save.",
        comment: "Explanation of Calm pace for non-live engine."
      )
    case .value_balanced, .unknown:
      return String(
        localized: "Balanced is selected: suggests a medium lineup (~25 accounts) for a steady daily Home feed when you save.",
        comment: "Explanation of Balanced pace for non-live engine."
      )
    case .value_lively:
      return String(
        localized: "Lively is selected: suggests a fuller lineup (~34 accounts) for a busier daily Home feed when you save.",
        comment: "Explanation of Lively pace for non-live engine."
      )
    }
  }

  /// Clear status explanation for the per-account Repost Filter toggle.
  public var repostFilterStatusExplanation: String {
    if originalsOnlyForHeavyReposters {
      return String(
        localized: "Active for this setup: frequent reposters you follow from Feeds & Accounts will be added to your device’s Hidden Reposts list, keeping their original posts while hiding their reposts.",
        comment: "Explanation when Mute Reposts from Frequent Sharers is enabled."
      )
    }
    return String(
      localized: "Off for this setup: suggested accounts will show both their original posts and their reposts unless you hide an account’s reposts individually.",
      comment: "Explanation when Mute Reposts from Frequent Sharers is disabled."
    )
  }
}
