#if os(iOS)
  import Petrel
  import Testing
  import UIKit
  @testable import Catbird

  @Suite("ChatUIKitShellViewportTests", .serialized)
  @MainActor
  struct ChatUIKitShellViewportTests {
    private struct NoAgePrompt: AgeRegulatoryChecking {
      func preflight() async -> PlatformAgeSignal { .none }
      func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
    }

    @Test("CatbirdMainTabBarController pushes direct Bluesky and MLS UIKit controllers with full bounds")
    func mainTabBarPushesDirectConversationControllers() async throws {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let did = "did:plc:shell-viewport-\(UUID().uuidString.lowercased())"
      let convoID = "11111111-2222-4333-8444-555555555555"
      let appState = AppState(userDID: did, client: client, regulatoryChecker: NoAgePrompt())
      await appState.ageAccess.refreshRequirements()
      let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      MLSRequestClassificationStore.shared.recordNotIncomingRequest(convoID, accountDID: did)
      defer {
        appState.chatManager.stopAllPolling()
        sceneContext.invalidate()
        appState.cleanup()
      }

      let (tabBar, window) = try self.makeMessagesShellWindow(appState: appState, sceneContext: sceneContext)
      defer { window.isHidden = true }

      let split = try #require(tabBar.messagesRootController as? CatbirdAdaptiveSplitController)
      let nav = split.primaryNavigationController

      try self.assertBlueskyPush(
        tabBar: tabBar, nav: nav, window: window, sceneContext: sceneContext
      )
      try await self.assertMLSPush(
        convoID: convoID, tabBar: tabBar, nav: nav, window: window, sceneContext: sceneContext
      )
    }

    private func makeMessagesShellWindow(
      appState: AppState,
      sceneContext: SceneNavigationContext
    ) throws -> (CatbirdMainTabBarController, UIWindow) {
      let scene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
      )
      let tabBar = CatbirdMainTabBarController(
        appState: appState,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: sceneContext,
        shellEnvironment: CatbirdShellEnvironment()
      )
      let window = UIWindow(windowScene: scene)
      window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
      window.rootViewController = tabBar
      window.makeKeyAndVisible()
      tabBar.selectedTab = tabBar.messagesTab
      tabBar.view.layoutIfNeeded()
      return (tabBar, window)
    }

    private func assertBlueskyPush(
      tabBar: CatbirdMainTabBarController,
      nav: CatbirdNavigationController,
      window: UIWindow,
      sceneContext: SceneNavigationContext
    ) throws {
      let pushedBsky = tabBar.destinationFactory.makeViewController(
        for: .destination(.conversation("bsky-shell-convo")),
        pathBinding: sceneContext.navigationManager.pathBinding(for: AppNavigationManager.chatTabIndex)
      )
      nav.pushViewController(pushedBsky, animated: false)
      window.layoutIfNeeded()
      #expect(tabBar.isTabBarHidden)
      let bskyContainer = try #require(pushedBsky as? AgeProtectedContainerViewController)
      let bskyVC = try #require(bskyContainer.unwrappedContentController as? BlueskyConversationViewController)
      #expect(bskyVC.view.bounds.size == window.bounds.size)

      nav.popToRootViewController(animated: false)
      #expect(!tabBar.isTabBarHidden)
    }

    private func assertMLSPush(
      convoID: String,
      tabBar: CatbirdMainTabBarController,
      nav: CatbirdNavigationController,
      window: UIWindow,
      sceneContext: SceneNavigationContext
    ) async throws {
      let pushedMLS = tabBar.destinationFactory.makeViewController(
        for: .destination(.mlsConversation(convoID)),
        pathBinding: sceneContext.navigationManager.pathBinding(for: AppNavigationManager.chatTabIndex)
      )
      nav.pushViewController(pushedMLS, animated: false)
      window.layoutIfNeeded()
      #expect(tabBar.isTabBarHidden)
      let mlsContainer = try #require(pushedMLS as? AgeProtectedContainerViewController)
      let mlsVC = try #require(mlsContainer.unwrappedContentController as? MLSConversationViewController)
      for _ in 0..<40 where mlsVC.collectionViewController == nil {
        try await Task.sleep(for: .milliseconds(10))
      }
      window.layoutIfNeeded()
      let mlsChatVC = try #require(mlsVC.collectionViewController)
      #expect(mlsChatVC.parent === mlsVC)
      #expect(mlsVC.view.bounds.size == window.bounds.size)
      #expect(mlsChatVC.view.bounds.size == window.bounds.size)
    }
  }
#endif
