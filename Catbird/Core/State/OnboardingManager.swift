import Foundation
import OSLog
import Petrel
import SwiftUI
import TipKit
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
  
  // Signup Queue Gate (G67)
  var isSignupQueued: Bool = false
  var signupQueueState: SignupQueueState?
  // TipKit instance
  let settingsAccessTip = SettingsAccessTip()
  
  // UserDefaults keys for persistence
  private enum UserDefaultsKeys {
    static let hasCompletedWelcome = "onboarding.hasCompletedWelcome"
    static let hasSeenSettingsTip = "onboarding.hasSeenSettingsTip"
    static let onboardingVersion = "onboarding.version"
    static let currentStep = "onboarding.currentStep"
    static let pendingWelcomeReplay = "onboarding.pendingWelcomeReplay"
    static let explorerSnapshot = "onboarding.explorerSnapshot"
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
}
