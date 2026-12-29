import Foundation
import OSLog
import Petrel
import PetrelCatbird
import SwiftUI

// MARK: - ViewModel Preparation & Navigation

extension WelcomeOnboardingView {
  @MainActor
  func ensureSceneViewModelPrepared() async {
    if let preconfiguredSceneViewModel {
      await preparePreconfiguredSceneViewModel(preconfiguredSceneViewModel)
      return
    }

    let accountDID = appState.userDID
    if sceneViewModel != nil && boundUserDID == accountDID { return }
    sceneViewModel = nil
    didFailToLoadInterests = false

    guard let existingInterests = await loadExistingInterests(for: accountDID) else { return }
    let service = makeIntelligenceService()
    let created = SceneOnboardingViewModel(
      service: service,
      mode: isReplay ? .tuneExistingFeed : .newAccountOnboarding,
      initialInterests: existingInterests
    )

    let (cohort, effectiveFollows) = await detectCohort(using: service)
    guard !Task.isCancelled, appState.userDID == accountDID else { return }
    applyCohort(cohort)
    OnboardingTelemetry.emitSheetPresented(isWarmStart: cohort.isWarmStart)

    await configureNewSceneViewModel(
      created,
      accountDID: accountDID,
      cohort: cohort,
      effectiveFollows: effectiveFollows
    )
  }

  @MainActor
  private func preparePreconfiguredSceneViewModel(_ preconfigured: SceneOnboardingViewModel) async {
    if sceneViewModel == nil {
      if let pendingDetent = pendingPrimerFocusDetent {
        preconfigured.applyPrimerFocusDetent(pendingDetent)
        pendingPrimerFocusDetent = nil
      }
      self.sceneViewModel = preconfigured
    }
    if resumeStep == 2 && !preconfigured.hasPreparedSetup && !preconfigured.isSolvingBundle {
      await preconfigured.solveStartingLineup()
    }
  }

  @MainActor
  private func loadExistingInterests(for accountDID: String) async -> [String]? {
    do {
      let preferences = try await appState.preferencesManager.getPreferences()
      guard !Task.isCancelled, appState.userDID == accountDID else { return nil }
      return preferences.interests
    } catch {
      guard !Task.isCancelled, appState.userDID == accountDID else { return nil }
      didFailToLoadInterests = true
      return nil
    }
  }

  @MainActor
  private func makeIntelligenceService() -> any CatbirdIntelligenceServicing {
    if let injectedService {
      return injectedService
    }
    if let client = appState.atProtoClient,
      !appState.userDID.isEmpty,
      !appState.isAccountSwitchSuspended
    {
      return LiveCatbirdIntelligenceService(appState: appState, client: client)
    }
    return UnavailableCatbirdIntelligenceService()
  }

  @MainActor
  private func detectCohort(
    using service: any CatbirdIntelligenceServicing
  ) async -> (OnboardingCohortBranch, Int) {
    let cameFromStarterPack = StarterPackOnboardingManager.shared.pendingContext != nil
    let seeds = await service.fetchSeedFollowDIDs(limit: 24)
    let effectiveFollows = seeds.count
    if effectiveFollows >= SceneOnboardingViewModel.warmStartFollowThreshold {
      return (.warmStart(existingFollowsCount: effectiveFollows), effectiveFollows)
    }
    return (.coldStart(cameFromStarterPack: cameFromStarterPack || effectiveFollows > 0), effectiveFollows)
  }

  @MainActor
  private func configureNewSceneViewModel(
    _ created: SceneOnboardingViewModel,
    accountDID: String,
    cohort: OnboardingCohortBranch,
    effectiveFollows: Int
  ) async {
    if cohort.isWarmStart {
      await created.prefetchWarmStartIfEligible(userDID: accountDID, followsCount: effectiveFollows)
    } else {
      await created.loadInitialCatalog()
    }
    if let snapshot = appState.onboardingManager.savedExplorerSnapshot(for: accountDID) {
      await created.restoreExplorerSnapshot(snapshot)
    }
    guard !Task.isCancelled, appState.userDID == accountDID else { return }
    if resumeStep == 2 {
      if created.canAdvanceFromExplorer {
        await created.advanceFromExplorerToSetup()
      } else {
        resumeStep = 1
        appState.onboardingManager.saveStep(1, for: accountDID)
      }
    }
    guard !Task.isCancelled, appState.userDID == accountDID else { return }
    if let pendingDetent = pendingPrimerFocusDetent {
      created.applyPrimerFocusDetent(pendingDetent)
      pendingPrimerFocusDetent = nil
    }
    boundUserDID = accountDID
    sceneViewModel = created
  }

  /// Applies the detected cohort to the visible flow state without changing which screen is showing.
  @MainActor
  func applyCohort(_ cohort: OnboardingCohortBranch) {
    switch flowState {
    case .spatialPrimer:
      flowState = .spatialPrimer(cohort: cohort)
    case .profileIdentity:
      flowState = .profileIdentity(cohort: cohort)
    case .lensCalibration:
      flowState = .lensCalibration(cohort: cohort)
    case .offlineFallbackSuggestedAccounts, .completed:
      break
    }
  }

  var toolbarBackCohort: OnboardingCohortBranch? {
    switch flowState {
    case .profileIdentity(let cohort), .lensCalibration(let cohort):
      return cohort
    case .spatialPrimer, .offlineFallbackSuggestedAccounts, .completed:
      return nil
    }
  }

  func shouldPresentProfileIdentity(cohort: OnboardingCohortBranch) -> Bool {
    OnboardingProfileIdentityPolicy.shouldPresent(
      cohort: cohort,
      displayName: resolvedExistingDisplayName,
      description: existingProfileBio
    )
  }

  @MainActor
  func loadExistingProfileIdentityIfNeeded() async {
    let accountDID = appState.userDID
    guard !accountDID.isEmpty else { return }
    if appState.currentUserProfile == nil {
      await appState.refreshCurrentUserProfile()
    }
    guard !Task.isCancelled, appState.userDID == accountDID else { return }
    if let client = appState.atProtoClient,
      let existing = await OnboardingProfileRecordWriter.fetchExistingProfile(
        client: client,
        userDID: accountDID
      )
    {
      guard !Task.isCancelled, appState.userDID == accountDID else { return }
      existingProfileDisplayName = existing.displayName
      existingProfileBio = existing.description
    }
  }

  @MainActor
  func handleToolbarBack(cohort: OnboardingCohortBranch) {
    OnboardingHaptics.selection()
    switch flowState {
    case .profileIdentity:
      Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
        flowState = .spatialPrimer(cohort: cohort)
      }
      resumeStep = OnboardingResumeStep.spatialPrimer.rawValue
      appState.onboardingManager.saveStep(OnboardingResumeStep.spatialPrimer.rawValue, for: appState.userDID)
    case .lensCalibration:
      if visitedProfileIdentity || shouldPresentProfileIdentity(cohort: cohort) {
        Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
          flowState = .profileIdentity(cohort: cohort)
        }
        resumeStep = OnboardingResumeStep.profileIdentity.rawValue
        appState.onboardingManager.saveStep(
          OnboardingResumeStep.profileIdentity.rawValue,
          for: appState.userDID
        )
      } else {
        Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
          flowState = .spatialPrimer(cohort: cohort)
        }
        resumeStep = OnboardingResumeStep.spatialPrimer.rawValue
        appState.onboardingManager.saveStep(OnboardingResumeStep.spatialPrimer.rawValue, for: appState.userDID)
      }
    case .spatialPrimer, .offlineFallbackSuggestedAccounts, .completed:
      break
    }
  }

  @MainActor
  func advanceFromPrimerToCalibration(cohort: OnboardingCohortBranch, focusDetent: Int) {
    if let viewModel = sceneViewModel {
      viewModel.applyPrimerFocusDetent(focusDetent)
      pendingPrimerFocusDetent = nil
    } else {
      pendingPrimerFocusDetent = focusDetent
    }
    if shouldPresentProfileIdentity(cohort: cohort) {
      visitedProfileIdentity = true
      Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
        flowState = .profileIdentity(cohort: cohort)
      }
      resumeStep = OnboardingResumeStep.profileIdentity.rawValue
      appState.onboardingManager.saveStep(
        OnboardingResumeStep.profileIdentity.rawValue,
        for: appState.userDID
      )
      return
    }
    advanceFromProfileIdentityToCalibration(cohort: cohort)
  }

  @MainActor
  func advanceFromProfileIdentityToCalibration(cohort: OnboardingCohortBranch) {
    if sceneViewModel?.shouldFallbackToLegacySuggested == true, !isReplay {
      Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
        flowState = .offlineFallbackSuggestedAccounts
      }
      return
    }
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      flowState = .lensCalibration(cohort: cohort)
    }
    resumeStep = OnboardingResumeStep.lensExplorer.rawValue
    appState.onboardingManager.saveStep(OnboardingResumeStep.lensExplorer.rawValue, for: appState.userDID)
  }

  /// Remembers where the user is in the lens flow so a relaunch resumes there with their selections.
  @MainActor
  func persistLensProgress(beat: SceneOnboardingViewModel.Beat?) {
    guard let beat, boundUserDID == appState.userDID, case .lensCalibration = flowState else { return }
    if beat == .explorer {
      resumeStep = 1
      appState.onboardingManager.saveStep(1, for: appState.userDID)
    } else if let viewModel = sceneViewModel {
      resumeStep = 2
      appState.onboardingManager.saveExplorerSnapshot(viewModel.exportExplorerSnapshot(), for: appState.userDID)
      appState.onboardingManager.saveStep(2, for: appState.userDID)
    }
  }

  func restoreSavedState() {
    let maxStep = OnboardingResumeStep.profileIdentity.rawValue
    if let requested = initialStep ?? appState.onboardingManager.requestedWelcomeStartStep {
      let clamped = min(max(requested, 0), maxStep)
      resumeStep = clamped
      appState.onboardingManager.requestedWelcomeStartStep = nil
    } else {
      let saved = appState.onboardingManager.savedStep(for: appState.userDID)
      if saved > 0 {
        resumeStep = min(saved, maxStep)
        logger.debug("Restored onboarding step \(self.resumeStep) for user: \(self.appState.userDID)")
      }
    }
    if case .spatialPrimer(let cohort) = flowState {
      switch OnboardingResumeStep(rawValue: resumeStep) {
      case .profileIdentity:
        visitedProfileIdentity = true
        flowState = .profileIdentity(cohort: cohort)
      case .lensExplorer, .lensLineup:
        flowState = .lensCalibration(cohort: cohort)
      default:
        break
      }
    }
  }

  @MainActor
  func requestSkipToTimeline() {
    if isReplay {
      finishOnboarding()
    } else if hasUnsavedChanges {
      isShowingUnsavedConfirmation = true
    } else {
      let stepName: String =
        switch flowState {
        case .spatialPrimer: "spatialPrimer"
        case .profileIdentity: "profileIdentity"
        case .lensCalibration: "lensCalibration"
        case .offlineFallbackSuggestedAccounts: "offlineFallback"
        case .completed: "completed"
        }
      skipToTimelineImmediately(step: stepName)
    }
  }

  /// 5-second Zero-Tax Skip: completes onboarding at once. Cold-start accounts are routed to the
  /// Editorial Calm feed with a resumable lens pill.
  @MainActor
  func skipToTimelineImmediately(step: String) {
    OnboardingHaptics.selection()
    if case .spatialPrimer = flowState {
      OnboardingTelemetry.emitPrimerCompleted(skipped: true)
    }
    appState.onboardingManager.skipToTimelineImmediately(
      for: appState.userDID,
      cohort: activeCohort,
      skippedAtStep: step
    )
    closeOnboardingSheet()
  }

  @MainActor
  func commitLens(viewModel: SceneOnboardingViewModel) async {
    _ = await viewModel.commitCalibrationAndDismiss(
      appState: appState,
      onboardingManager: appState.onboardingManager,
      userDID: appState.userDID,
      persistInterests: { interests in
        try await self.appState.preferencesManager.updateInterests(interests)
      },
      onDismiss: { closeOnboardingSheet() }
    )
  }

  func finalizeStarterPackIfNeeded() {
    let manager = StarterPackOnboardingManager.shared
    guard let pendingContext = manager.pendingContext,
      let client = appState.atProtoClient
    else { return }

    if let ownedFlowID = sceneContext.ownedStarterPackFlowID, ownedFlowID != pendingContext.flowID {
      return
    }
    if sceneContext.ownedStarterPackFlowID == nil {
      sceneContext.ownedStarterPackFlowID = pendingContext.flowID
    }
    manager.startCoordinatedFinalization(
      client: client,
      appState: appState,
      context: pendingContext
    )
  }

  func retryStarterPack(_ context: StarterPackPendingContext) {
    guard let client = appState.atProtoClient else { return }
    if sceneContext.ownedStarterPackFlowID == nil {
      sceneContext.ownedStarterPackFlowID = context.flowID
    }
    StarterPackOnboardingManager.shared.startCoordinatedFinalization(
      client: client,
      appState: appState,
      context: context
    )
  }

  func finishOnboarding() {
    logger.info("Completing onboarding flow for: \(self.appState.userDID)")
    appState.onboardingManager.completeWelcomeOnboarding(for: appState.userDID)
    closeOnboardingSheet()
  }

  func closeOnboardingSheet() {
    if let onDismissOverride {
      onDismissOverride()
    } else {
      dismiss()
    }
  }
}
