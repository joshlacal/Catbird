import SwiftUI

/// Setup and Search use the same versioned preview and viewer checks. A push to a thread
/// or a profile stays in this sheet so back navigation preserves the draft.
struct ScenePeekSheet: View {
  let id: CommunityIdentity
  let viewModel: SceneOnboardingViewModel

  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @Environment(\.dismiss) private var dismiss
  @State private var path = CatbirdNavigationPath()

  private var isCurrent: Bool {
    id.isValid && id.viewerDID == appState.userDID && !appState.isAccountSwitchSuspended
      && !appState.isTransitioningAccounts && id.catalogVersion == viewModel.catalogVersion
      && !viewModel.catalogNeedsRefresh
  }

  var body: some View {
    NavigationStack(path: $path) {
      CommunityDetailView(
        id: id,
        path: $path,
        isSelected: { item in
          isCurrent && item.viewerDID == id.viewerDID && item.catalogVersion == id.catalogVersion
            && viewModel.selectionWeight(for: item.communityID) > 0
        },
        onToggleSelection: { community in
          guard isCurrent else { return }
          viewModel.toggleCommunity(community)
        },
        onStaleCatalog: { staleID in
          guard isCurrent else { return }
          viewModel.rejectStalePreview(staleID, viewerDID: appState.userDID)
        },
        returnToSetup: { dismiss() }
      )
      .safeAreaInset(edge: .bottom) {
        if let message = viewModel.errorBannerMessage {
          CatbirdNotice(tone: .warning, message: Text(message))
            .padding(.horizontal, Space.screenMargin)
        }
      }
      .toolbar {
        if path.isEmpty {
          ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }
              .accessibilityIdentifier("intel.peek.done")
          }
        }
      }
      .modifier(
        CatbirdRouteDestinationModifier(
          appState: appState,
          path: $path,
          selectedTab: tabRoutingBinding
        )
      )
    }
    .environment(\.communityServiceOverride, viewModel.service)
    .accessibilityIdentifier("intel.peek.sheet")
  }

  private var tabRoutingBinding: Binding<Int> {
    Binding(
      get: { sceneContext?.navigationManager.currentTabIndex ?? 0 },
      set: { newTab in
        dismiss()
        sceneContext?.navigationManager.updateCurrentTab(newTab)
        sceneContext?.navigationManager.tabSelection?(newTab)
      }
    )
  }
}
