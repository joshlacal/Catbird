import Petrel
import PetrelCatbird
import SwiftUI

/// Streamlined 2-Step Community Intelligence & Topic Feed container used by Settings
/// (`IntelligenceOnboardingHubView`, `InterestsSettingsView`, `AddFeedSheet`) and standalone previews.
/// (`WelcomeOnboardingView` hosts the steps directly inside its unified 3-step chrome.)
public struct SceneIntelligenceOnboardingView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme

  let mode: SceneOnboardingViewModel.ExperienceMode
  let entryPoint: SceneOnboardingViewModel.EntryPoint
  let selectedInterests: [String]
  let injectedService: (any CatbirdIntelligenceServicing)?
  let preconfiguredViewModel: SceneOnboardingViewModel?
  let onComplete: () -> Void
  let onSkip: (() -> Void)?

  @State private var viewModel: SceneOnboardingViewModel?
  @State private var boundUserDID: String?
  @State private var isSavingSetup = false

  public init(
    mode: SceneOnboardingViewModel.ExperienceMode = .newAccountOnboarding,
    entryPoint: SceneOnboardingViewModel.EntryPoint = .explorer,
    selectedInterests: [String] = [],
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
      } else {
        VStack(spacing: Space.md) {
          BirdSpinner()
          Text("Opening Scene Explorer…")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .background(theme.surface(.canvas))
    .task(id: appState.userDID) {
      if let preconfiguredViewModel {
        if viewModel == nil {
          self.viewModel = preconfiguredViewModel
        }
        return
      }
      if viewModel != nil && boundUserDID == appState.userDID {
        return
      }
      self.boundUserDID = appState.userDID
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
        mode: mode,
        initialInterests: selectedInterests
      )
      self.viewModel = created
      await created.startEntry(entryPoint)
    }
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
          SceneExplorerBeatView(viewModel: vm)
        case .calibration:
          TasteCalibrationBeatView(viewModel: vm)
        case .preview:
          TimelinePreviewBeatView(viewModel: vm)
        case .lineup, .celebration:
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
    .disabled(isSavingSetup)
    .modifier(WelcomeOnboardingSheetsModifier(viewModel: vm))
  }

  private func compactBackBar(vm: SceneOnboardingViewModel) -> some View {
    HStack(spacing: Space.sm) {
      CatbirdChip(
        title: Text("Topics & Scenes"),
        systemImage: "chevron.backward",
        size: .sm,
        action: { vm.goBackOneBeat() }
      )
      .accessibilityIdentifier("intel.nav.back")

      Spacer()
    }
    .padding(.horizontal, Space.screenMargin)
    .padding(.vertical, Space.xs)
  }

  @MainActor
  private func commitAndComplete(vm: SceneOnboardingViewModel) async {
    guard !isSavingSetup else { return }
    isSavingSetup = true
    defer { isSavingSetup = false }

    guard let receipt = await vm.commitStartingLineup(advanceToCelebration: false) else { return }
    let interests = vm.interestsToPersist
    if !interests.isEmpty {
      try? await appState.preferencesManager.updateInterests(interests)
    }
    if mode == .tuneExistingFeed {
      let msg: String
      if receipt.pinnedFeedsCount > 0 && receipt.followedCount > 0 {
        msg = String(
          localized: "Pinned \(receipt.pinnedFeedsCount) feeds and followed \(receipt.followedCount) voices.",
          comment: "Toast message after saving feeds and voices in Catbird Intelligence."
        )
      } else if receipt.pinnedFeedsCount > 0 {
        msg = String(
          localized: "Pinned \(receipt.pinnedFeedsCount) feeds to your home bar.",
          comment: "Toast message after pinning feeds in Catbird Intelligence."
        )
      } else {
        msg = String(
          localized: "Followed \(receipt.followedCount) new voices.",
          comment: "Toast message after following voices in Catbird Intelligence."
        )
      }
      appState.toastManager.show(ToastItem(message: msg, icon: "sparkles"))
    }
    onComplete()
  }
}
