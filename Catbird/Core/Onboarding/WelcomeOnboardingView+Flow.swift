import Foundation
import OSLog
import Petrel
import PetrelCatbird
import SwiftUI

// MARK: - Community Suggestions, Profile Identity Routing & Skip/Finish

extension WelcomeOnboardingView {
  @MainActor
  func handleLoadKeyChange() async {
    let key = loadKey
    guard !Task.isCancelled else { return }
    if !key.allowed || boundScope != key.scope {
      sceneViewModel?.cancelExplorerRequests()
      sceneViewModel = nil
      awaitingDraftCatalog = false
      isShowingUnsavedConfirmation = false
      confirmedFollowCount = nil
      if !key.allowed || boundScope?.account != key.scope.account {
        isSavingProfileIdentity = false
        existingProfileDisplayName = nil
        existingProfileBio = nil
        loadedProfileIdentityAccount = nil
        visitedProfileIdentity = false
      }
    }
    guard key.allowed, key.scope.canBindSetup(replacing: boundScope) else { return }
    boundScope = key.scope
    if loadedProfileIdentityAccount != key.scope.account {
      await loadExistingProfileIdentityIfNeeded(for: key.scope.account)
      guard !Task.isCancelled, key == loadKey else { return }
    }
    // The primer explains the follow lookup before the first request,
    // including when a first-run draft was saved by an older app.
    guard key.exploring else { return }
    await ensureSceneViewModelPrepared()
  }

  var toolbarBackCohort: OnboardingCohortBranch? {
    switch flowState {
    case .profileIdentity(let cohort), .lensCalibration(let cohort):
      return cohort
    case .spatialPrimer, .completed:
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
  func loadExistingProfileIdentityIfNeeded(for accountDID: String) async {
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
    loadedProfileIdentityAccount = accountDID
  }

  @MainActor
  func handleToolbarBack(cohort: OnboardingCohortBranch) {
    OnboardingHaptics.selection()
    switch flowState {
    case .profileIdentity:
      Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
        flowState = .spatialPrimer(cohort: cohort)
      }
      awaitingDraftCatalog = false
      resumeStep = OnboardingResumeStep.spatialPrimer.rawValue
      if loadKey.allowed { progress.save(step: OnboardingResumeStep.spatialPrimer.rawValue) }
    case .lensCalibration:
      awaitingDraftCatalog = false
      if visitedProfileIdentity || shouldPresentProfileIdentity(cohort: cohort) {
        Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
          flowState = .profileIdentity(cohort: cohort)
        }
        resumeStep = OnboardingResumeStep.profileIdentity.rawValue
        if loadKey.allowed { progress.save(step: OnboardingResumeStep.profileIdentity.rawValue) }
      } else {
        Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
          flowState = .spatialPrimer(cohort: cohort)
        }
        resumeStep = OnboardingResumeStep.spatialPrimer.rawValue
        if loadKey.allowed { progress.save(step: OnboardingResumeStep.spatialPrimer.rawValue) }
      }
    case .spatialPrimer, .completed:
      break
    }
  }

  func suggestionsSource() async -> (any CatbirdIntelligenceServicing, [String]?) {
    if let injectedService {
      return (injectedService, await injectedService.fetchSeedFollowDIDs(limit: 50))
    }
    guard let client = appState.atProtoClient else { return (UnavailableCatbirdIntelligenceService(), nil) }
    let live = LiveCatbirdIntelligenceService(appState: appState, client: client)
    return (live, await live.fetchSeedFollowDIDsIfAvailable(limit: 50))
  }

  func ensureSceneViewModelPrepared() async {
    let key = loadKey
    guard !Task.isCancelled, key.allowed, key.exploring, sceneViewModel == nil else { return }
    if let preconfiguredSceneViewModel {
      sceneViewModel = preconfiguredSceneViewModel
      if resumeStep == 2, preconfiguredSceneViewModel.canAdvanceFromExplorer,
        !preconfiguredSceneViewModel.hasPreparedSetup, !preconfiguredSceneViewModel.isSolvingBundle
      {
        await preconfiguredSceneViewModel.solveStartingLineup()
      }
      return
    }

    let (service, seeds) = await suggestionsSource()
    guard !Task.isCancelled, key == loadKey else { return }
    confirmedFollowCount = seeds?.count
    let created = SceneOnboardingViewModel(
      service: service, mode: isReplay ? .tuneExistingFeed : .newAccountOnboarding)
    await progress.loadExplorer(created, seeds: seeds) { count in
      flowState = .lensCalibration(cohort: .warmStart(existingFollowsCount: count))
    }
    guard !Task.isCancelled, key == loadKey else { return }
    await restoreSelections(in: created, key: key)
    guard !Task.isCancelled, key == loadKey else { return }
    sceneViewModel = created
  }

  func restoreSelections(in model: SceneOnboardingViewModel, key: LoadKey) async {
    await progress.restoreSelections(
      in: model, step: resumeStep,
      ifCurrent: { key == loadKey },
      awaitingCatalog: { awaitingDraftCatalog = true })
  }

  func advanceFromPrimerToCalibration(cohort: OnboardingCohortBranch) {
    guard loadKey.allowed else { return }
    let hasResumableLineupDraft =
      progress.savedStep(requested: initialStep) == OnboardingResumeStep.lensLineup.rawValue
      && progress.snapshot != nil
    if !hasResumableLineupDraft, shouldPresentProfileIdentity(cohort: cohort) {
      visitedProfileIdentity = true
      resumeStep = OnboardingResumeStep.profileIdentity.rawValue
      progress.save(step: OnboardingResumeStep.profileIdentity.rawValue)
      Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
        flowState = .profileIdentity(cohort: cohort)
      }
      return
    }
    advanceFromProfileIdentityToCalibration(cohort: cohort)
  }

  func advanceFromProfileIdentityToCalibration(cohort: OnboardingCohortBranch) {
    guard loadKey.allowed else { return }
    let saved = progress.savedStep(requested: initialStep)
    resumeStep = saved == OnboardingResumeStep.lensLineup.rawValue ? 2 : 1
    if resumeStep == 1 { progress.save(step: 1) }
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      flowState = .lensCalibration(cohort: cohort)
    }
  }

  func persistLensProgress(beat: SceneOnboardingViewModel.Beat?) {
    guard !awaitingDraftCatalog, loadKey.allowed, loadKey.exploring, boundScope == loadKey.scope,
      let beat, let sceneViewModel
    else { return }
    resumeStep = beat == .explorer ? 1 : 2
    progress.save(step: resumeStep, snapshot: beat == .explorer ? nil : sceneViewModel.exportExplorerSnapshot())
  }

  @MainActor
  func requestSkipToTimeline() {
    if isReplay {
      closeOnboardingSheet()
    } else if hasUnsavedChanges {
      isShowingUnsavedConfirmation = true
    } else {
      let stepName: String =
        switch flowState {
        case .spatialPrimer: "spatialPrimer"
        case .profileIdentity: "profileIdentity"
        case .lensCalibration: "lensCalibration"
        case .completed: "completed"
        }
      skipToTimelineImmediately(step: stepName)
    }
  }

  func skipToTimelineImmediately(step: String) {
    guard loadKey.allowed else { return }
    OnboardingHaptics.selection()
    if case .spatialPrimer = flowState {
      OnboardingTelemetry.emitPrimerCompleted(skipped: true)
    }
    progress.skip(
      step: step, follows: confirmedFollowCount,
      hasStarterPack: sceneContext.ownedStarterPackFlowID != nil)
    closeOnboardingSheet()
  }

  func retryStarterPack(_ context: StarterPackPendingContext) {
    guard case .failed(_, _, _, _, let retry) = resolvedStarterPackStatus, context == retry else { return }
    StarterPackOnboardingManager.shared.startCoordinatedFinalization(
      appState: appState, scene: sceneContext, context: context, retry: true)
  }

  func finishOnboarding() {
    guard !isReplay, preconfiguredSceneViewModel == nil, injectedService == nil, loadKey.allowed else {
      closeOnboardingSheet()
      return
    }
    logger.info("Completing onboarding")
    appState.onboardingManager.completeWelcomeOnboarding(for: appState.userDID)
    closeOnboardingSheet()
  }

  func closeOnboardingSheet() {
    hasLeftSetup = true
    if let onDismissOverride {
      onDismissOverride()
    } else {
      dismiss()
    }
  }
}

/// Replay and fixtures have no access to first-run drafts, including after an interactive dismissal.
@MainActor
struct WelcomeSetupProgress {
  private let manager: OnboardingManager?
  private let viewer: String

  init(manager: OnboardingManager, viewer: String, isReplay: Bool) {
    self.manager = isReplay || viewer.isEmpty ? nil : manager
    self.viewer = viewer
  }

  func savedStep(requested: Int?) -> Int {
    guard let manager else { return 0 }
    return min(max(requested ?? manager.savedStep(for: viewer), 0), OnboardingResumeStep.profileIdentity.rawValue)
  }

  var snapshot: OnboardingManager.ExplorerSelectionSnapshot? {
    manager?.savedExplorerSnapshot(for: viewer)
  }

  enum Restoration: Equatable {
    case none
    case awaitingCatalog
    case ready(OnboardingManager.ExplorerSelectionSnapshot)
  }

  /// A failed request has no version to compare. Keep the draft through Retry,
  /// then let the scene model validate its version against the live catalog.
  func restoration(step: Int, catalogVersion: String) -> Restoration {
    guard step == 2, let snapshot else { return .none }
    return catalogVersion.isEmpty ? .awaitingCatalog : .ready(snapshot)
  }

  func loadExplorer(
    _ model: SceneOnboardingViewModel, seeds: [String]?, onWarmStart: (Int) -> Void
  ) async {
    let follows = seeds ?? []
    let warm = follows.count >= SceneOnboardingViewModel.warmStartFollowThreshold
    OnboardingTelemetry.emitSheetPresented(isWarmStart: warm)
    if warm {
      onWarmStart(follows.count)
      await model.prefetchWarmStartIfEligible(userDID: viewer, followsCount: follows.count, seeds: follows)
    } else {
      await model.loadInitialCatalog(using: follows)
    }
  }

  func restoreSelections(
    in model: SceneOnboardingViewModel, step: Int, ifCurrent: () -> Bool, awaitingCatalog: () -> Void
  ) async {
    guard !Task.isCancelled, ifCurrent() else { return }
    switch restoration(step: step, catalogVersion: model.catalogVersion) {
    case .none:
      return
    case .awaitingCatalog:
      awaitingCatalog()
    case .ready(let saved):
      await model.restoreExplorerSnapshot(saved)
      // Skip can clear the draft while an uncached community is loading.
      guard !Task.isCancelled, ifCurrent(), snapshot == saved, model.canAdvanceFromExplorer else { return }
      await model.advanceFromExplorerToSetup()
    }
  }

  func save(step: Int, snapshot: OnboardingManager.ExplorerSelectionSnapshot? = nil) {
    guard let manager else { return }
    if let snapshot {
      manager.saveExplorerSnapshot(snapshot, for: viewer)
    } else {
      manager.clearExplorerSnapshot(for: viewer)
    }
    manager.saveStep(step, for: viewer)
  }

  func skip(step: String, follows: Int?, hasStarterPack: Bool) {
    guard let manager else { return }
    if follows == 0 && !hasStarterPack {
      manager.skipToTimelineImmediately(
        for: viewer, cohort: .coldStart(cameFromStarterPack: false), skippedAtStep: step)
    } else {
      // Unknown and failed lookups must preserve the account's current feed.
      manager.markWelcomeComplete(for: viewer, skippedAtStep: step)
      OnboardingTelemetry.emitCalibrationCommitted(batchCount: 0, skipped: true)
    }
  }
}
