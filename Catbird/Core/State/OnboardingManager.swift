import Foundation
import OSLog
import Petrel
import PetrelCatbird
import SwiftUI
import TipKit

public enum OnboardingCohortBranch: Equatable, Sendable {
  case coldStart(cameFromStarterPack: Bool)  // followsCount < 10
  case warmStart(existingFollowsCount: Int)  // followsCount >= 10

  public var isWarmStart: Bool {
    if case .warmStart = self { return true }
    return false
  }
}

public enum OnboardingFlowState: Equatable, Sendable {
  case spatialPrimer(cohort: OnboardingCohortBranch)
  case profileIdentity(cohort: OnboardingCohortBranch)
  case lensCalibration(cohort: OnboardingCohortBranch)
  case offlineFallbackSuggestedAccounts  // ONLY entered if CatbirdIntelligenceService is unreachable
  case completed
}

/// Persisted step indices for `WelcomeOnboardingView` resume across app restarts.
/// Raw values `0`, `1`, and `2` preserve backwards compatibility with existing persisted state.
public enum OnboardingResumeStep: Int, Equatable, Sendable {
  case spatialPrimer = 0
  case lensExplorer = 1
  case lensLineup = 2
  case profileIdentity = 3
}

public enum DiscourseTemperature: Int, CaseIterable, Identifiable, Sendable {
  case cool = 80  // maxRageBaitPermille = 80: also folds replies and quotes that turn into arguments
  case warm = 250  // maxRageBaitPermille = 250 (default)
  case unfiltered = 1000  // maxRageBaitPermille = 1000: no tone filtering

  public var id: Int { rawValue }

  public var shortLabel: String {
    switch self {
    case .cool: String(localized: "Fewer", comment: "Onboarding option: show fewer arguments in the timeline.")
    case .warm: String(localized: "Some", comment: "Onboarding option: show some arguments in the timeline (default).")
    case .unfiltered: String(localized: "All", comment: "Onboarding option: show every post regardless of tone.")
    }
  }

  public var subtitle: String {
    switch self {
    case .cool:
      String(
        localized: "Fold replies and quotes that turn into arguments",
        comment: "Onboarding explanation for showing fewer arguments.")
    case .warm:
      String(
        localized: "Keep disagreement, skip posts made to provoke",
        comment: "Onboarding explanation for the default tone setting.")
    case .unfiltered:
      String(localized: "Show everything as it’s posted", comment: "Onboarding explanation for no tone filtering.")
    }
  }
}

/// Curated, non-political moderated starter feed for 5-second cold-start skippers (`followsCount == 0`).
public enum EditorialCalmFeedGenerator {
  public static let defaultURIString = "at://did:plc:jfhpnnst6flqway4eaeqzj2a/app.bsky.feed.generator/for-science"
  public static let displayName = "Calm Starter · Craft & Science"
  public static let resumablePillCopy = "Ready to focus your lens? Tune anytime in 30 seconds."

  public static var defaultURI: ATProtocolURI {
    // Validated static AT-URI constant
    try! ATProtocolURI(uriString: defaultURIString)
  }
}

public struct LensCalibrationCommitPayload: Equatable, Sendable {
  public let userDID: String
  public let didsToFollow: [String]
  public let originalsOnlyDIDs: Set<String>
  public let quietedClusterIDs: [String]
  public let quietedClusterTitles: [String]
  public let pinnedFeedURIs: [String]
  public let pace: BlueCatbirdOnboardingDefs.BundleControlsPace
  public let temperature: DiscourseTemperature

  public init(
    userDID: String,
    didsToFollow: [String],
    originalsOnlyDIDs: Set<String>,
    quietedClusterIDs: [String],
    quietedClusterTitles: [String] = [],
    pinnedFeedURIs: [String] = [],
    pace: BlueCatbirdOnboardingDefs.BundleControlsPace = .value_balanced,
    temperature: DiscourseTemperature = .warm
  ) {
    self.userDID = userDID
    self.didsToFollow = didsToFollow
    self.originalsOnlyDIDs = originalsOnlyDIDs
    self.quietedClusterIDs = quietedClusterIDs
    self.quietedClusterTitles = quietedClusterTitles
    self.pinnedFeedURIs = pinnedFeedURIs
    self.pace = pace
    self.temperature = temperature
  }
}

/// Account-scoped pending retry state for onboarding follow chunks and pinned feeds that failed.
public struct PendingCommitRetryState: Codable, Equatable, Sendable {
  public var failedFollowDIDs: [String]
  public var failedPinnedFeedURIs: [String]

  public var isEmpty: Bool {
    failedFollowDIDs.isEmpty && failedPinnedFeedURIs.isEmpty
  }

  public init(failedFollowDIDs: [String] = [], failedPinnedFeedURIs: [String] = []) {
    self.failedFollowDIDs = failedFollowDIDs
    self.failedPinnedFeedURIs = failedPinnedFeedURIs
  }
}

extension Notification.Name {
  static let onboardingRouteToEditorialCalmFeed = Notification.Name("OnboardingRouteToEditorialCalmFeed")
  static let onboardingFirstFollowBatchApplied = Notification.Name("OnboardingFirstFollowBatchApplied")
}

/// Manages user onboarding state and progress tracking
@Observable
final class OnboardingManager {
  // MARK: - Properties

  let logger = Logger(subsystem: "blue.catbird", category: "OnboardingManager")
  let defaults: UserDefaults

  /// Current account DID scoping this manager instance
  var accountDID: String?

  // Onboarding completion states
  var hasCompletedWelcome: Bool = false
  var hasSeenSettingsTip: Bool = false

  // Control visibility of welcome sheet
  var showWelcomeSheet: Bool = false
  /// True when the user explicitly chose to rerun onboarding from Settings or Replay Tips.
  var isManualWelcomeReplay: Bool = false
  /// Optional one-shot starting step when launching welcome onboarding manually (0...3).
  var requestedWelcomeStartStep: Int?

  // Non-modal resumable Tune Lens pill shown when a cold-start user skips to Editorial Calm feed
  var showResumableLensPill: Bool = false
  /// Account-scoped pending retry state when background onboarding writes fail.
  var pendingCommitRetry: PendingCommitRetryState?
  var isRetryingPendingCommit: Bool = false

  // Signup Queue Gate (G67)
  var isSignupQueued: Bool = false
  var signupQueueState: SignupQueueState?
  // TipKit instance
  let settingsAccessTip = SettingsAccessTip()

  @ObservationIgnored var detachedCommitTasks: [String: Task<Void, Never>] = [:]
  @ObservationIgnored var activeCommitIDs: [String: UUID] = [:]

  // UserDefaults keys for persistence
  enum UserDefaultsKeys {
    static let hasCompletedWelcome = "onboarding.hasCompletedWelcome"
    static let hasSeenSettingsTip = "onboarding.hasSeenSettingsTip"
    static let onboardingVersion = "onboarding.version"
    static let currentStep = "onboarding.currentStep"
    static let pendingWelcomeReplay = "onboarding.pendingWelcomeReplay"
    static let explorerSnapshot = "onboarding.explorerSnapshot"
    static let skippedAtStep = "onboarding.skippedAtStep"
    static let editorialCalmLanding = "onboarding.editorialCalmLanding"
    static let pendingCommitRetry = "onboarding.pendingCommitRetry"
  }

  /// Set when the user asks to replay tips; the app resets TipKit's datastore before configuring it on next launch.
  static let resetTipsOnNextLaunchKey = "tips.resetOnNextLaunch"

  // Current onboarding version - increment when adding new flows
  private let currentOnboardingVersion = 1

  // MARK: - Initialization

  init(accountDID: String? = nil, userDefaults: UserDefaults = .standard) {
    self.accountDID = accountDID
    self.defaults = userDefaults
    loadOnboardingState()
    logger.debug("OnboardingManager initialized for account: \(accountDID ?? "global")")
  }

  // MARK: - Account Configuration

  /// Configure manager for a specific account DID
  func configure(accountDID: String) {
    if let previousDID = self.accountDID, previousDID != accountDID {
      cancelDetachedCommitTask(for: previousDID)
    }
    self.accountDID = accountDID
    loadOnboardingState()
  }

  /// Cancels any active detached background onboarding commit task for `did` (or the current account).
  func cancelDetachedCommitTask(for did: String? = nil) {
    guard let targetDID = did ?? accountDID, !targetDID.isEmpty else { return }
    detachedCommitTasks[targetDID]?.cancel()
    detachedCommitTasks.removeValue(forKey: targetDID)
    activeCommitIDs.removeValue(forKey: targetDID)
  }

  /// Cancels all active detached background onboarding commit tasks across accounts.
  func cancelAllDetachedCommitTasks() {
    for task in detachedCommitTasks.values {
      task.cancel()
    }
    detachedCommitTasks.removeAll()
    activeCommitIDs.removeAll()
  }

  /// Helper to generate scoped UserDefaults keys
  func scopedKey(_ key: String, for did: String? = nil) -> String {
    let targetDID = did ?? accountDID
    if let targetDID, !targetDID.isEmpty {
      return "onboarding.\(targetDID).\(key)"
    }
    return key
  }

  // MARK: - State Management

  /// Load onboarding state from UserDefaults and sync with TipKit
  func loadOnboardingState() {
    let savedVersion = defaults.integer(forKey: UserDefaultsKeys.onboardingVersion)
    if savedVersion < self.currentOnboardingVersion {
      logger.info("Onboarding version updated from \(savedVersion) to \(self.currentOnboardingVersion)")
      resetOnboardingForNewVersion()
    }

    let welcomeKey = scopedKey(UserDefaultsKeys.hasCompletedWelcome)
    self.hasCompletedWelcome = defaults.bool(forKey: welcomeKey)
    self.hasSeenSettingsTip = defaults.bool(forKey: UserDefaultsKeys.hasSeenSettingsTip)
    self.showResumableLensPill = defaults.bool(forKey: scopedKey(UserDefaultsKeys.editorialCalmLanding))
    self.pendingCommitRetry = pendingCommitRetryState(for: accountDID)

    Task {
      if self.hasSeenSettingsTip {
        self.settingsAccessTip.invalidate(reason: .actionPerformed)
      }
    }

    logger.debug(
      "Loaded onboarding state - welcome: \(self.hasCompletedWelcome), settings: \(self.hasSeenSettingsTip) for account: \(self.accountDID ?? "global")"
    )
  }

  /// Save onboarding state to UserDefaults
  func saveOnboardingState(for did: String? = nil) {
    let welcomeKey = scopedKey(UserDefaultsKeys.hasCompletedWelcome, for: did)
    defaults.set(self.hasCompletedWelcome, forKey: welcomeKey)
    defaults.set(self.hasSeenSettingsTip, forKey: UserDefaultsKeys.hasSeenSettingsTip)
    defaults.set(self.currentOnboardingVersion, forKey: UserDefaultsKeys.onboardingVersion)

    logger.debug("Saved onboarding state for account: \(did ?? self.accountDID ?? "global")")
  }

  /// Reset onboarding state for new app version
  private func resetOnboardingForNewVersion() {
    defaults.set(self.currentOnboardingVersion, forKey: UserDefaultsKeys.onboardingVersion)
  }
}

extension OnboardingManager {
  /// Account-scoped snapshot of Step 1 (`Choose Topics`) selections so resuming onboarding on
  /// Step 2 (`Feeds & Accounts`) restores the chosen topics, groups, feeds, and accounts.
  public struct ExplorerSelectionSnapshot: Codable, Equatable, Sendable {
    public struct PickedCommunity: Codable, Equatable, Sendable {
      public let communityId: Int
      public let weight: Int

      public init(communityId: Int, weight: Int) {
        self.communityId = communityId
        self.weight = weight
      }
    }

    public struct FollowChoices: Codable, Equatable, Sendable {
      public let enabledDIDs: [String]
      public let disabledDIDs: [String]
      public let isFeedsOnlyMode: Bool
      public let originalsOnlyOverrides: [String: Bool]?
      public let excludedDIDs: [String]?

      public init(
        enabledDIDs: [String],
        disabledDIDs: [String],
        isFeedsOnlyMode: Bool,
        originalsOnlyOverrides: [String: Bool]? = nil,
        excludedDIDs: [String]? = nil
      ) {
        self.enabledDIDs = enabledDIDs
        self.disabledDIDs = disabledDIDs
        self.isFeedsOnlyMode = isFeedsOnlyMode
        self.originalsOnlyOverrides = originalsOnlyOverrides
        self.excludedDIDs = excludedDIDs
      }
    }

    public struct FeedChoices: Codable, Equatable, Sendable {
      public let selectedURIs: [String]
      public let deselectedURIs: [String]
      public let introducedDefaultURIs: [String]

      public init(selectedURIs: [String], deselectedURIs: [String], introducedDefaultURIs: [String]) {
        self.selectedURIs = selectedURIs
        self.deselectedURIs = deselectedURIs
        self.introducedDefaultURIs = introducedDefaultURIs
      }
    }

    public struct TasteControls: Codable, Equatable, Sendable {
      public let pace: String
      public let originalsOnlyForHeavyReposters: Bool

      public init(pace: String, originalsOnlyForHeavyReposters: Bool) {
        self.pace = pace
        self.originalsOnlyForHeavyReposters = originalsOnlyForHeavyReposters
      }
    }

    public var communities: [PickedCommunity]
    public var topicLensSlugs: [String]
    public var customTopics: [String]
    /// The topic feed URIs each custom topic matched when it was added, keyed by lowercased topic.
    public var customTopicFeedURIs: [String: [String]]?
    /// The Bluesky interest IDs each custom topic's search implied, keyed by lowercased topic.
    public var customTopicInterestIDs: [String: [String]]?
    public var pinnedDIDs: [String]
    public var blueskyInterestIDs: [String]?
    public var followChoices: FollowChoices?
    public var feedChoices: FeedChoices?
    public var tasteControls: TasteControls?

    public init(
      communities: [PickedCommunity] = [],
      topicLensSlugs: [String] = [],
      customTopics: [String] = [],
      customTopicFeedURIs: [String: [String]]? = nil,
      customTopicInterestIDs: [String: [String]]? = nil,
      pinnedDIDs: [String] = [],
      blueskyInterestIDs: [String]? = nil,
      followChoices: FollowChoices? = nil,
      feedChoices: FeedChoices? = nil,
      tasteControls: TasteControls? = nil
    ) {
      self.communities = communities
      self.topicLensSlugs = topicLensSlugs
      self.customTopics = customTopics
      self.customTopicFeedURIs = customTopicFeedURIs
      self.customTopicInterestIDs = customTopicInterestIDs
      self.pinnedDIDs = pinnedDIDs
      self.blueskyInterestIDs = blueskyInterestIDs
      self.followChoices = followChoices
      self.feedChoices = feedChoices
      self.tasteControls = tasteControls
    }
  }
}
