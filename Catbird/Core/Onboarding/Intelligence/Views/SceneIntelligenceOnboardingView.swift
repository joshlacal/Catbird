import Petrel
import PetrelCatbird
import SwiftUI

/// Streamlined 2-Step Topic Feeds & Public Activity Groups container used by Settings
/// (`IntelligenceOnboardingHubView`, `InterestsSettingsView`, `AddFeedSheet`) and standalone previews.
public struct SceneIntelligenceOnboardingView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme

  let mode: SceneOnboardingViewModel.ExperienceMode
  let entryPoint: SceneOnboardingViewModel.EntryPoint
  let selectedInterests: [String]?
  let injectedService: (any CatbirdIntelligenceServicing)?
  let preconfiguredViewModel: SceneOnboardingViewModel?
  let onComplete: () -> Void
  let onSkip: (() -> Void)?

  @State private var viewModel: SceneOnboardingViewModel?
  @State private var boundUserDID: String?
  @State private var didFailToLoadInterests = false

  public init(
    mode: SceneOnboardingViewModel.ExperienceMode = .newAccountOnboarding,
    entryPoint: SceneOnboardingViewModel.EntryPoint = .explorer,
    selectedInterests: [String]? = nil,
    service: (any CatbirdIntelligenceServicing)? = nil,
    preconfiguredViewModel: SceneOnboardingViewModel? = nil,
    onComplete: @escaping () -> Void,
    onSkip: (() -> Void)? = nil
  ) {
    self.mode = mode
    self.entryPoint = entryPoint
    self.selectedInterests = selectedInterests
    self.injectedService = service
    self.preconfiguredViewModel = preconfiguredViewModel
    self.onComplete = onComplete
    self.onSkip = onSkip
  }

  public var body: some View {
    Group {
      if let vm = viewModel {
        if vm.shouldFallbackToLegacySuggested, mode == .newAccountOnboarding {
          OnboardingSuggestedAccountsStep(
            selectedInterests: vm.interestsToPersist,
            onContinue: onComplete,
            onSkip: { (onSkip ?? onComplete)() }
          )
        } else {
          activeExperienceBody(vm: vm)
        }
      } else if didFailToLoadInterests {
        CatbirdNotice(
          tone: .warning,
          message: Text("Couldn’t load your saved interests."),
          actionTitle: Text("Try Again"),
          action: { Task { await prepareViewModel() } }
        )
        .padding(Space.screenMargin)
      } else {
        VStack(spacing: Space.md) {
          BirdSpinner(mood: .thinking)
          Text("Loading topics and groups…")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .background(theme.surface(.canvas))
    .task(id: appState.userDID) {
      await prepareViewModel()
    }
  }

  @MainActor
  private func prepareViewModel() async {
    if let preconfiguredViewModel {
      if viewModel == nil {
        self.viewModel = preconfiguredViewModel
      }
      return
    }
    let accountDID = appState.userDID
    if viewModel != nil && boundUserDID == accountDID { return }
    viewModel = nil
    didFailToLoadInterests = false

    let initialInterests: [String]
    do {
      if let selectedInterests, mode != .tuneExistingFeed {
        initialInterests = selectedInterests
      } else {
        let preferences = try await appState.preferencesManager.getPreferences()
        initialInterests = preferences.interests
      }
    } catch {
      guard !Task.isCancelled, appState.userDID == accountDID else { return }
      didFailToLoadInterests = true
      return
    }
    guard !Task.isCancelled, appState.userDID == accountDID else { return }

    let service: any CatbirdIntelligenceServicing
    if let injectedService {
      service = injectedService
    } else if let client = appState.atProtoClient,
              !accountDID.isEmpty,
              !appState.isAccountSwitchSuspended {
      service = LiveCatbirdIntelligenceService(appState: appState, client: client)
    } else {
      service = UnavailableCatbirdIntelligenceService()
    }
    let created = SceneOnboardingViewModel(service: service, mode: mode, initialInterests: initialInterests)
    boundUserDID = accountDID
    viewModel = created
    await created.startEntry(entryPoint)
  }

  @ViewBuilder
  private func activeExperienceBody(vm: SceneOnboardingViewModel) -> some View {
    VStack(spacing: 0) {
      if vm.currentBeat != .explorer {
        compactBackBar(vm: vm)
      }

      ZStack {
        switch vm.currentBeat {
        case .explorer:
          // Warm-start accounts with a detected orbit land straight on the unified focus surface.
          if vm.cohortBranch.isWarmStart && !vm.detectedOrbitClusters.isEmpty {
            unifiedFocusSurface(vm: vm)
          } else {
            SceneExplorerBeatView(viewModel: vm)
          }
        case .calibration, .preview, .lineup:
          unifiedFocusSurface(vm: vm)
        case .celebration:
          StartingLineupBeatView(
            viewModel: vm,
            onCommitAndLaunch: {
              Task { await commitAndComplete(vm: vm) }
            },
            onSkipAll: onSkip
          )
        }
      }
      .catbirdAnimation(Motion.enter, value: vm.currentBeat)
    }
    .modifier(WelcomeOnboardingSheetsModifier(viewModel: vm))
  }

  /// Pillar 2: taste duels, signal dials, live preview and the starting lineup on one surface.
  private func unifiedFocusSurface(vm: SceneOnboardingViewModel) -> some View {
    UnifiedFocusPreviewBeatView(
      viewModel: vm,
      onCommit: {
        Task { await commitCalibration(vm: vm) }
      },
      onSkipToTimeline: { (onSkip ?? onComplete)() }
    )
    .task { await vm.prepareUnifiedFocusSurface() }
    .transition(.opacity)
  }

  /// Saves interests, then hands the lens settings and follow writes to `OnboardingManager`, which
  /// finishes them in detached batches so dismissing the sheet never drops a follow.
  @MainActor
  private func commitCalibration(vm: SceneOnboardingViewModel) async {
    let payload = await vm.commitCalibrationAndDismiss(
      appState: appState,
      onboardingManager: appState.onboardingManager,
      userDID: appState.userDID,
      persistInterests: { interests in
        try await self.appState.preferencesManager.updateInterests(interests)
      },
      onDismiss: nil
    )
    guard let payload else { return }
    if mode == .tuneExistingFeed {
      let pinned = payload.pinnedFeedURIs.count
      let followed = payload.didsToFollow.count
      let msg: String
      if pinned > 0 && followed > 0 {
        msg = String(
          localized: "Pinned \(pinned) feeds and followed \(followed) accounts.",
          comment: "Toast message after saving feeds and accounts in Settings."
        )
      } else if pinned > 0 {
        msg = String(
          localized: "Pinned \(pinned) feeds to your home bar.",
          comment: "Toast message after pinning feeds in Settings."
        )
      } else {
        msg = String(
          localized: "Followed \(followed) accounts.",
          comment: "Toast message after following accounts in Settings."
        )
      }
      appState.toastManager.show(ToastItem(message: msg, icon: "checkmark.circle.fill"))
    }
    onComplete()
  }

  private func compactBackBar(vm: SceneOnboardingViewModel) -> some View {
    HStack(spacing: Space.sm) {
      CatbirdChip(
        title: Text(vm.previousBeatTitle),
        systemImage: "chevron.backward",
        size: .sm,
        action: { vm.goBackOneBeat() }
      )
      .disabled(vm.isCommitting)
      .accessibilityIdentifier("intel.nav.back")

      Spacer()
    }
    .padding(.horizontal, Space.screenMargin)
    .padding(.vertical, Space.xs)
  }

  @MainActor
  private func commitAndComplete(vm: SceneOnboardingViewModel) async {
    let receipt = await vm.commitStartingLineup(advanceToCelebration: false) { interests in
      try await self.appState.preferencesManager.updateInterests(interests)
    }
    guard let receipt else { return }
    if mode == .tuneExistingFeed {
      let msg: String
      if receipt.pinnedFeedsCount > 0 && receipt.followedCount > 0 {
        msg = String(
          localized: "Pinned \(receipt.pinnedFeedsCount) feeds and followed \(receipt.followedCount) accounts.",
          comment: "Toast message after saving feeds and accounts in Settings."
        )
      } else if receipt.pinnedFeedsCount > 0 {
        msg = String(
          localized: "Pinned \(receipt.pinnedFeedsCount) feeds to your home bar.",
          comment: "Toast message after pinning feeds in Settings."
        )
      } else {
        msg = String(
          localized: "Followed \(receipt.followedCount) accounts.",
          comment: "Toast message after following accounts in Settings."
        )
      }
      appState.toastManager.show(ToastItem(message: msg, icon: "checkmark.circle.fill"))
    }
    onComplete()
  }
}
