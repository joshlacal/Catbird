import SwiftUI

/// The same optional preview and review flow is used from Welcome, Settings and the feed library.
public struct SceneIntelligenceOnboardingView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  let mode: SceneOnboardingViewModel.ExperienceMode
  let entryPoint: SceneOnboardingViewModel.EntryPoint
  let selectedInterests: [String]?
  let injectedService: (any CatbirdIntelligenceServicing)?
  let preconfiguredViewModel: SceneOnboardingViewModel?
  let onComplete: () -> Void
  let onSkip: (() -> Void)?

  @State private var viewModel: SceneOnboardingViewModel?
  @State private var boundScope: CommunityPageScope?
  @State private var appliedReviewScope: CommunityPageScope?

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
    PlatformAgeProtectedContent(operation: .generalContent) {
      setup
        .task(id: activeScope) { await prepareViewModel() }
    }
  }

  private var activeScope: CommunityPageScope? {
    guard !appState.userDID.isEmpty, !appState.isAccountSwitchSuspended, !appState.isTransitioningAccounts,
      appState.ageAccess.allows(.generalContent)
    else { return nil }
    return CommunityPageScope(appState)
  }

  private var setup: some View {
    Group {
      if let viewModel, let scope = activeScope, scope == boundScope {
        experience(viewModel, scope: scope)
          .id(scope)
      } else if activeScope?.canBindSetup(replacing: boundScope) != true {
        CatbirdNotice(
          tone: .warning,
          message: "Open Communities again from the active account.",
          actionTitle: "Close",
          action: { dismiss() }
        )
        .padding(Space.screenMargin)
      } else {
        BirdSpinner(mood: .thinking)
          .accessibilityLabel("Loading communities")
      }
    }
    .background(theme.surface(.canvas))
  }

  private func prepareViewModel() async {
    guard !Task.isCancelled, let scope = activeScope, scope.canBindSetup(replacing: boundScope) else { return }
    if boundScope == scope, let viewModel {
      if viewModel.catalogVersion.isEmpty, viewModel.errorBannerMessage == nil {
        await viewModel.startEntry(entryPoint)
      }
      return
    }
    viewModel?.cancelExplorerRequests()
    appliedReviewScope = nil
    boundScope = scope
    if let preconfiguredViewModel {
      viewModel = preconfiguredViewModel
      return
    }

    let service: any CatbirdIntelligenceServicing
    if let injectedService {
      service = injectedService
    } else if let client = appState.atProtoClient {
      service = LiveCatbirdIntelligenceService(appState: appState, client: client)
    } else {
      service = UnavailableCatbirdIntelligenceService()
    }
    let created = SceneOnboardingViewModel(
      service: service, mode: mode, initialInterests: selectedInterests ?? []
    )
    viewModel = created
    await created.startEntry(entryPoint)
  }

  /// Done, Close and a swipe all dismiss the same sheet. An unsubmitted
  /// draft returns to the explorer without advancing setup.
  private func finishAppliedReview() {
    defer { appliedReviewScope = nil }
    guard let scope = appliedReviewScope, scope == boundScope, scope == activeScope else { return }
    onComplete()
  }

  private func experience(_ model: SceneOnboardingViewModel, scope: CommunityPageScope) -> some View {
    SceneExplorerBeatView(viewModel: model, viewerDID: scope.account, onSkip: onSkip)
      .sheet(
        isPresented: Binding(
          get: { model.currentBeat != .explorer },
          set: { presented in
            if !presented { model.closeSetup() }
          }
        ),
        onDismiss: finishAppliedReview
      ) {
        UnifiedFocusPreviewBeatView(viewModel: model, viewerDID: scope.account) {
          guard viewModel === model, boundScope == scope, activeScope == scope else { return }
          appliedReviewScope = scope
        }
        .catbirdSheetChrome(detents: [.large])
      }
  }
}
