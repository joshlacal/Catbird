import Foundation
import OSLog
import Petrel
import PetrelCatbird
import SwiftUI

/// Streamlined 3-step Welcome Onboarding flow:
/// 1. Your Profile (`OnboardingAvatarStep`)
/// 2. Choose Topics (`SceneExplorerBeatView`)
/// 3. Feeds & Accounts (`StartingLineupBeatView` — feeds ON by default, suggested accounts opt-in)
///
/// Single unified progress chrome, zero nested progress bars, zero duplicate interest screens,
/// and zero double completion screens.
public struct WelcomeOnboardingView: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dismiss) private var dismiss

  @State private var currentStep: Int = 0
  @State private var sceneViewModel: SceneOnboardingViewModel?
  @State private var boundUserDID: String?
  @State private var didFailToLoadInterests = false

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
      _currentStep = State(initialValue: min(max(initialStep, 0), 2))
    }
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
            appState.onboardingManager.isSignupQueued = false
            appState.onboardingManager.signupQueueState = nil
            appState.onboardingManager.showWelcomeSheet = false
            closeOnboardingSheet()
            try? await AppStateManager.shared.authentication.removeAccount(did: did)
          }
        }
      )
    } else {
      NavigationStack {
        VStack(spacing: 0) {
          progressHeader
            .padding(.horizontal, Space.screenMargin)
            .padding(.top, Space.sm)
            .padding(.bottom, Space.sm)

          if let starterPackNoticeView {
            starterPackNoticeView
              .padding(.horizontal, Space.screenMargin)
              .padding(.bottom, Space.sm)
          }

          activeStepContent
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(catbirdTheme.surface(.canvas))
        .modifier(WelcomeInlineToolbarTitleModifier())
        .toolbar {
          if currentStep > 0 {
            ToolbarItem(placement: .cancellationAction) {
              Button("Back", systemImage: "chevron.backward") {
                previousStep()
              }
              .disabled(sceneViewModel?.isCommitting == true)
              .accessibilityIdentifier("onboarding.nav.back")
            }
          }
          if isReplay {
            ToolbarItem(placement: .confirmationAction) {
              Button("Close", systemImage: "xmark") {
                finishOnboarding()
              }
              .disabled(sceneViewModel?.isCommitting == true)
              .accessibilityIdentifier("onboarding.replay.close")
            }
          } else if currentStep == 1 {
            ToolbarItem(placement: .confirmationAction) {
              Button("Skip") {
                finishOnboarding()
              }
              .disabled(sceneViewModel?.isCommitting == true)
              .accessibilityIdentifier("onboarding.nav.skip")
            }
          }
        }
        .task(id: appState.userDID) {
          finalizeStarterPackIfNeeded()
          if let client = appState.atProtoClient, preconfiguredSceneViewModel == nil, injectedService == nil {
            _ = try? await appState.onboardingManager.checkSignupQueue(client: client)
          }
          restoreSavedState()
          await ensureSceneViewModelPrepared()
        }
        .onChange(of: sceneViewModel?.exportExplorerSnapshot()) { _, snapshot in
          if currentStep == 2, boundUserDID == appState.userDID, let snapshot {
            appState.onboardingManager.saveExplorerSnapshot(snapshot, for: appState.userDID)
          }
        }
      }
      .interactiveDismissDisabled(!isReplay)
      .modifier(WelcomeOnboardingSheetsModifier(viewModel: sceneViewModel))
    }
  }

  // MARK: - Unified 3-Step Progress Header (Single Chrome)

  private var activeFlowStep: OnboardingFlowStep {
    OnboardingFlowStep(rawValue: min(max(currentStep, 0), 2)) ?? .avatar
  }

  private var progressHeader: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        ForEach(OnboardingFlowStep.allCases) { step in
          Capsule(style: .continuous)
            .fill(
              step.rawValue <= currentStep
                ? catbirdTheme.accentChrome
                : catbirdTheme.border(.subtle)
            )
            .frame(height: Space.xs)
        }
      }
      .catbirdAnimation(Motion.enter, value: currentStep)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(
        Text(
          "Step \(currentStep + 1) of \(OnboardingFlowStep.allCases.count): \(activeFlowStep.title)",
          comment: "Accessibility summary for unified 3-step onboarding progress bar."
        )
      )
      .accessibilityIdentifier("onboarding.progress.bar")
    }
  }

  // MARK: - Step Router

  @ViewBuilder
  private var activeStepContent: some View {
    switch currentStep {
    case 0:
      OnboardingAvatarStep(
        onContinue: { advanceFromAvatar() },
        onSkip: { advanceFromAvatar() }
      )
    case 1:
      topicsAndScenesStepView
    default:
      feedsAndAccountsStepView
    }
  }

  @ViewBuilder
  private var topicsAndScenesStepView: some View {
    if let vm = sceneViewModel {
      if vm.shouldFallbackToLegacySuggested, !isReplay {
        OnboardingSuggestedAccountsStep(
          selectedInterests: vm.interestsToPersist,
          onContinue: { finishOnboarding() },
          onSkip: { finishOnboarding() }
        )
      } else {
        SceneExplorerBeatView(
          viewModel: vm,
          onContinueToSetup: {
            Task { await advanceFromExplorerToFeedsAndAccounts(vm: vm) }
          }
        )
      }
    } else {
      loadingSceneStepPlaceholder
    }
  }

  @ViewBuilder
  private var feedsAndAccountsStepView: some View {
    if let vm = sceneViewModel {
      if vm.shouldFallbackToLegacySuggested, !isReplay {
        OnboardingSuggestedAccountsStep(
          selectedInterests: vm.interestsToPersist,
          onContinue: { finishOnboarding() },
          onSkip: { finishOnboarding() }
        )
      } else {
        StartingLineupBeatView(
          viewModel: vm,
          onCommitAndLaunch: {
            Task { await commitSetupAndFinish(vm: vm) }
          },
          onSkipAll: {
            finishOnboarding()
          }
        )
      }
    } else {
      loadingSceneStepPlaceholder
    }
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
        Text("Loading topics and groups…")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.text(.secondary))
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private var starterPackNoticeView: AnyView? {
    let manager = StarterPackOnboardingManager.shared
    let ownedFlowID = sceneContext.ownedStarterPackFlowID

    switch manager.status {
    case .finalizing(let flowID, let accountDID, let packTitle):
      guard accountDID == appState.userDID,
            ownedFlowID == nil || ownedFlowID == flowID else {
        return nil
      }
      return AnyView(
        CatbirdNotice(
          tone: .info,
          title: Text(packTitle),
          message: Text("Joining your starter pack in the background…")
        )
      )
    case .succeeded(let flowID, let accountDID, let packTitle, let result):
      guard accountDID == appState.userDID,
            ownedFlowID == nil || ownedFlowID == flowID else {
        return nil
      }
      return AnyView(
        CatbirdNotice(
          tone: .success,
          title: Text(packTitle),
          message: Text(
            "Joined starter pack · Followed \(result.followedCount) accounts, pinned \(result.pinnedFeedsCount) feeds.",
            comment: "Starter pack completion banner inside onboarding."
          )
        )
      )
    case .failed(let flowID, let accountDID, let packTitle, let message, let retryContext):
      guard accountDID == appState.userDID,
            ownedFlowID == nil || ownedFlowID == flowID else {
        return nil
      }
      return AnyView(
        CatbirdNotice(
          tone: .warning,
          title: Text(packTitle),
          message: Text(message),
          actionTitle: Text("Try Again"),
          action: { retryStarterPackFinalization(context: retryContext) }
        )
      )
    case .idle:
      guard let pending = manager.pendingContext,
            ownedFlowID == nil || ownedFlowID == pending.flowID else {
        return nil
      }
      return AnyView(
        CatbirdNotice(
          tone: .info,
          title: Text(pending.displayTitle),
          message: Text("Joining your starter pack in the background…")
        )
      )
    }
  }

  // MARK: - ViewModel Preparation & Step Navigation

  @MainActor
  private func ensureSceneViewModelPrepared() async {
    if let preconfiguredSceneViewModel {
      if sceneViewModel == nil {
        self.sceneViewModel = preconfiguredSceneViewModel
      }
      if currentStep == 2 && !preconfiguredSceneViewModel.hasPreparedSetup && !preconfiguredSceneViewModel.isSolvingBundle {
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
    let snapshot = appState.onboardingManager.savedExplorerSnapshot(for: accountDID)
    await created.loadInitialCatalog()
    if let snapshot {
      await created.restoreExplorerSnapshot(snapshot)
    }
    guard !Task.isCancelled, appState.userDID == accountDID else { return }
    if currentStep == 2 {
      if created.canAdvanceFromExplorer {
        await created.advanceFromExplorerToSetup()
      } else {
        self.currentStep = 1
        appState.onboardingManager.saveStep(1, for: accountDID)
      }
    }
    guard !Task.isCancelled, appState.userDID == accountDID else { return }
    boundUserDID = accountDID
    sceneViewModel = created
  }

  private func advanceFromAvatar() {
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      currentStep = 1
    }
    appState.onboardingManager.saveStep(1, for: appState.userDID)
  }

  @MainActor
  private func advanceFromExplorerToFeedsAndAccounts(vm: SceneOnboardingViewModel) async {
    appState.onboardingManager.saveExplorerSnapshot(
      vm.exportExplorerSnapshot(),
      for: appState.userDID
    )
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      currentStep = 2
    }
    appState.onboardingManager.saveStep(2, for: appState.userDID)
    await vm.advanceFromExplorerToSetup()
  }

  @MainActor
  private func commitSetupAndFinish(vm: SceneOnboardingViewModel) async {
    let receipt = await vm.commitStartingLineup(advanceToCelebration: false) { interests in
      try await self.appState.preferencesManager.updateInterests(interests)
    }
    guard receipt != nil else { return }
    finishOnboarding()
  }

  private func previousStep() {
    guard currentStep > 0 else { return }
    Motion.withAnimation(Motion.enter, reduceMotion: reduceMotion) {
      currentStep -= 1
    }
    appState.onboardingManager.saveStep(currentStep, for: appState.userDID)
  }

  private func restoreSavedState() {
    if let requested = initialStep ?? appState.onboardingManager.requestedWelcomeStartStep {
      let clamped = min(max(requested, 0), 2)
      self.currentStep = clamped
      appState.onboardingManager.requestedWelcomeStartStep = nil
      return
    }
    let saved = appState.onboardingManager.savedStep(for: appState.userDID)
    if saved > 0 {
      self.currentStep = min(saved, 2)
      logger.debug("Restored onboarding step \(self.currentStep) for user: \(self.appState.userDID)")
    }
  }

  private func finalizeStarterPackIfNeeded() {
    guard let pendingContext = StarterPackOnboardingManager.shared.pendingContext,
          let client = appState.atProtoClient else { return }
    if sceneContext.ownedStarterPackFlowID == nil {
      sceneContext.ownedStarterPackFlowID = pendingContext.flowID
    }
    guard sceneContext.ownedStarterPackFlowID == pendingContext.flowID else { return }
    StarterPackOnboardingManager.shared.startCoordinatedFinalization(
      client: client,
      appState: appState,
      context: pendingContext
    )
  }

  private func retryStarterPackFinalization(context: StarterPackPendingContext) {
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
