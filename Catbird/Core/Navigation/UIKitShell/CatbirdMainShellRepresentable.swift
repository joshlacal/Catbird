#if os(iOS)
  import SwiftData
  import SwiftUI
  import UIKit

  // MARK: - CatbirdMainShellRepresentable

  /// Single outer SwiftUI -> UIKit boundary for iOS `ContentView`.
  struct CatbirdMainShellRepresentable: UIViewControllerRepresentable {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.platformAgePresenter) private var platformAgePresenter
    @Environment(\.composerTransitionNamespace) private var composerTransitionNamespace

    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let composeOverlayActions: MainComposeOverlayActions
    @Binding var selectedTab: Int
    var onShellReady: (@MainActor (CatbirdRootShellViewController) -> Void)?
    var onExternalComposeIntent: (@MainActor (String?) -> Void)?
    var onModalBlockedChange: (@MainActor (Bool) -> Void)?

    final class Coordinator {
      var lastObservedSwiftUITab: Int

      init(initialTab: Int) {
        self.lastObservedSwiftUITab = initialTab
      }
    }

    func makeCoordinator() -> Coordinator {
      Coordinator(initialTab: self.selectedTab)
    }

    func makeUIViewController(context: Context) -> CatbirdRootShellViewController {
      let shellEnv = CatbirdShellEnvironment()
      shellEnv.update(
        from: context.environment,
        modelContext: self.modelContext,
        composeOverlayActions: self.composeOverlayActions,
        scenePhase: self.scenePhase,
        platformAgePresenter: self.platformAgePresenter,
        composerTransitionNamespace: self.composerTransitionNamespace
      )
      let controller = CatbirdRootShellViewController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: shellEnv,
        initialTabIndex: self.selectedTab,
        onExternalComposeIntent: self.onExternalComposeIntent
      )
      let coordinator = context.coordinator
      let selectedTabBinding = self.$selectedTab
      controller.onPrimaryTabSelected = { (newIndex: Int) in
        coordinator.lastObservedSwiftUITab = newIndex
        guard selectedTabBinding.wrappedValue != newIndex else { return }
        Task { @MainActor in
          if selectedTabBinding.wrappedValue != newIndex { selectedTabBinding.wrappedValue = newIndex }
        }
      }
      controller.onModalBlockedChange = self.onModalBlockedChange
      let readyCallback = self.onShellReady
      Task { @MainActor in readyCallback?(controller) }
      return controller
    }

    func updateUIViewController(_ uiViewController: CatbirdRootShellViewController, context: Context) {
      uiViewController.shellEnvironment.update(
        from: context.environment,
        modelContext: self.modelContext,
        composeOverlayActions: self.composeOverlayActions,
        scenePhase: self.scenePhase,
        platformAgePresenter: self.platformAgePresenter,
        composerTransitionNamespace: self.composerTransitionNamespace
      )
      uiViewController.modalCoordinator.onExternalComposeIntent = self.onExternalComposeIntent
      uiViewController.onModalBlockedChange = self.onModalBlockedChange
      let accountChanged =
        uiViewController.appState !== self.appState || uiViewController.sceneContext !== self.sceneContext
        || uiViewController.mainTabBarController.trackedUserDID != self.appState.userDID
      if accountChanged { uiViewController.updateAccount(appState: self.appState, sceneContext: self.sceneContext) }
      if context.coordinator.lastObservedSwiftUITab != self.selectedTab {
        context.coordinator.lastObservedSwiftUITab = self.selectedTab
        if uiViewController.mainTabBarController.currentPrimaryTabIndex != self.selectedTab {
          uiViewController.selectPrimaryTab(index: self.selectedTab)
        }
      }
    }

    static func dismantleUIViewController(
      _ uiViewController: CatbirdRootShellViewController, coordinator: Coordinator
    ) {
      uiViewController.teardownForDismantle()
    }
  }
#endif
