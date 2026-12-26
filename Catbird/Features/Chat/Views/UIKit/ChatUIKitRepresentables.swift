#if os(iOS)
  import SwiftUI
  import UIKit

  // MARK: - Shared Shell Environment Synchronization

  @MainActor
  private func updateBridgeShellEnvironment(
    _ shellEnv: CatbirdShellEnvironment,
    from environment: EnvironmentValues,
    scenePhase: ScenePhase,
    platformAgePresenter: PlatformAgeScenePresenter?,
    composerTransitionNamespace: Namespace.ID?,
    composeOverlayActions: MainComposeOverlayActions?
  ) {
    shellEnv.update(
      from: environment,
      modelContext: nil,
      composeOverlayActions: composeOverlayActions ?? shellEnv.composeOverlayActions,
      scenePhase: scenePhase,
      platformAgePresenter: platformAgePresenter,
      composerTransitionNamespace: composerTransitionNamespace
    )
  }

  // MARK: - BlueskyConversationViewControllerRepresentable

  /// Thin iOS `UIViewControllerRepresentable` bridge hosting `BlueskyConversationViewController`
  /// when reached from a SwiftUI navigation context.
  struct BlueskyConversationViewControllerRepresentable: UIViewControllerRepresentable {
    @Environment(AppState.self) private var appState
    @Environment(AppStateManager.self) private var appStateManager: AppStateManager?
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.platformAgePresenter) private var platformAgePresenter
    @Environment(\.composerTransitionNamespace) private var composerTransitionNamespace
    @Environment(\.mainComposeOverlayActions) private var mainComposeOverlayActions

    let convoId: String
    var isChatTabSelection: Bool = false

    func makeUIViewController(context: Context) -> BlueskyConversationViewController {
      let shellEnv = CatbirdShellEnvironment()
      updateBridgeShellEnvironment(
        shellEnv,
        from: context.environment,
        scenePhase: self.scenePhase,
        platformAgePresenter: self.platformAgePresenter,
        composerTransitionNamespace: self.composerTransitionNamespace,
        composeOverlayActions: self.mainComposeOverlayActions
      )
      return BlueskyConversationViewController(
        convoId: self.convoId,
        appState: self.appState,
        appStateManager: self.appStateManager ?? .shared,
        sceneContext: self.sceneContext,
        shellEnvironment: shellEnv,
        isChatTabSelection: self.isChatTabSelection
      )
    }

    func updateUIViewController(
      _ uiViewController: BlueskyConversationViewController,
      context: Context
    ) {
      updateBridgeShellEnvironment(
        uiViewController.shellEnvironment,
        from: context.environment,
        scenePhase: self.scenePhase,
        platformAgePresenter: self.platformAgePresenter,
        composerTransitionNamespace: self.composerTransitionNamespace,
        composeOverlayActions: self.mainComposeOverlayActions
      )
    }
  }

  // MARK: - MLSConversationViewControllerRepresentable

  /// Thin iOS `UIViewControllerRepresentable` bridge hosting `MLSConversationViewController`
  /// when reached from a SwiftUI navigation context (such as `NavigationHandler` or `MessageRequestsView`).
  struct MLSConversationViewControllerRepresentable: UIViewControllerRepresentable {
    @Environment(AppState.self) private var appState
    @Environment(AppStateManager.self) private var appStateManager: AppStateManager?
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.platformAgePresenter) private var platformAgePresenter
    @Environment(\.composerTransitionNamespace) private var composerTransitionNamespace
    @Environment(\.mainComposeOverlayActions) private var mainComposeOverlayActions

    let conversationId: String

    func makeUIViewController(context: Context) -> MLSConversationViewController {
      let shellEnv = CatbirdShellEnvironment()
      updateBridgeShellEnvironment(
        shellEnv,
        from: context.environment,
        scenePhase: self.scenePhase,
        platformAgePresenter: self.platformAgePresenter,
        composerTransitionNamespace: self.composerTransitionNamespace,
        composeOverlayActions: self.mainComposeOverlayActions
      )
      return MLSConversationViewController(
        conversationId: self.conversationId,
        appState: self.appState,
        appStateManager: self.appStateManager ?? .shared,
        sceneContext: self.sceneContext,
        shellEnvironment: shellEnv
      )
    }

    func updateUIViewController(
      _ uiViewController: MLSConversationViewController,
      context: Context
    ) {
      updateBridgeShellEnvironment(
        uiViewController.shellEnvironment,
        from: context.environment,
        scenePhase: self.scenePhase,
        platformAgePresenter: self.platformAgePresenter,
        composerTransitionNamespace: self.composerTransitionNamespace,
        composeOverlayActions: self.mainComposeOverlayActions
      )
    }
  }

  // MARK: - ChatListHostViewControllerRepresentable

  /// Thin iOS `UIViewControllerRepresentable` bridge hosting `ChatListHostViewController`
  /// when reached from a SwiftUI navigation context.
  struct ChatListHostViewControllerRepresentable: UIViewControllerRepresentable {
    @Environment(AppState.self) private var appState
    @Environment(AppStateManager.self) private var appStateManager: AppStateManager?
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.platformAgePresenter) private var platformAgePresenter
    @Environment(\.composerTransitionNamespace) private var composerTransitionNamespace
    @Environment(\.mainComposeOverlayActions) private var mainComposeOverlayActions

    func makeUIViewController(context: Context) -> ChatListHostViewController {
      let shellEnv = CatbirdShellEnvironment()
      updateBridgeShellEnvironment(
        shellEnv,
        from: context.environment,
        scenePhase: self.scenePhase,
        platformAgePresenter: self.platformAgePresenter,
        composerTransitionNamespace: self.composerTransitionNamespace,
        composeOverlayActions: self.mainComposeOverlayActions
      )
      return ChatListHostViewController(
        appState: self.appState,
        appStateManager: self.appStateManager ?? .shared,
        sceneContext: self.sceneContext,
        shellEnvironment: shellEnv
      )
    }

    func updateUIViewController(
      _ uiViewController: ChatListHostViewController,
      context: Context
    ) {
      updateBridgeShellEnvironment(
        uiViewController.shellEnvironment,
        from: context.environment,
        scenePhase: self.scenePhase,
        platformAgePresenter: self.platformAgePresenter,
        composerTransitionNamespace: self.composerTransitionNamespace,
        composeOverlayActions: self.mainComposeOverlayActions
      )
    }
  }
#endif
