import Foundation
import OSLog
import Petrel

// MARK: - Account Scoped Queries, Onboarding Actions, Signup Queue & Welcome Completion

extension OnboardingManager {
  func hasCompletedWelcome(for did: String) -> Bool {
    defaults.bool(forKey: scopedKey(UserDefaultsKeys.hasCompletedWelcome, for: did))
  }

  func setCompletedWelcome(_ completed: Bool, for did: String) {
    defaults.set(completed, forKey: scopedKey(UserDefaultsKeys.hasCompletedWelcome, for: did))
    defaults.removeObject(forKey: scopedKey(UserDefaultsKeys.welcomeInProgress, for: did))
    if accountDID == did || accountDID == nil {
      hasCompletedWelcome = completed
    }
  }

  /// Persist the signed-in first run before the signup queue check can suspend.
  /// Only versioned selections identify a Communities draft from before this marker.
  func beginOrResumeWelcome(for did: String, isSignup: Bool) -> Bool {
    guard accountDID == did, !did.isEmpty, !hasCompletedWelcome(for: did) else { return false }
    let key = scopedKey(UserDefaultsKeys.welcomeInProgress, for: did)
    guard
      isSignup || defaults.bool(forKey: key)
        || (savedStep(for: did) == 2 && savedExplorerSnapshot(for: did)?.catalogVersion?.isEmpty == false)
    else { return false }
    defaults.set(true, forKey: key)
    return true
  }

  func savedStep(for did: String) -> Int {
    defaults.integer(forKey: scopedKey(UserDefaultsKeys.currentStep, for: did))
  }

  func saveStep(_ step: Int, for did: String) {
    defaults.set(step, forKey: scopedKey(UserDefaultsKeys.currentStep, for: did))
  }

  /// Persist Step 1 (`Choose Topics`) selections for `did` before advancing to Step 2.
  func saveExplorerSnapshot(_ snapshot: ExplorerSelectionSnapshot, for did: String) {
    guard !did.isEmpty, let encoded = try? JSONEncoder().encode(snapshot) else { return }
    defaults.set(encoded, forKey: scopedKey(UserDefaultsKeys.explorerSnapshot, for: did))
  }

  /// Load persisted Step 1 (`Choose Topics`) selections for `did`, if any.
  func savedExplorerSnapshot(for did: String) -> ExplorerSelectionSnapshot? {
    guard !did.isEmpty else { return nil }
    guard let data = defaults.data(forKey: scopedKey(UserDefaultsKeys.explorerSnapshot, for: did)) else { return nil }
    return try? JSONDecoder().decode(ExplorerSelectionSnapshot.self, from: data)
  }

  /// Remove persisted Step 1 (`Choose Topics`) selections for `did`.
  func clearExplorerSnapshot(for did: String) {
    guard !did.isEmpty else { return }
    defaults.removeObject(forKey: scopedKey(UserDefaultsKeys.explorerSnapshot, for: did))
  }

  // periphery:ignore - Exercised by AccountLocalDataPurgerPreferenceTests and FeedDiscoveryOnboardingTests.
  /// True when the user asked to replay onboarding on the next launch for `did`.
  func hasPendingWelcomeReplay(for did: String) -> Bool {
    defaults.bool(forKey: scopedKey(UserDefaultsKeys.pendingWelcomeReplay, for: did))
  }

  /// Consumes a queued manual onboarding replay for `did`.
  func consumePendingWelcomeReplay(for did: String) -> Bool {
    let key = scopedKey(UserDefaultsKeys.pendingWelcomeReplay, for: did)
    guard defaults.bool(forKey: key) else { return false }
    defaults.removeObject(forKey: key)
    return true
  }

  // periphery:ignore - FeedDiscoveryOnboardingTests exercises manual welcome onboarding replay.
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

  // periphery:ignore - Exercised by CommunityWelcomeExitTests and WelcomeSetupSafetyTests.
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
}
