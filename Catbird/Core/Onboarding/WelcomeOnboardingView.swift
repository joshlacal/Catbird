import Foundation
import OSLog
import Petrel
import PetrelCatbird
import SwiftUI

/// Two-pillar Welcome Onboarding flow:
/// - Pillar 1: `OnboardingSpatialPrimerView` ("The Perch": one handle, two rooms, your own lens) with an
///   inline optional avatar picker.
/// - Pillar 2: `SceneIntelligenceOnboardingView` (Choose Topics, then the unified on-device lens surface
///   in `UnifiedFocusPreviewBeatView`).
///
/// Every screen carries the 5-second Zero-Tax Skip: cold-start skippers land on the moderated Editorial Calm
/// feed with a resumable "Tune your lens" pill, warm-start accounts go straight to their timeline.
public struct WelcomeOnboardingView: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dismiss) private var dismiss

  @State private var flowState: OnboardingFlowState = .spatialPrimer(
    cohort: .coldStart(cameFromStarterPack: false)
  )
  /// Persisted resume position: 0 = primer, 1 = Choose Topics, 2 = lens surface (lineup).
  @State private var resumeStep: Int = 0
  @State private var sceneViewModel: SceneOnboardingViewModel?
  @State private var boundUserDID: String?
  @State private var didFailToLoadInterests = false
  @State private var isShowingUnsavedConfirmation = false
  @State private var pendingPrimerFocusDetent: Int?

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
    if let initialStep {
      let clamped = min(max(initialStep, 0), 2)
      _resumeStep = State(initialValue: clamped)
      let cohort = preconfiguredSceneViewModel?.cohortBranch ?? .coldStart(cameFromStarterPack: false)
      _flowState = State(initialValue: clamped >= 1 ? .lensCalibration(cohort: cohort) : .spatialPrimer(cohort: cohort))
    }
  }

  private var activeCohort: OnboardingCohortBranch {
    switch flowState {
    case .spatialPrimer(let cohort), .lensCalibration(let cohort):
      return cohort
    case .offlineFallbackSuggestedAccounts, .completed:
      return sceneViewModel?.cohortBranch
        ?? .coldStart(cameFromStarterPack: StarterPackOnboardingManager.shared.pendingContext != nil)
    }
  }

  private var hasUnsavedChanges: Bool {
    guard case .lensCalibration = flowState else { return false }
    return sceneViewModel?.hasUnsavedCalibrationChanges ?? false
  }

  private var isBusy: Bool {
    sceneViewModel?.isCommitting == true
  }

  public var body: some View {
    if appState.onboardingManager.isSignupQueued {
      SignupQueuedView(
        initialPlaceInQueue: appState.onboardingManager.signupQueueState?.placeInQueue,
        initialEstimatedTimeMs: appState.onboardingManager.signupQueueState?.estimatedTimeMs,
        onActivated: {
          appState.onboardingManager.isSignupQueued = false
          restoreSavedState()
        },
        onSignOut: {
          Task { @MainActor in
            let did = appState.userDID
            appState.onboardingManager.cancelAllDetachedCommitTasks()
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
        .catbirdAnimation(Motion.enter, value: starterPackBannerAnimationValue)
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
                resumeStep = 0
                appState.onboardingManager.saveStep(0, for: appState.userDID)
              }
              .disabled(isBusy)
              .accessibilityIdentifier("onboarding.nav.back")
            }
          }
          if isReplay {
            ToolbarItem(placement: .confirmationAction) {
              Button("Close", systemImage: "xmark") {
                finishOnboarding()
              }
              .disabled(isBusy)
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
              .disabled(isBusy)
              .accessibilityIdentifier("onboarding.skipToTimeline")
            }
          }
        }
        .confirmationDialog(
          "Save your tuned lens to Timeline, or skip for now?",
          isPresented: $isShowingUnsavedConfirmation,
          titleVisibility: .visible
        ) {
          Button("Apply & Open Timeline") {
            if let vm = sceneViewModel {
              Task { await commitLens(vm: vm) }
            } else {
              finishOnboarding()
            }
          }
          Button("Skip Without Saving", role: .destructive) {
            skipToTimelineImmediately(step: "lensCalibrationDiscarded")
          }
          Button("Keep Tuning", role: .cancel) {}
        }
        .task(id: appState.userDID) {
          if let client = appState.atProtoClient, preconfiguredSceneViewModel == nil, injectedService == nil {
            _ = try? await appState.onboardingManager.checkSignupQueue(client: client)
          }
          restoreSavedState()
          await ensureSceneViewModelPrepared()
          finalizeStarterPackIfNeeded()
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
      OnboardingSpatialPrimerView(
        cohort: cohort,
        onContinueToCalibration: { focusDetent in
          advanceFromPrimerToCalibration(cohort: cohort, focusDetent: focusDetent)
        },
        onSkipToTimeline: { skipToTimelineImmediately(step: "spatialPrimer") }
      )
      .transition(.opacity)

    case .lensCalibration:
      lensCalibrationStepView
        .transition(.opacity)

    case .offlineFallbackSuggestedAccounts:
      suggestedAccountsFallback(interests: sceneViewModel?.interestsToPersist ?? [])
        .transition(.opacity)

    case .completed:
      Color.clear
        .onAppear { finishOnboarding() }
    }
  }

  @ViewBuilder
  private var lensCalibrationStepView: some View {
    if let vm = sceneViewModel {
      if vm.shouldFallbackToLegacySuggested, !isReplay {
        suggestedAccountsFallback(interests: vm.interestsToPersist)
      } else {
        SceneIntelligenceOnboardingView(
          mode: isReplay ? .tuneExistingFeed : .newAccountOnboarding,
          preconfiguredViewModel: vm,
          onComplete: { finishOnboarding() },
          onSkip: {
            if isReplay {
              finishOnboarding()
            } else {
              skipToTimelineImmediately(step: "lensCalibration")
            }
          }
        )
      }
    } else {
      loadingSceneStepPlaceholder
    }
  }

  private func suggestedAccountsFallback(interests: [String]) -> some View {
    OnboardingSuggestedAccountsStep(
      selectedInterests: interests,
      onContinue: { finishOnboarding() },
      onSkip: { skipToTimelineImmediately(step: "offlineFallback") }
    )
  }

  @ViewBuilder
  private var loadingSceneStepPlaceholder: some View {
    if didFailToLoadInterests {
      CatbirdNotice(
        tone: .warning,
        message: Text("Couldn’t load your saved interests."),
        actionTitle: Text("Try Again"),
        action: { Task { await ensureSceneViewModelPrepared() } }
      )
      .padding(Space.screenMargin)
    } else {
      VStack(spacing: Space.md) {
        BirdSpinner(mood: .thinking)
        Text("Focusing your lens…")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.text(.secondary))
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private var resolvedStarterPackStatus: StarterPackJoinStatus {
    let manager = StarterPackOnboardingManager.shared
    let ownedFlowID = sceneContext.ownedStarterPackFlowID
    if manager.status != .idle,
       manager.status.accountDID == appState.userDID,
       (ownedFlowID == nil || manager.status.flowID == ownedFlowID) {
      return manager.status
    }
    if let pending = manager.pendingContext,
       (ownedFlowID == nil || pending.flowID == ownedFlowID) {
      return .finalizing(
        flowID: pending.flowID,
        accountDID: appState.userDID,
        packTitle: pending.displayTitle
      )
    }
    return .idle
  }

  private var starterPackBannerAnimationValue: StarterPackJoinStatus {
    resolvedStarterPackStatus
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
      .transition(.opacity.combined(with: .move(edge: .top)))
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
      .transition(.opacity.combined(with: .move(edge: .top)))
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
      .transition(.opacity.combined(with: .move(edge: .top)))
      .accessibilityIdentifier("onboarding.starterPack.status")
    }
  }

  // MARK: - ViewModel Preparation (warm-start prefetch, snapshot restore)

  @MainActor
  private func ensureSceneViewModelPrepared() async {
    if let preconfiguredSceneViewModel {
      if sceneViewModel == nil {
        if let pendingDetent = pendingPrimerFocusDetent {
          preconfiguredSceneViewModel.applyPrimerFocusDetent(pendingDetent)
          pendingPrimerFocusDetent = nil
        }
        self.sceneViewModel = preconfiguredSceneViewModel
      }
      if resumeStep == 2 && !preconfiguredSceneViewModel.hasPreparedSetup && !preconfiguredSceneViewModel.isSolvingBundle {
        await preconfiguredSceneViewModel.solveStartingLineup()
      }
      return
    }

    let accountDID = appState.userDID
    if sceneViewModel != nil && boundUserDID == accountDID { return }
    sceneViewModel = nil
    didFailToLoadInterests = false

    let existingInterests: [String]
    do {
      let preferences = try await appState.preferencesManager.getPreferences()
      existingInterests = preferences.interests
    } catch {
      guard !Task.isCancelled, appState.userDID == accountDID else { return }
      didFailToLoadInterests = true
      return
    }
    guard !Task.isCancelled, appState.userDID == accountDID else { return }

    let svc: any CatbirdIntelligenceServicing
    if let injectedService {
      svc = injectedService
    } else if let client = appState.atProtoClient,
              !appState.userDID.isEmpty,
              !appState.isAccountSwitchSuspended {
      svc = LiveCatbirdIntelligenceService(appState: appState, client: client)
    } else {
      svc = UnavailableCatbirdIntelligenceService()
    }

    let created = SceneOnboardingViewModel(
      service: svc,
      mode: isReplay ? .tuneExistingFeed : .newAccountOnboarding,
      initialInterests: existingInterests
    )

    // Existing-follow count decides the cohort (no MLS or Labyrinth involvement).
    let cameFromStarterPack = StarterPackOnboardingManager.shared.pendingContext != nil
    let seeds = await svc.fetchSeedFollowDIDs(limit: 24)
    let effectiveFollows = seeds.count
    let cohort: OnboardingCohortBranch
    if effectiveFollows >= SceneOnboardingViewModel.warmStartFollowThreshold {
      cohort = .warmStart(existingFollowsCount: effectiveFollows)
    } else {
      cohort = .coldStart(cameFromStarterPack: cameFromStarterPack || effectiveFollows > 0)
    }
    guard !Task.isCancelled, appState.userDID == accountDID else { return }
    applyCohort(cohort)
    OnboardingTelemetry.emitSheetPresented(isWarmStart: cohort.isWarmStart)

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
  private func applyCohort(_ cohort: OnboardingCohortBranch) {
    switch flowState {
    case .spatialPrimer:
      flowState = .spatialPrimer(cohort: cohort)
    case .lensCalibration:
      flowState = .lensCalibration(cohort: cohort)
    case .offlineFallbackSuggestedAccounts, .completed:
      break
    }
  }

  // MARK: - Navigation

  @MainActor
  private func advanceFromPrimerToCalibration(cohort: OnboardingCohortBranch, focusDetent: Int) {
    if let vm = sceneViewModel {
      vm.applyPrimerFocusDetent(focusDetent)
      pendingPrimerFocusDetent = nil
    } else {
      pendingPrimerFocusDetent = focusDetent
    }
    if sceneViewModel?.shouldFallbackToLegacySuggested == true, !isReplay {
      Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
        flowState = .offlineFallbackSuggestedAccounts
      }
      return
    }
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      flowState = .lensCalibration(cohort: cohort)
    }
    resumeStep = max(resumeStep, 1)
    appState.onboardingManager.saveStep(1, for: appState.userDID)
  }

  /// Remembers where the user is in the lens flow so a relaunch resumes there with their selections.
  @MainActor
  private func persistLensProgress(beat: SceneOnboardingViewModel.Beat?) {
    guard let beat, boundUserDID == appState.userDID, case .lensCalibration = flowState else { return }
    if beat == .explorer {
      resumeStep = 1
      appState.onboardingManager.saveStep(1, for: appState.userDID)
    } else if let vm = sceneViewModel {
      resumeStep = 2
      appState.onboardingManager.saveExplorerSnapshot(vm.exportExplorerSnapshot(), for: appState.userDID)
      appState.onboardingManager.saveStep(2, for: appState.userDID)
    }
  }

  private func restoreSavedState() {
    if let requested = initialStep ?? appState.onboardingManager.requestedWelcomeStartStep {
      let clamped = min(max(requested, 0), 2)
      resumeStep = clamped
      appState.onboardingManager.requestedWelcomeStartStep = nil
    } else {
      let saved = appState.onboardingManager.savedStep(for: appState.userDID)
      if saved > 0 {
        resumeStep = min(saved, 2)
        logger.debug("Restored onboarding step \(self.resumeStep) for user: \(self.appState.userDID)")
      }
    }
    if resumeStep >= 1, case .spatialPrimer(let cohort) = flowState {
      flowState = .lensCalibration(cohort: cohort)
    }
  }

  // MARK: - Skip, Commit & Finish

  @MainActor
  private func requestSkipToTimeline() {
    if isReplay {
      finishOnboarding()
    } else if hasUnsavedChanges {
      isShowingUnsavedConfirmation = true
    } else {
      let stepName: String = switch flowState {
      case .spatialPrimer: "spatialPrimer"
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
  private func skipToTimelineImmediately(step: String) {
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
  private func commitLens(vm: SceneOnboardingViewModel) async {
    _ = await vm.commitCalibrationAndDismiss(
      appState: appState,
      onboardingManager: appState.onboardingManager,
      userDID: appState.userDID,
      persistInterests: { interests in
        try await self.appState.preferencesManager.updateInterests(interests)
      },
      onDismiss: { closeOnboardingSheet() }
    )
  }

  private func finalizeStarterPackIfNeeded() {
    let manager = StarterPackOnboardingManager.shared
    guard let pendingContext = manager.pendingContext,
          let client = appState.atProtoClient else { return }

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

  private func retryStarterPack(_ context: StarterPackPendingContext) {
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

  private func finishOnboarding() {
    logger.info("Completing onboarding flow for: \(self.appState.userDID)")
    appState.onboardingManager.completeWelcomeOnboarding(for: appState.userDID)
    closeOnboardingSheet()
  }

  private func closeOnboardingSheet() {
    if let onDismissOverride {
      onDismissOverride()
    } else {
      dismiss()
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

/// Shared sheet presenter for `ScenePeekSheet` and the optional `Feed Pace & Filters` sheet.
struct WelcomeOnboardingSheetsModifier: ViewModifier {
  let viewModel: SceneOnboardingViewModel?

  func body(content: Content) -> some View {
    content
      .sheet(
        item: Binding(
          get: { viewModel?.activePeek },
          set: { next in
            if next == nil {
              viewModel?.closePeek()
            }
          }
        )
      ) { peek in
        if let vm = viewModel {
          ScenePeekSheet(
            state: peek,
            selectionWeight: vm.selectionWeight(for: peek.community.communityId),
            memberSections: vm.peekMemberSections,
            lineupHeading: { count in vm.peekLineupHeading(count: count) },
            profilesByDID: vm.sceneProfiles.profilesByDID,
            isAccountSelected: { did in vm.isAccountSelected(did) },
            onTogglePick: { vm.toggleCommunity(peek.community) },
            onToggleBoost: { vm.toggleHeartBoost(for: peek.community) },
            onTogglePinAuthor: { did in vm.togglePinAuthor(did: did) },
            onOpenNeighbor: { neighbor in
              Task { await vm.openPeek(for: neighbor) }
            },
            onMemberAppear: { did in vm.requestPeekProfiles(aroundMember: did) },
            onClose: { vm.closePeek() }
          )
          .catbirdSheetChrome(detents: [.medium, .large])
        }
      }
      .sheet(
        isPresented: Binding(
          get: { viewModel?.isShowingTasteTuneSheet ?? false },
          set: { presented in
            if !presented, let vm = viewModel, vm.isShowingTasteTuneSheet {
              vm.cancelOptionalTasteTuneSheet()
            }
          }
        )
      ) {
        if let vm = viewModel {
          NavigationStack {
            TasteCalibrationBeatView(
              viewModel: vm,
              isPresentedAsOptionalSheet: true,
              onDoneSheet: {
                Task { await vm.closeOptionalTasteTuneSheetAndRefresh() }
              }
            )
            .navigationTitle(Text("Feed Pace & Filters", comment: "Modal sheet title for optional feed pace and repost filters."))
            .modifier(WelcomeInlineToolbarTitleModifier())
            .catbirdSheetToolbar(
              cancelTitle: "Cancel",
              onCancel: {
                vm.cancelOptionalTasteTuneSheet()
              },
              confirmTitle: "Apply",
              onConfirm: {
                Task { await vm.closeOptionalTasteTuneSheetAndRefresh() }
              }
            )
          }
          .catbirdSheetChrome(detents: [.medium, .large])
        }
      }
  }
}
