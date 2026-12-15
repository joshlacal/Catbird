#if os(iOS)
  import Petrel
  import SwiftUI
  import UIKit

  extension CatbirdDestinationViewControllerFactory {
    /// Returns a direct UIKit controller for Feed/Thread routes owned by Wave 3 Feed/Thread,
    /// wrapped in `AgeProtectedContainerViewController`, or `nil` to fall back to the default factory.
    func makeDirectFeedOrThreadController(
      for route: CatbirdRoute,
      pathBinding: Binding<CatbirdNavigationPath>
    ) -> UIViewController? {
      switch route {
      case .destination(.timeline):
        let capturedAppState = self.appState
        let capturedManager = self.appStateManager
        let capturedSceneContext = self.sceneContext
        let capturedEnv = self.shellEnvironment
        let container = AgeProtectedContainerViewController(
          operation: .generalContent,
          safetyTarget: nil,
          appState: capturedAppState,
          appStateManager: capturedManager,
          sceneContext: capturedSceneContext,
          shellEnvironment: capturedEnv,
          makeContentController: {
            FeedScreenViewController(
              fetchType: .timeline,
              appState: capturedAppState,
              appStateManager: capturedManager,
              sceneContext: capturedSceneContext,
              shellEnvironment: capturedEnv,
              pathBinding: pathBinding
            )
          }
        )
        container.navigationItem.title = NavigationHandler.titleForDestination(.timeline)
        container.navigationItem.largeTitleDisplayMode = .always
        return container

      case .destination(.feed(let uri)):
        let feedURI = uri.uriString()
        let cachedGenerator = self.appState.feedGeneratorInfoCache.generator(for: feedURI)
        let placeholder = self.appState.feedGeneratorInfoCache.placeholder(for: feedURI)
        let initialTitle = cachedGenerator?.displayName ?? placeholder?.displayName
        let initialDescription = cachedGenerator?.description ?? placeholder?.description
        let capturedAppState = self.appState
        let capturedManager = self.appStateManager
        let capturedSceneContext = self.sceneContext
        let capturedEnv = self.shellEnvironment
        let container = AgeProtectedContainerViewController(
          operation: .generalContent,
          safetyTarget: nil,
          appState: capturedAppState,
          appStateManager: capturedManager,
          sceneContext: capturedSceneContext,
          shellEnvironment: capturedEnv,
          makeContentController: {
            FeedScreenViewController(
              fetchType: .feed(uri),
              appState: capturedAppState,
              appStateManager: capturedManager,
              sceneContext: capturedSceneContext,
              shellEnvironment: capturedEnv,
              pathBinding: pathBinding,
              initialGenerator: cachedGenerator,
              initialTitle: initialTitle,
              initialDescription: initialDescription
            )
          }
        )
        container.navigationItem.title = initialTitle ?? NavigationHandler.titleForDestination(.feed(uri))
        container.navigationItem.largeTitleDisplayMode = .always
        return container

      case .destination(.post(let uri)):
        let capturedAppState = self.appState
        let capturedManager = self.appStateManager
        let capturedSceneContext = self.sceneContext
        let capturedEnv = self.shellEnvironment
        let container = AgeProtectedContainerViewController(
          operation: .generalContent,
          safetyTarget: uri.uriString(),
          appState: capturedAppState,
          appStateManager: capturedManager,
          sceneContext: capturedSceneContext,
          shellEnvironment: capturedEnv,
          makeContentController: {
            ThreadViewController(
              appState: capturedAppState,
              sceneContext: capturedSceneContext,
              postURI: uri,
              path: pathBinding,
              visibilityContext: .public
            )
          }
        )
        container.navigationItem.title = NavigationHandler.titleForDestination(.post(uri))
        container.navigationItem.largeTitleDisplayMode = .never
        return container

      case .destination(.circlePost(let uri, let circle)) where self.appState.circlesEnabled:
        let capturedAppState = self.appState
        let capturedManager = self.appStateManager
        let capturedSceneContext = self.sceneContext
        let capturedEnv = self.shellEnvironment
        let container = AgeProtectedContainerViewController(
          operation: .generalContent,
          safetyTarget: nil,
          appState: capturedAppState,
          appStateManager: capturedManager,
          sceneContext: capturedSceneContext,
          shellEnvironment: capturedEnv,
          makeContentController: {
            ThreadViewController(
              appState: capturedAppState,
              sceneContext: capturedSceneContext,
              postURI: uri,
              path: pathBinding,
              visibilityContext: .circle(circle)
            )
          }
        )
        container.navigationItem.title = circle.name
        container.navigationItem.largeTitleDisplayMode = .never
        return container

      default:
        return nil
      }
    }
  }
#endif
