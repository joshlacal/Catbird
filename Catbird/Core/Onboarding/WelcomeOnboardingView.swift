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
  @Environment(SceneNavigationContext.self) var sceneContext
  @Environment(AppState.self) var appState
  @Environment(\.catbirdTheme) var catbirdTheme
  @Environment(\.accessibilityReduceMotion) var reduceMotion
  @Environment(\.dismiss) var dismiss

  @State var flowState: OnboardingFlowState = .spatialPrimer(
    cohort: .coldStart(cameFromStarterPack: false)
  )
  /// Persisted resume position: 0 = primer, 1 = Choose Topics, 2 = lens surface (lineup), 3 = profile identity.
  @State var resumeStep: Int = 0
  @State var sceneViewModel: SceneOnboardingViewModel?
  @State var boundUserDID: String?
  @State var didFailToLoadInterests = false
  @State var isShowingUnsavedConfirmation = false
  @State var pendingPrimerFocusDetent: Int?
  @State var existingProfileDisplayName: String?
  @State var existingProfileBio: String?
  @State var visitedProfileIdentity = false
  @State var isSavingProfileIdentity = false

  let isReplay: Bool
  let initialStep: Int?
  let injectedService: (any CatbirdIntelligenceServicing)?
  let preconfiguredSceneViewModel: SceneOnboardingViewModel?
  let onDismissOverride: (() -> Void)?
  let logger = Logger(subsystem: "blue.catbird", category: "WelcomeOnboarding")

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
      let clamped = min(max(initialStep, 0), OnboardingResumeStep.profileIdentity.rawValue)
      _resumeStep = State(initialValue: clamped)
      let cohort = preconfiguredSceneViewModel?.cohortBranch ?? .coldStart(cameFromStarterPack: false)
      let resolvedState: OnboardingFlowState =
        switch OnboardingResumeStep(rawValue: clamped) {
        case .profileIdentity: .profileIdentity(cohort: cohort)
        case .lensExplorer, .lensLineup: .lensCalibration(cohort: cohort)
        default: .spatialPrimer(cohort: cohort)
        }
      _flowState = State(initialValue: resolvedState)
    }
  }

  var activeCohort: OnboardingCohortBranch {
    switch flowState {
    case .spatialPrimer(let cohort), .profileIdentity(let cohort), .lensCalibration(let cohort):
      return cohort
    case .offlineFallbackSuggestedAccounts, .completed:
      return sceneViewModel?.cohortBranch
        ?? .coldStart(cameFromStarterPack: StarterPackOnboardingManager.shared.pendingContext != nil)
    }
  }

  var hasUnsavedChanges: Bool {
    guard case .lensCalibration = flowState else { return false }
    return sceneViewModel?.hasUnsavedCalibrationChanges ?? false
  }

  private var isBusy: Bool {
    sceneViewModel?.isCommitting == true || isSavingProfileIdentity
  }

  var resolvedExistingDisplayName: String? {
    existingProfileDisplayName ?? appState.currentUserProfile?.displayName
  }

  private var showsProfileIdentityTitle: Bool {
    if case .profileIdentity = flowState { return true }
    return false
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
        .navigationTitle(showsProfileIdentityTitle ? "Catbird" : "")
        .modifier(WelcomeInlineToolbarTitleModifier())
        .toolbar {
          if let backCohort = toolbarBackCohort {
            ToolbarItem(placement: .cancellationAction) {
              Button("Back", systemImage: "chevron.backward") {
                handleToolbarBack(cohort: backCohort)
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
            if let viewModel = sceneViewModel {
              Task { await commitLens(viewModel: viewModel) }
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
          if boundUserDID != appState.userDID {
            isSavingProfileIdentity = false
            existingProfileDisplayName = nil
            existingProfileBio = nil
            visitedProfileIdentity = false
          }
          if let client = appState.atProtoClient, preconfiguredSceneViewModel == nil, injectedService == nil {
            _ = try? await appState.onboardingManager.checkSignupQueue(client: client)
          }
          restoreSavedState()
          await loadExistingProfileIdentityIfNeeded()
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
}

// MARK: - Step Router & Starter Pack Banner

extension WelcomeOnboardingView {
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

    case .profileIdentity(let cohort):
      OnboardingProfileIdentityView(
        accountDID: appState.userDID,
        initialDisplayName: resolvedExistingDisplayName,
        initialBio: existingProfileBio,
        onSavingStateChanged: { saving in
          isSavingProfileIdentity = saving
        },
        onContinue: { savedPatch in
          isSavingProfileIdentity = false
          if let savedName = savedPatch?.displayName { existingProfileDisplayName = savedName }
          if let savedBio = savedPatch?.description { existingProfileBio = savedBio }
          advanceFromProfileIdentityToCalibration(cohort: cohort)
        },
        onSkipForNow: {
          isSavingProfileIdentity = false
          advanceFromProfileIdentityToCalibration(cohort: cohort)
        }
      )
      .id(appState.userDID)
      .catbirdTransition(.opacity)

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
    if let viewModel = sceneViewModel {
      if viewModel.shouldFallbackToLegacySuggested, !isReplay {
        suggestedAccountsFallback(interests: viewModel.interestsToPersist)
      } else {
        SceneIntelligenceOnboardingView(
          mode: isReplay ? .tuneExistingFeed : .newAccountOnboarding,
          preconfiguredViewModel: viewModel,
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
      ownedFlowID == nil || manager.status.flowID == ownedFlowID
    {
      return manager.status
    }
    if let pending = manager.pendingContext,
      ownedFlowID == nil || pending.flowID == ownedFlowID
    {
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
}
