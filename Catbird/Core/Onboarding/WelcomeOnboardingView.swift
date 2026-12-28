import Foundation
import OSLog
import Petrel
import PetrelCatbird
import SwiftUI

/// A primer followed by optional community suggestions. Only the explicit
/// review sheet can apply follows and pins from those suggestions.
public struct WelcomeOnboardingView: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dismiss) private var dismiss

  @State private var flowState: OnboardingFlowState = .spatialPrimer(
    cohort: .coldStart(cameFromStarterPack: false)
  )
  @State private var resumeStep = 0
  @State private var awaitingDraftCatalog = false
  @State private var sceneViewModel: SceneOnboardingViewModel?
  @State private var boundScope: CommunityPageScope?
  @State private var confirmedFollowCount: Int?
  @State private var isShowingUnsavedConfirmation = false
  @State private var hasLeftSetup = false

  private struct LoadKey: Equatable {
    let scope: CommunityPageScope
    var viewer: String { scope.account }
    let allowed: Bool
    let exploring: Bool
  }

  private var loadKey: LoadKey {
    let exploring: Bool
    if case .lensCalibration = flowState { exploring = true } else { exploring = false }
    return LoadKey(
      scope: CommunityPageScope(appState),
      allowed: !hasLeftSetup && !sceneContext.isInvalidated && sceneContext.accountDID == appState.userDID
        && !appState.userDID.isEmpty && !appState.isAccountSwitchSuspended && !appState.isTransitioningAccounts
        && appState.ageAccess.allows(.generalContent) && !appState.onboardingManager.isSignupQueued,
      exploring: exploring
    )
  }

  private var progress: WelcomeSetupProgress {
    WelcomeSetupProgress(
      manager: appState.onboardingManager, viewer: appState.userDID,
      isReplay: isReplay || preconfiguredSceneViewModel != nil || injectedService != nil)
  }

  private let isReplay: Bool
  private let initialStep: Int?
  private let injectedService: (any CatbirdIntelligenceServicing)?
  private let preconfiguredSceneViewModel: SceneOnboardingViewModel?
  private let onDismissOverride: (() -> Void)?
  private let logger = Logger(subsystem: "blue.catbird", category: "WelcomeOnboarding")

  public init(
    isReplay: Bool = false,
    initialStep: Int? = nil,
    service: (any CatbirdIntelligenceServicing)? = nil,
    preconfiguredSceneViewModel: SceneOnboardingViewModel? = nil,
    onDismissOverride: (() -> Void)? = nil
  ) {
    self.isReplay = isReplay
    self.initialStep = initialStep
    self.injectedService = service
    self.preconfiguredSceneViewModel = preconfiguredSceneViewModel
    self.onDismissOverride = onDismissOverride
    if let initialStep, preconfiguredSceneViewModel != nil {
      let clamped = min(max(initialStep, 0), 2)
      _resumeStep = State(initialValue: clamped)
      let cohort = preconfiguredSceneViewModel?.cohortBranch ?? .coldStart(cameFromStarterPack: false)
      _flowState = State(initialValue: clamped >= 1 ? .lensCalibration(cohort: cohort) : .spatialPrimer(cohort: cohort))
    }
  }

  private var hasUnsavedChanges: Bool {
    guard case .lensCalibration = flowState else { return false }
    return sceneViewModel?.hasUnsavedCalibrationChanges ?? false
  }

  public var body: some View {
    if appState.onboardingManager.isSignupQueued {
      SignupQueuedView(
        initialPlaceInQueue: appState.onboardingManager.signupQueueState?.placeInQueue,
        initialEstimatedTimeMs: appState.onboardingManager.signupQueueState?.estimatedTimeMs,
        onActivated: {
          appState.onboardingManager.isSignupQueued = false
        },
        onSignOut: {
          Task { @MainActor in
            let did = appState.userDID
            appState.onboardingManager.isSignupQueued = false
            appState.onboardingManager.signupQueueState = nil
            appState.onboardingManager.showWelcomeSheet = false
            closeOnboardingSheet()
            try? await AppStateManager.shared.authentication.removeAccount(did: did, erasingChats: true)
          }
        }
      )
    } else {
      NavigationStack {
        VStack(spacing: 0) {
          starterPackNoticeSection

          activeStepContent
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .catbirdAnimation(Motion.enter, value: resolvedStarterPackStatus)
        .catbirdAnimation(Motion.enter, value: flowState)
        .background(catbirdTheme.surface(.canvas))
        .modifier(WelcomeInlineToolbarTitleModifier())
        .toolbar {
          if case .lensCalibration(let cohort) = flowState {
            ToolbarItem(placement: .cancellationAction) {
              Button("Back", systemImage: "chevron.backward") {
                OnboardingHaptics.selection()
                Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
                  flowState = .spatialPrimer(cohort: cohort)
                }
                awaitingDraftCatalog = false
                resumeStep = 0
                if loadKey.allowed { progress.save(step: 0) }
              }
              .accessibilityIdentifier("onboarding.nav.back")
            }
          }
          if isReplay {
            ToolbarItem(placement: .confirmationAction) {
              Button("Close", systemImage: "xmark") {
                closeOnboardingSheet()
              }
              .accessibilityIdentifier("onboarding.replay.close")
            }
          } else {
            ToolbarItem(placement: .confirmationAction) {
              Button {
                requestSkipToTimeline()
              } label: {
                Text("Skip to Timeline")
                  .appFont(AppTextRole.subheadline.weight(.semibold))
                  .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
                  .contentShape(Rectangle())
              }
              .accessibilityIdentifier("onboarding.skipToTimeline")
            }
          }
        }
        .confirmationDialog(
          "Leave community setup?",
          isPresented: $isShowingUnsavedConfirmation,
          titleVisibility: .visible
        ) {
          Button("Skip to Timeline", role: .destructive) {
            skipToTimelineImmediately(step: "lensCalibrationDiscarded")
          }
          Button("Keep Choosing", role: .cancel) {}
        }
        .task(id: loadKey) {
          let key = loadKey
          guard !Task.isCancelled else { return }
          if !key.allowed || boundScope != key.scope {
            sceneViewModel?.cancelExplorerRequests()
            sceneViewModel = nil
            awaitingDraftCatalog = false
            isShowingUnsavedConfirmation = false
            confirmedFollowCount = nil
          }
          guard key.allowed, key.scope.canBindSetup(replacing: boundScope) else { return }
          boundScope = key.scope
          // The primer explains the follow lookup before the first request,
          // including when a first-run draft was saved by an older app.
          guard key.exploring else { return }
          await ensureSceneViewModelPrepared()
        }
        .task(id: sceneViewModel?.catalogVersion) {
          let key = loadKey
          guard awaitingDraftCatalog, key.allowed, key.exploring, boundScope == key.scope,
            let sceneViewModel, !sceneViewModel.catalogVersion.isEmpty
          else { return }
          await restoreSelections(in: sceneViewModel, key: key)
          guard !Task.isCancelled, key == loadKey else { return }
          awaitingDraftCatalog = false
          persistLensProgress(beat: sceneViewModel.currentBeat)
        }
        .onChange(of: sceneViewModel?.currentBeat) { _, beat in
          persistLensProgress(beat: beat)
        }
      }
      .modifier(WelcomeSheetFrameModifier())
      .interactiveDismissDisabled(!isReplay)
    }
  }

  // MARK: - Step Router

  @ViewBuilder
  private var activeStepContent: some View {
    switch flowState {
    case .spatialPrimer(let cohort):
      OnboardingSpatialPrimerView(cohort: cohort) {
        advanceFromPrimerToCalibration(cohort: cohort)
      }
      .transition(.opacity)

    case .lensCalibration:
      PlatformAgeProtectedContent(operation: .generalContent) {
        lensCalibrationStepView
      }
      .transition(.opacity)

    case .completed:
      Color.clear
        .onAppear { finishOnboarding() }
    }
  }

  @ViewBuilder
  private var lensCalibrationStepView: some View {
    if let model = sceneViewModel, boundScope == loadKey.scope, loadKey.allowed,
      !awaitingDraftCatalog || model.catalogVersion.isEmpty
    {
      SceneIntelligenceOnboardingView(
        mode: isReplay ? .tuneExistingFeed : .newAccountOnboarding,
        preconfiguredViewModel: model,
        onComplete: { finishOnboarding() },
        onSkip: {
          if isReplay {
            closeOnboardingSheet()
          } else {
            skipToTimelineImmediately(step: "lensCalibration")
          }
        }
      )
      .id(ObjectIdentifier(model))
    } else {
      loadingSceneStepPlaceholder
    }
  }

  private var loadingSceneStepPlaceholder: some View {
    VStack(spacing: Space.md) {
      BirdSpinner(mood: .thinking)
      Text("Loading communities…")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(catbirdTheme.text(.secondary))
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var resolvedStarterPackStatus: StarterPackJoinStatus {
    guard !isReplay, preconfiguredSceneViewModel == nil, injectedService == nil, loadKey.allowed else { return .idle }
    let status = StarterPackOnboardingManager.shared.status
    return status.matches(flowID: sceneContext.ownedStarterPackFlowID, accountDID: appState.userDID)
      ? status : .idle
  }

  @ViewBuilder
  private var starterPackNoticeSection: some View {
    switch resolvedStarterPackStatus {
    case .idle:
      EmptyView()
    case .finalizing(_, _, let packTitle):
      CatbirdNotice(
        tone: .info,
        title: Text(packTitle),
        message: Text("Joining your starter pack in the background…")
      )
      .padding(.horizontal, Space.screenMargin)
      .padding(.bottom, Space.sm)
      .catbirdTransition(.opacity.combined(with: .move(edge: .top)))
      .accessibilityIdentifier("onboarding.starterPack.status")
    case .succeeded(_, _, let packTitle, let result):
      CatbirdNotice(
        tone: .success,
        title: Text(packTitle),
        message: Text(
          "Joined starter pack · Followed \(result.followedCount) accounts, pinned \(result.pinnedFeedsCount) feeds.",
          comment: "Starter pack completion banner inside onboarding."
        )
      )
      .padding(.horizontal, Space.screenMargin)
      .padding(.bottom, Space.sm)
      .catbirdTransition(.opacity.combined(with: .move(edge: .top)))
      .accessibilityIdentifier("onboarding.starterPack.status")
    case .failed(_, _, let packTitle, let message, let retryContext):
      CatbirdNotice(
        tone: .warning,
        title: Text(packTitle),
        message: Text(message),
        actionTitle: Text("Try Again"),
        action: { retryStarterPack(retryContext) }
      )
      .padding(.horizontal, Space.screenMargin)
      .padding(.bottom, Space.sm)
      .catbirdTransition(.opacity.combined(with: .move(edge: .top)))
      .accessibilityIdentifier("onboarding.starterPack.status")
    }
  }

  // MARK: - Community suggestions

  private func suggestionsSource() async -> (any CatbirdIntelligenceServicing, [String]?) {
    if let injectedService {
      return (injectedService, await injectedService.fetchSeedFollowDIDs(limit: 50))
    }
    guard let client = appState.atProtoClient else { return (UnavailableCatbirdIntelligenceService(), nil) }
    let live = LiveCatbirdIntelligenceService(appState: appState, client: client)
    return (live, await live.fetchSeedFollowDIDsIfAvailable(limit: 50))
  }

  private func ensureSceneViewModelPrepared() async {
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

  private func restoreSelections(in model: SceneOnboardingViewModel, key: LoadKey) async {
    await progress.restoreSelections(
      in: model, step: resumeStep,
      ifCurrent: { key == loadKey },
      awaitingCatalog: { awaitingDraftCatalog = true })
  }

  private func advanceFromPrimerToCalibration(cohort: OnboardingCohortBranch) {
    guard loadKey.allowed else { return }
    resumeStep = max(1, progress.savedStep(requested: initialStep))
    if resumeStep == 1 { progress.save(step: 1) }
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      flowState = .lensCalibration(cohort: cohort)
    }
  }

  private func persistLensProgress(beat: SceneOnboardingViewModel.Beat?) {
    guard !awaitingDraftCatalog, loadKey.allowed, loadKey.exploring, boundScope == loadKey.scope,
      let beat, let sceneViewModel
    else { return }
    resumeStep = beat == .explorer ? 1 : 2
    progress.save(step: resumeStep, snapshot: beat == .explorer ? nil : sceneViewModel.exportExplorerSnapshot())
  }

  // MARK: - Skip and finish

  @MainActor
  private func requestSkipToTimeline() {
    if isReplay {
      closeOnboardingSheet()
    } else if hasUnsavedChanges {
      isShowingUnsavedConfirmation = true
    } else {
      let stepName: String =
        switch flowState {
        case .spatialPrimer: "spatialPrimer"
        case .lensCalibration: "lensCalibration"
        case .completed: "completed"
        }
      skipToTimelineImmediately(step: stepName)
    }
  }

  private func skipToTimelineImmediately(step: String) {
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

  private func retryStarterPack(_ context: StarterPackPendingContext) {
    guard case .failed(_, _, _, _, let retry) = resolvedStarterPackStatus, context == retry else { return }
    StarterPackOnboardingManager.shared.startCoordinatedFinalization(
      appState: appState, scene: sceneContext, context: context, retry: true)
  }

  private func finishOnboarding() {
    guard !isReplay, preconfiguredSceneViewModel == nil, injectedService == nil, loadKey.allowed else {
      closeOnboardingSheet()
      return
    }
    logger.info("Completing onboarding")
    appState.onboardingManager.completeWelcomeOnboarding(for: appState.userDID)
    closeOnboardingSheet()
  }

  private func closeOnboardingSheet() {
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
    return min(max(requested ?? manager.savedStep(for: viewer), 0), 2)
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

/// Gives the macOS sheet a usable size; a no-op elsewhere.
private struct WelcomeSheetFrameModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(macOS)
      content.frame(minWidth: 680, idealWidth: 740, minHeight: 560, idealHeight: 600)
    #else
      content
    #endif
  }
}

private struct WelcomeInlineToolbarTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.toolbarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
