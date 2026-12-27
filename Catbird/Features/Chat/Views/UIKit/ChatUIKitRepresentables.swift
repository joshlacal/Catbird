#if os(iOS)
  import SwiftUI
  import UIKit

  // MARK: - Shared Shell Environment Synchronization

  private struct BridgeShellEnvironmentSnapshot {
    let scenePhase: ScenePhase
    let platformAgePresenter: PlatformAgeScenePresenter?
    let composerTransitionNamespace: Namespace.ID?
    let composeOverlayActions: MainComposeOverlayActions?
  }

  @MainActor
  private func updateBridgeShellEnvironment(
    _ shellEnv: CatbirdShellEnvironment,
    from environment: EnvironmentValues,
    snapshot: BridgeShellEnvironmentSnapshot
  ) {
    shellEnv.update(
      from: environment,
      modelContext: nil,
      composeOverlayActions: snapshot.composeOverlayActions ?? shellEnv.composeOverlayActions,
      scenePhase: snapshot.scenePhase,
      platformAgePresenter: snapshot.platformAgePresenter,
      composerTransitionNamespace: snapshot.composerTransitionNamespace
    )
  }

  // MARK: - BlueskyConversationRepresentable

  /// Thin iOS `UIViewControllerRepresentable` bridge hosting `BlueskyConversationViewController`
  /// when reached from a SwiftUI navigation context.
  struct BlueskyConversationRepresentable: UIViewControllerRepresentable {
    @Environment(AppState.self) private var appState
    @Environment(AppStateManager.self) private var appStateManager: AppStateManager?
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.platformAgePresenter) private var platformAgePresenter
    @Environment(\.composerTransitionNamespace) private var composerTransitionNamespace
    @Environment(\.mainComposeOverlayActions) private var mainComposeOverlayActions

    let convoId: String
    var isChatTabSelection: Bool = false

    private var environmentSnapshot: BridgeShellEnvironmentSnapshot {
      BridgeShellEnvironmentSnapshot(
        scenePhase: self.scenePhase,
        platformAgePresenter: self.platformAgePresenter,
        composerTransitionNamespace: self.composerTransitionNamespace,
        composeOverlayActions: self.mainComposeOverlayActions
      )
    }

    func makeUIViewController(context: Context) -> BlueskyConversationViewController {
      let shellEnv = CatbirdShellEnvironment()
      updateBridgeShellEnvironment(
        shellEnv,
        from: context.environment,
        snapshot: self.environmentSnapshot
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
        snapshot: self.environmentSnapshot
      )
    }
  }

  // MARK: - MLSConversationRepresentable

  /// Thin iOS `UIViewControllerRepresentable` bridge hosting `MLSConversationViewController`
  /// when reached from a SwiftUI navigation context (such as `NavigationHandler` or `MessageRequestsView`).
  struct MLSConversationRepresentable: UIViewControllerRepresentable {
    @Environment(AppState.self) private var appState
    @Environment(AppStateManager.self) private var appStateManager: AppStateManager?
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.platformAgePresenter) private var platformAgePresenter
    @Environment(\.composerTransitionNamespace) private var composerTransitionNamespace
    @Environment(\.mainComposeOverlayActions) private var mainComposeOverlayActions

    let conversationId: String

    private var environmentSnapshot: BridgeShellEnvironmentSnapshot {
      BridgeShellEnvironmentSnapshot(
        scenePhase: self.scenePhase,
        platformAgePresenter: self.platformAgePresenter,
        composerTransitionNamespace: self.composerTransitionNamespace,
        composeOverlayActions: self.mainComposeOverlayActions
      )
    }

    func makeUIViewController(context: Context) -> MLSConversationViewController {
      let shellEnv = CatbirdShellEnvironment()
      updateBridgeShellEnvironment(
        shellEnv,
        from: context.environment,
        snapshot: self.environmentSnapshot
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
        snapshot: self.environmentSnapshot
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

    private var environmentSnapshot: BridgeShellEnvironmentSnapshot {
      BridgeShellEnvironmentSnapshot(
        scenePhase: self.scenePhase,
        platformAgePresenter: self.platformAgePresenter,
        composerTransitionNamespace: self.composerTransitionNamespace,
        composeOverlayActions: self.mainComposeOverlayActions
      )
    }

    func makeUIViewController(context: Context) -> ChatListHostViewController {
      let shellEnv = CatbirdShellEnvironment()
      updateBridgeShellEnvironment(
        shellEnv,
        from: context.environment,
        snapshot: self.environmentSnapshot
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
        snapshot: self.environmentSnapshot
      )
    }
  }
#endif
