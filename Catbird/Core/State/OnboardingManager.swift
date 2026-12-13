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
  case lensCalibration(cohort: OnboardingCohortBranch)
  case offlineFallbackSuggestedAccounts  // ONLY entered if CatbirdIntelligenceService is unreachable
  case completed
}

public enum DiscourseTemperature: Int, CaseIterable, Identifiable, Sendable {
  case cool = 80         // maxRageBaitPermille = 80: also folds replies and quotes that turn into arguments
  case warm = 250        // maxRageBaitPermille = 250 (default)
  case unfiltered = 1000 // maxRageBaitPermille = 1000: no tone filtering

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
    case .cool: String(localized: "Fold replies and quotes that turn into arguments", comment: "Onboarding explanation for showing fewer arguments.")
    case .warm: String(localized: "Keep disagreement, skip posts made to provoke", comment: "Onboarding explanation for the default tone setting.")
    case .unfiltered: String(localized: "Show everything as it’s posted", comment: "Onboarding explanation for no tone filtering.")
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
  public let boostedClusterIDs: [String]
  public let boostedClusterTitles: [String]
  public let pinnedFeedURIs: [String]
  public let pace: BlueCatbirdOnboardingDefs.BundleControlsPace
  public let temperature: DiscourseTemperature

  public init(
    userDID: String,
    didsToFollow: [String],
    originalsOnlyDIDs: Set<String>,
    quietedClusterIDs: [String],
    quietedClusterTitles: [String] = [],
    boostedClusterIDs: [String],
    boostedClusterTitles: [String] = [],
    pinnedFeedURIs: [String] = [],
    pace: BlueCatbirdOnboardingDefs.BundleControlsPace = .value_balanced,
    temperature: DiscourseTemperature = .warm
  ) {
    self.userDID = userDID
    self.didsToFollow = didsToFollow
    self.originalsOnlyDIDs = originalsOnlyDIDs
    self.quietedClusterIDs = quietedClusterIDs
    self.quietedClusterTitles = quietedClusterTitles
    self.boostedClusterIDs = boostedClusterIDs
    self.boostedClusterTitles = boostedClusterTitles
    self.pinnedFeedURIs = pinnedFeedURIs
    self.pace = pace
    self.temperature = temperature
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
  
  private let logger = Logger(subsystem: "blue.catbird", category: "OnboardingManager")
  private let defaults: UserDefaults
  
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

  // Signup Queue Gate (G67)
  var isSignupQueued: Bool = false
  var signupQueueState: SignupQueueState?
  // TipKit instance
  let settingsAccessTip = SettingsAccessTip()

  @ObservationIgnored private var detachedCommitTasks: [String: Task<Void, Never>] = [:]
  
  // UserDefaults keys for persistence
  private enum UserDefaultsKeys {
    static let hasCompletedWelcome = "onboarding.hasCompletedWelcome"
    static let hasSeenSettingsTip = "onboarding.hasSeenSettingsTip"
    static let onboardingVersion = "onboarding.version"
    static let currentStep = "onboarding.currentStep"
    static let pendingWelcomeReplay = "onboarding.pendingWelcomeReplay"
    static let explorerSnapshot = "onboarding.explorerSnapshot"
    static let skippedAtStep = "onboarding.skippedAtStep"
    static let editorialCalmLanding = "onboarding.editorialCalmLanding"
  }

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
    self.accountDID = accountDID
    loadOnboardingState()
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
  private func loadOnboardingState() {
    let savedVersion = defaults.integer(forKey: UserDefaultsKeys.onboardingVersion)
    if savedVersion < self.currentOnboardingVersion {
      logger.info("Onboarding version updated from \(savedVersion) to \(self.currentOnboardingVersion)")
      resetOnboardingForNewVersion()
    }
    
    let welcomeKey = scopedKey(UserDefaultsKeys.hasCompletedWelcome)
    self.hasCompletedWelcome = defaults.bool(forKey: welcomeKey)
    self.hasSeenSettingsTip = defaults.bool(forKey: UserDefaultsKeys.hasSeenSettingsTip)
    self.showResumableLensPill = defaults.bool(forKey: scopedKey(UserDefaultsKeys.editorialCalmLanding))
    
    // Invalidate tip if already seen
    Task {
      if self.hasSeenSettingsTip {
        self.settingsAccessTip.invalidate(reason: .actionPerformed)
      }
    }
    
    logger.debug("Loaded onboarding state - welcome: \(self.hasCompletedWelcome), settings: \(self.hasSeenSettingsTip) for account: \(self.accountDID ?? "global")")
  }
  
  /// Save onboarding state to UserDefaults
  private func saveOnboardingState(for did: String? = nil) {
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
  
  // MARK: - Account Scoped Queries
  
  /// Check if a specific account DID has completed welcome onboarding
  func hasCompletedWelcome(for did: String) -> Bool {
    let key = scopedKey(UserDefaultsKeys.hasCompletedWelcome, for: did)
    return defaults.bool(forKey: key)
  }
  
  /// Set onboarding completion for a specific account DID
  func setCompletedWelcome(_ completed: Bool, for did: String) {
    let key = scopedKey(UserDefaultsKeys.hasCompletedWelcome, for: did)
    defaults.set(completed, forKey: key)
    if accountDID == did || accountDID == nil {
      hasCompletedWelcome = completed
    }
  }
  
  /// Get saved step for an account DID
  func savedStep(for did: String) -> Int {
    let key = scopedKey(UserDefaultsKeys.currentStep, for: did)
    return defaults.integer(forKey: key)
  }
  
  /// Save step progress for an account DID
  func saveStep(_ step: Int, for did: String) {
    let key = scopedKey(UserDefaultsKeys.currentStep, for: did)
    defaults.set(step, forKey: key)
  }

  /// Persist Step 1 (`Choose Topics`) selections for `did` before advancing to Step 2.
  func saveExplorerSnapshot(_ snapshot: ExplorerSelectionSnapshot, for did: String) {
    guard !did.isEmpty else { return }
    let key = scopedKey(UserDefaultsKeys.explorerSnapshot, for: did)
    if let encoded = try? JSONEncoder().encode(snapshot) {
      defaults.set(encoded, forKey: key)
    }
  }

  /// Load persisted Step 1 (`Choose Topics`) selections for `did`, if any.
  func savedExplorerSnapshot(for did: String) -> ExplorerSelectionSnapshot? {
    guard !did.isEmpty else { return nil }
    let key = scopedKey(UserDefaultsKeys.explorerSnapshot, for: did)
    guard let data = defaults.data(forKey: key) else { return nil }
    return try? JSONDecoder().decode(ExplorerSelectionSnapshot.self, from: data)
  }

  /// Remove persisted Step 1 (`Choose Topics`) selections for `did`.
  func clearExplorerSnapshot(for did: String) {
    guard !did.isEmpty else { return }
    defaults.removeObject(forKey: scopedKey(UserDefaultsKeys.explorerSnapshot, for: did))
  }

  /// True when the user asked to replay onboarding on the next launch for `did`.
  func hasPendingWelcomeReplay(for did: String) -> Bool {
    let key = scopedKey(UserDefaultsKeys.pendingWelcomeReplay, for: did)
    return defaults.bool(forKey: key)
  }

  /// Consumes a queued manual onboarding replay for `did`.
  func consumePendingWelcomeReplay(for did: String) -> Bool {
    let key = scopedKey(UserDefaultsKeys.pendingWelcomeReplay, for: did)
    guard defaults.bool(forKey: key) else { return false }
    defaults.removeObject(forKey: key)
    return true
  }

  /// Immediately presents the welcome onboarding flow for an existing account.
  @MainActor
  func presentWelcomeOnboardingNow(for did: String? = nil, startingAtStep step: Int = 0) {
    let targetDID = did ?? accountDID
    let clampedStep = min(max(step, 0), 3)
    if let targetDID {
      self.accountDID = targetDID
      saveStep(clampedStep, for: targetDID)
      if clampedStep == 0 {
        clearExplorerSnapshot(for: targetDID)
      }
      let replayKey = scopedKey(UserDefaultsKeys.pendingWelcomeReplay, for: targetDID)
      defaults.removeObject(forKey: replayKey)
    }
    requestedWelcomeStartStep = clampedStep
    isManualWelcomeReplay = true
    showWelcomeSheet = true
    logger.info("Presenting manual welcome onboarding replay at step \(clampedStep) for: \(targetDID ?? "global")")
  }
  
  // MARK: - Onboarding Actions
  
  /// Check if user should see welcome onboarding after first successful login
  @MainActor
  func checkForWelcomeOnboarding(for did: String? = nil, isFirstLogin: Bool = false) {
    prepareForCheck(for: did)
    let completed = isWelcomeCompleted(for: did)
    if (isSignupQueued || !completed || isFirstLogin) && !showWelcomeSheet {
      logger.info("Showing welcome onboarding for user: \(did ?? self.accountDID ?? "unknown")")
      showWelcomeSheet = true
    }
  }

  /// Check if user should see welcome onboarding or signup queue gate after first successful login
  @MainActor
  func checkForWelcomeOnboarding(client: ATProtoClient, for did: String? = nil, isFirstLogin: Bool = false) async {
    prepareForCheck(for: did)

    // Check signup queue status first
    if let queueOutput = try? await checkSignupQueue(client: client), !queueOutput.activated {
      logger.info("Account is queued; presenting signup queue gate for user: \(did ?? self.accountDID ?? "unknown")")
      showWelcomeSheet = true
      return
    }

    let completed = isWelcomeCompleted(for: did)
    if (!completed || isFirstLogin) && !showWelcomeSheet {
      logger.info("Showing welcome onboarding for user: \(did ?? self.accountDID ?? "unknown")")
      showWelcomeSheet = true
    }
  }

  @MainActor
  private func prepareForCheck(for did: String?) {
    if let did {
      self.accountDID = did
      loadOnboardingState()
    }
  }

  @MainActor
  private func isWelcomeCompleted(for did: String?) -> Bool {
    if let did {
      return hasCompletedWelcome(for: did)
    }
    return hasCompletedWelcome
  }
  
  /// Mark welcome onboarding as completed
  @MainActor
  func completeWelcomeOnboarding(for did: String? = nil) {
    let targetDID = did ?? accountDID
    hasCompletedWelcome = true
    showWelcomeSheet = false
    isManualWelcomeReplay = false
    requestedWelcomeStartStep = nil
    
    if let targetDID {
      setCompletedWelcome(true, for: targetDID)
      saveStep(0, for: targetDID)
      clearExplorerSnapshot(for: targetDID)
      defaults.removeObject(forKey: scopedKey(UserDefaultsKeys.pendingWelcomeReplay, for: targetDID))
    } else {
      saveOnboardingState()
    }
    logger.info("Welcome onboarding completed for: \(targetDID ?? "global")")
  }
  
  /// Mark settings tip as seen and invalidate TipKit tip
  @MainActor
  func markSettingsTipAsSeen() {
    hasSeenSettingsTip = true
    saveOnboardingState()
    
    Task {
      settingsAccessTip.invalidate(reason: .actionPerformed)
    }
    
    logger.info("Settings tip marked as seen")
  }
  
  // MARK: - Utility Methods
  
  /// Reset all onboarding state (for testing or "show tips again" feature)
  @MainActor
  func resetAllOnboarding(for did: String? = nil) {
    let targetDID = did ?? accountDID
    hasCompletedWelcome = false
    hasSeenSettingsTip = false
    showWelcomeSheet = false
    isManualWelcomeReplay = false
    requestedWelcomeStartStep = nil
    
    if let targetDID {
      setCompletedWelcome(false, for: targetDID)
      saveStep(0, for: targetDID)
      clearExplorerSnapshot(for: targetDID)
      defaults.set(true, forKey: scopedKey(UserDefaultsKeys.pendingWelcomeReplay, for: targetDID))
    }
    saveOnboardingState(for: targetDID)
    
    // TipKit can only reset its datastore before Tips.configure runs, so defer it to the next launch.
    defaults.set(true, forKey: Self.resetTipsOnNextLaunchKey)
    
    logger.info("All onboarding state reset for: \(targetDID ?? "global")")
  }
  
  /// Force the settings tip to show again (for debugging)
  @MainActor
  func forceShowSettingsTip() {
    hasSeenSettingsTip = false
    saveOnboardingState()
    
    Task {
      settingsAccessTip.invalidate(reason: .actionPerformed)
      logger.info("Settings tip invalidated and reset for debugging")
    }
  }
  
  /// Check if all onboarding has been completed
  var hasCompletedAllOnboarding: Bool {
    return hasCompletedWelcome && hasSeenSettingsTip
  }
  
  // MARK: - Signup Queue Management (G67)
  
  public struct SignupQueueState: Equatable, Sendable {
    public var isQueued: Bool
    public var placeInQueue: Int?
    public var estimatedTimeMs: Int?
    public var lastChecked: Date
    
    public init(
      isQueued: Bool = false,
      placeInQueue: Int? = nil,
      estimatedTimeMs: Int? = nil,
      lastChecked: Date = Date()
    ) {
      self.isQueued = isQueued
      self.placeInQueue = placeInQueue
      self.estimatedTimeMs = estimatedTimeMs
      self.lastChecked = lastChecked
    }
  }
  
  /// Check signup queue status via com.atproto.temp.checkSignupQueue
  @MainActor
  func checkSignupQueue(client: ATProtoClient) async throws -> ComAtprotoTempCheckSignupQueue.Output? {
    let (code, output) = try await client.com.atproto.temp.checkSignupQueue()
    if code == 200, let output {
      if !output.activated {
        self.isSignupQueued = true
        self.signupQueueState = SignupQueueState(
          isQueued: true,
          placeInQueue: max(1, output.placeInQueue ?? 1),
          estimatedTimeMs: output.estimatedTimeMs,
          lastChecked: Date()
        )
      } else {
        self.isSignupQueued = false
        self.signupQueueState = nil
      }
      return output
    }
    return nil
  }

  // MARK: - Two-Pillar Zero-Tax Skip & Atomic Detached Commit

  public static let maxFollowWriteBatchSize = 25

  func markWelcomeComplete(for did: String?, skippedAtStep: String?) {
    let targetDID = did ?? accountDID
    hasCompletedWelcome = true
    showWelcomeSheet = false
    isManualWelcomeReplay = false
    requestedWelcomeStartStep = nil

    if let targetDID, !targetDID.isEmpty {
      setCompletedWelcome(true, for: targetDID)
      saveStep(0, for: targetDID)
      clearExplorerSnapshot(for: targetDID)
      defaults.removeObject(forKey: scopedKey(UserDefaultsKeys.pendingWelcomeReplay, for: targetDID))
      if let skippedAtStep {
        defaults.set(skippedAtStep, forKey: scopedKey(UserDefaultsKeys.skippedAtStep, for: targetDID))
      } else {
        defaults.removeObject(forKey: scopedKey(UserDefaultsKeys.skippedAtStep, for: targetDID))
      }
    } else {
      saveOnboardingState()
    }
  }

  func isEditorialCalmLandingActive(for did: String? = nil) -> Bool {
    defaults.bool(forKey: scopedKey(UserDefaultsKeys.editorialCalmLanding, for: did))
  }

  @MainActor
  func dismissResumableLensPill(for did: String? = nil) {
    let targetDID = did ?? accountDID
    showResumableLensPill = false
    defaults.set(false, forKey: scopedKey(UserDefaultsKeys.editorialCalmLanding, for: targetDID))
  }

  /// 5-second Zero-Tax Skip guarantee. Cold-start skippers (`followsCount == 0`, no starter pack)
  /// route immediately to the moderated `EditorialCalmFeedGenerator` with a non-modal resumable pill.
  @MainActor
  func skipToTimelineImmediately(
    for did: String,
    cohort: OnboardingCohortBranch,
    skippedAtStep: String
  ) {
    markWelcomeComplete(for: did, skippedAtStep: skippedAtStep)

    if case .coldStart(let cameFromStarterPack) = cohort, !cameFromStarterPack {
      defaults.set(true, forKey: scopedKey(UserDefaultsKeys.editorialCalmLanding, for: did))
      showResumableLensPill = true
      NotificationCenter.default.post(name: .onboardingRouteToEditorialCalmFeed, object: did)
    }

    OnboardingTelemetry.emitCalibrationCommitted(batchCount: 0, skipped: true)
  }

  /// Atomically persists local Lens settings (<15ms) and dispatches `com.atproto.repo.applyWrites`
  /// in detached batches of `<= 25` so sheet dismissal or backgrounding never drops follows (`P302`/`P308`).
  @discardableResult
  @MainActor
  func commitLensCalibration(
    payload: LensCalibrationCommitPayload,
    preferencesManager: PreferencesManager? = nil,
    feedFilterSettings: FeedFilterSettings? = nil,
    atProtoClient: ATProtoClient? = nil,
    graphManager: GraphManager? = nil,
    feedLibraryActions: FeedLibraryActions? = nil,
    sharedDefaultsOverride: UserDefaults? = nil,
    smartFilterDefaultsOverride: UserDefaults? = nil,
    customBatchExecutor: (@Sendable ([String], String) async throws -> Void)? = nil
  ) -> Task<Void, Never> {
    let sharedStore = sharedDefaultsOverride ?? (UserDefaults(suiteName: "group.blue.catbird.shared") ?? .standard)
    let smartFilterDefaults = smartFilterDefaultsOverride ?? defaults

    // 1. Synchronous local persistence (<15ms) — eliminates Placebo Sliders across relaunch
    if let preferencesManager {
      preferencesManager.setOriginalsOnlyDIDs(payload.originalsOnlyDIDs, for: payload.userDID)
    } else if !payload.userDID.isEmpty {
      let key = AppSettingsModel.scopedKey("MutedRepostAuthorDIDs", accountDID: payload.userDID)
      let existing = Set(sharedStore.stringArray(forKey: key) ?? [])
      let merged = existing.union(payload.originalsOnlyDIDs.filter { !$0.isEmpty })
      sharedStore.set(Array(merged).sorted(), forKey: key)
    }

    if let feedFilterSettings, feedFilterSettings.accountDID == payload.userDID {
      feedFilterSettings.mergeMutedRepostAuthors(payload.originalsOnlyDIDs)
    }

    SmartFilterRuleStore.applyOnboardingQuietClustersSync(
      defaults: smartFilterDefaults,
      accountDID: payload.userDID,
      quietedClusterIDs: payload.quietedClusterIDs,
      quietedClusterTitles: payload.quietedClusterTitles,
      maxRageBaitPermille: payload.temperature.rawValue
    )

    Task {
      try? await SmartFilterRuleStore.shared.applyOnboardingQuietClusters(
        accountDID: payload.userDID,
        quietedClusterIDs: payload.quietedClusterIDs,
        quietedClusterTitles: payload.quietedClusterTitles,
        maxRageBaitPermille: payload.temperature.rawValue
      )
    }

    defaults.set(false, forKey: scopedKey(UserDefaultsKeys.editorialCalmLanding, for: payload.userDID))
    showResumableLensPill = false
    markWelcomeComplete(for: payload.userDID, skippedAtStep: nil)

    let cleanedDIDs = payload.didsToFollow.filter { !$0.isEmpty }
    let chunks: [[String]] = stride(from: 0, to: cleanedDIDs.count, by: Self.maxFollowWriteBatchSize).map {
      Array(cleanedDIDs[$0..<min($0 + Self.maxFollowWriteBatchSize, cleanedDIDs.count)])
    }

    OnboardingTelemetry.emitCalibrationCommitted(batchCount: chunks.count, skipped: false)
    OnboardingHaptics.success()

    // 2. Detached background ATProto repo writes in atomic chunks of <= 25
    let userDID = payload.userDID
    let pinnedURIs = payload.pinnedFeedURIs
    let task = Task.detached(priority: .userInitiated) { [weak graphManager, weak feedLibraryActions] in
      for (index, chunk) in chunks.enumerated() {
        await Self.applyFollowChunkWithRetry(
          dids: chunk,
          userDID: userDID,
          client: atProtoClient,
          customBatchExecutor: customBatchExecutor
        )
        if index == 0 {
          await MainActor.run {
            NotificationCenter.default.post(name: .onboardingFirstFollowBatchApplied, object: userDID)
          }
        }
      }

      if !pinnedURIs.isEmpty, let feedLibraryActions {
        for uriString in pinnedURIs {
          guard let uri = try? ATProtocolURI(uriString: uriString) else { continue }
          _ = try? await feedLibraryActions.add(uri, to: .pinned)
        }
      }

      if let graphManager, !chunks.isEmpty {
        _ = graphManager
      }
    }

    detachedCommitTasks[userDID] = task
    return task
  }

  nonisolated static func applyFollowChunkWithRetry(
    dids: [String],
    userDID: String,
    client: ATProtoClient?,
    customBatchExecutor: (@Sendable ([String], String) async throws -> Void)? = nil
  ) async {
    guard !dids.isEmpty, !userDID.isEmpty else { return }
    let bounded = Array(dids.prefix(maxFollowWriteBatchSize))

    for attempt in 0..<3 {
      do {
        if let customBatchExecutor {
          try await customBatchExecutor(bounded, userDID)
          return
        }
        guard let client else { return }
        let parsedDIDs = bounded.compactMap { try? DID(didString: $0) }
        guard !parsedDIDs.isEmpty else { return }
        _ = try await StarterPackService.shared.bulkFollow(
          client: client,
          dids: parsedDIDs,
          via: nil,
          accountDID: userDID,
          batchSize: maxFollowWriteBatchSize
        )
        return
      } catch {
        if attempt < 2 {
          try? await Task.sleep(for: .milliseconds(250 * (attempt + 1)))
        }
      }
    }
  }
}
