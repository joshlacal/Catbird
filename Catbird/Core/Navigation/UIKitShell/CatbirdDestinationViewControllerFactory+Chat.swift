#if os(iOS)
  import UIKit

  extension CatbirdDestinationViewControllerFactory {
    /// Builds the direct UIKit Bluesky DM controller wrapped in `AgeProtectedContainerViewController`
    /// with `hidesBottomBarWhenPushed = true`.
    func makeBlueskyConversationController(
      convoId: String,
      isChatTabSelection: Bool = false
    ) -> UIViewController {
      let capturedAppState = self.appState
      let capturedManager = self.appStateManager
      let capturedSceneContext = self.sceneContext
      let capturedEnv = self.shellEnvironment

      let container = AgeProtectedContainerViewController(
        operation: .directMessaging,
        appState: capturedAppState,
        appStateManager: capturedManager,
        sceneContext: capturedSceneContext,
        shellEnvironment: capturedEnv,
        makeContentController: {
          let controller = BlueskyConversationViewController(
            convoId: convoId,
            appState: capturedAppState,
            appStateManager: capturedManager,
            sceneContext: capturedSceneContext,
            shellEnvironment: capturedEnv,
            isChatTabSelection: isChatTabSelection
          )
          controller.hidesBottomBarWhenPushed = true
          return controller
        }
      )
      container.hidesBottomBarWhenPushed = true
      return container
    }

    /// Builds the direct UIKit MLS conversation (or direct one-to-one draft) controller wrapped in
    /// `AgeProtectedContainerViewController` with `hidesBottomBarWhenPushed = true`.
    func makeMLSConversationController(convoId: String) -> UIViewController {
      let capturedAppState = self.appState
      let capturedManager = self.appStateManager
      let capturedSceneContext = self.sceneContext
      let capturedEnv = self.shellEnvironment

      let container = AgeProtectedContainerViewController(
        operation: .directMessaging,
        appState: capturedAppState,
        appStateManager: capturedManager,
        sceneContext: capturedSceneContext,
        shellEnvironment: capturedEnv,
        makeContentController: {
          if let recipientDID = MLSDirectDraftRoute.recipientDID(fromSelectionID: convoId) {
            let draftController = DirectChatDraftViewController(
              recipientDID: recipientDID,
              appState: capturedAppState,
              appStateManager: capturedManager,
              sceneContext: capturedSceneContext,
              shellEnvironment: capturedEnv,
              onOpenConversation: { kind, createdConversationID in
                let nextDestination: NavigationDestination =
                  kind == .encrypted
                  ? .mlsConversation(createdConversationID)
                  : .conversation(createdConversationID)
                capturedSceneContext.navigationManager.navigate(
                  to: nextDestination,
                  in: AppNavigationManager.chatTabIndex
                )
              }
            )
            draftController.hidesBottomBarWhenPushed = true
            return draftController
          }

          let controller = MLSConversationViewController(
            conversationId: convoId,
            appState: capturedAppState,
            appStateManager: capturedManager,
            sceneContext: capturedSceneContext,
            shellEnvironment: capturedEnv
          )
          controller.hidesBottomBarWhenPushed = true
          return controller
        }
      )
      container.hidesBottomBarWhenPushed = true
      return container
    }
  }
#endif
