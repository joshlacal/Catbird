#if os(iOS)
  import SwiftData
  import SwiftUI
  import UIKit

  /// Thin SwiftUI wrapper around `ProfileViewController` for iOS SwiftUI entry points
  /// (such as modal `NavigationStack` sheets and UI fixtures).
  struct ProfileScreenRepresentable: UIViewControllerRepresentable {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.platformAgePresenter) private var platformAgePresenter
    @Environment(\.composerTransitionNamespace) private var composerTransitionNamespace
    @Environment(SceneNavigationContext.self) private var sceneContext

    let did: String?
    let appState: AppState
    @Binding var path: CatbirdNavigationPath

    func makeUIViewController(context: Context) -> ProfileViewController {
      let shellEnv = CatbirdShellEnvironment()
      shellEnv.update(
        from: context.environment,
        modelContext: self.modelContext,
        composeOverlayActions: MainComposeOverlayActions(),
        scenePhase: self.scenePhase,
        platformAgePresenter: self.platformAgePresenter,
        composerTransitionNamespace: self.composerTransitionNamespace
      )
      return ProfileViewController(
        did: self.did,
        isProfileTabRoot: false,
        appState: self.appState,
        appStateManager: AppStateManager.shared,
        sceneContext: self.sceneContext,
        shellEnvironment: shellEnv,
        pathBinding: self.$path
      )
    }

    func updateUIViewController(_ uiViewController: ProfileViewController, context: Context) {
      uiViewController.shellEnvironment.update(
        from: context.environment,
        modelContext: self.modelContext,
        composeOverlayActions: uiViewController.shellEnvironment.composeOverlayActions,
        scenePhase: self.scenePhase,
        platformAgePresenter: self.platformAgePresenter,
        composerTransitionNamespace: self.composerTransitionNamespace
      )
    }
  }
#endif
