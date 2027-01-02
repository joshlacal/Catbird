import Foundation
import OSLog
import Petrel
import PetrelCatbird
import SwiftUI

/// A primer followed by optional profile identity and community suggestions. Only the explicit
/// review sheet can apply follows and pins from those suggestions.
public struct WelcomeOnboardingView: View {
  @Environment(SceneNavigationContext.self) var sceneContext
  @Environment(AppState.self) var appState
  @Environment(\.catbirdTheme) var catbirdTheme
  @Environment(\.accessibilityReduceMotion) var reduceMotion
  @Environment(\.dismiss) var dismiss

  @State var flowState: OnboardingFlowState = .spatialPrimer(
    cohort: .coldStart(cameFromStarterPack: false)
  )
  @State var resumeStep = 0
  @State var awaitingDraftCatalog = false
  @State var sceneViewModel: SceneOnboardingViewModel?
  @State var boundScope: CommunityPageScope?
  @State var confirmedFollowCount: Int?
  @State var isShowingUnsavedConfirmation = false
  @State var hasLeftSetup = false
  @State var existingProfileDisplayName: String?
  @State var existingProfileBio: String?
  @State var loadedProfileIdentityAccount: String?
  @State var visitedProfileIdentity = false
  @State var isSavingProfileIdentity = false

  struct LoadKey: Equatable {
    let scope: CommunityPageScope
    let allowed: Bool
    let exploring: Bool
  }

  var loadKey: LoadKey {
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

  var progress: WelcomeSetupProgress {
    WelcomeSetupProgress(
      manager: appState.onboardingManager, viewer: appState.userDID,
      isReplay: isReplay || preconfiguredSceneViewModel != nil || injectedService != nil)
  }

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
    if let initialStep, preconfiguredSceneViewModel != nil {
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

  var hasUnsavedChanges: Bool {
    guard case .lensCalibration = flowState else { return false }
    return sceneViewModel?.hasUnsavedCalibrationChanges ?? false
  }

  private var isBusy: Bool {
    isSavingProfileIdentity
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
                closeOnboardingSheet()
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
          await handleLoadKeyChange()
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
}

// MARK: - Step Router & Starter Pack Banner

extension WelcomeOnboardingView {
  @ViewBuilder
  private var activeStepContent: some View {
    switch flowState {
    case .spatialPrimer(let cohort):
      OnboardingSpatialPrimerView(cohort: cohort) {
        advanceFromPrimerToCalibration(cohort: cohort)
      }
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

  var resolvedStarterPackStatus: StarterPackJoinStatus {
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
}
