import Foundation
import OSLog
import Petrel

// MARK: - Account Scoped Queries, Onboarding Actions & Signup Queue

extension OnboardingManager {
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
    hasCompletedWelcome && hasSeenSettingsTip
  }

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
