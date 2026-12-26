#if os(iOS)
  import Petrel
  import SwiftData
  import SwiftUI
  import UIKit

  /// Thin SwiftUI wrapper around `FeedScreenViewController` for iOS SwiftUI entry points
  /// (such as `AddFeedSheet` preview destinations and modal `NavigationStack` routes).
  struct FeedScreenPreviewRepresentable: UIViewControllerRepresentable {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.platformAgePresenter) private var platformAgePresenter
    @Environment(\.composerTransitionNamespace) private var composerTransitionNamespace
    @Environment(AppState.self) private var appState
    @Environment(SceneNavigationContext.self) private var sceneContext

    @Binding var path: CatbirdNavigationPath
    let uri: ATProtocolURI
    var initialGenerator: AppBskyFeedDefs.GeneratorView?
    var initialTitle: String?
    var initialDescription: String?
    var onShowInHome: (() -> Void)?

    func makeUIViewController(context: Context) -> FeedScreenViewController {
      let shellEnv = CatbirdShellEnvironment()
      shellEnv.update(
        from: context.environment,
        modelContext: self.modelContext,
        composeOverlayActions: MainComposeOverlayActions(),
        scenePhase: self.scenePhase,
        platformAgePresenter: self.platformAgePresenter,
        composerTransitionNamespace: self.composerTransitionNamespace
      )
      return FeedScreenViewController(
        fetchType: .feed(self.uri),
        appState: self.appState,
        appStateManager: AppStateManager.shared,
        sceneContext: self.sceneContext,
        shellEnvironment: shellEnv,
        pathBinding: self.$path,
        initialGenerator: self.initialGenerator,
        initialTitle: self.initialTitle,
        initialDescription: self.initialDescription,
        onShowInHome: self.onShowInHome
      )
    }

    func updateUIViewController(_ uiViewController: FeedScreenViewController, context: Context) {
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
