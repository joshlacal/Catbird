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
        return self.makeTimelineFeedController(pathBinding: pathBinding)
      case .destination(.feed(let uri)):
        return self.makeCustomFeedController(uri: uri, pathBinding: pathBinding)
      case .destination(.post(let uri)):
        return self.makePostThreadController(uri: uri, pathBinding: pathBinding)
      case .destination(.circlePost(let uri, let circle)) where self.appState.circlesEnabled:
        return self.makeCirclePostThreadController(uri: uri, circle: circle, pathBinding: pathBinding)
      default:
        return nil
      }
    }

    private func makeTimelineFeedController(
      pathBinding: Binding<CatbirdNavigationPath>
    ) -> UIViewController {
      let dependencies = self.currentDependencies
      let container = self.makeGeneralAgeContainer(dependencies: dependencies) {
        FeedScreenViewController(
          fetchType: .timeline,
          appState: dependencies.appState,
          appStateManager: dependencies.appStateManager,
          sceneContext: dependencies.sceneContext,
          shellEnvironment: dependencies.shellEnvironment,
          pathBinding: pathBinding
        )
      }
      container.navigationItem.title = NavigationHandler.titleForDestination(.timeline)
      container.navigationItem.largeTitleDisplayMode = .always
      return container
    }

    private func makeCustomFeedController(
      uri: ATProtocolURI,
      pathBinding: Binding<CatbirdNavigationPath>
    ) -> UIViewController {
      let feedURI = uri.uriString()
      let cachedGenerator = self.appState.feedGeneratorInfoCache.generator(for: feedURI)
      let placeholder = self.appState.feedGeneratorInfoCache.placeholder(for: feedURI)
      let initialTitle = cachedGenerator?.displayName ?? placeholder?.displayName
      let initialDescription = cachedGenerator?.description ?? placeholder?.description
      let dependencies = self.currentDependencies
      let container = self.makeGeneralAgeContainer(dependencies: dependencies) {
        FeedScreenViewController(
          fetchType: .feed(uri),
          appState: dependencies.appState,
          appStateManager: dependencies.appStateManager,
          sceneContext: dependencies.sceneContext,
          shellEnvironment: dependencies.shellEnvironment,
          pathBinding: pathBinding,
          initialGenerator: cachedGenerator,
          initialTitle: initialTitle,
          initialDescription: initialDescription
        )
      }
      container.navigationItem.title = initialTitle ?? NavigationHandler.titleForDestination(.feed(uri))
      container.navigationItem.largeTitleDisplayMode = .always
      return container
    }

    private func makePostThreadController(
      uri: ATProtocolURI,
      pathBinding: Binding<CatbirdNavigationPath>
    ) -> UIViewController {
      let dependencies = self.currentDependencies
      let container = self.makeGeneralAgeContainer(
        safetyTarget: uri.uriString(),
        dependencies: dependencies
      ) {
        ThreadViewController(
          appState: dependencies.appState,
          sceneContext: dependencies.sceneContext,
          postURI: uri,
          path: pathBinding,
          visibilityContext: .public
        )
      }
      container.navigationItem.title = NavigationHandler.titleForDestination(.post(uri))
      container.navigationItem.largeTitleDisplayMode = .never
      return container
    }

    private func makeCirclePostThreadController(
      uri: ATProtocolURI,
      circle: CircleSummary,
      pathBinding: Binding<CatbirdNavigationPath>
    ) -> UIViewController {
      let dependencies = self.currentDependencies
      let container = self.makeGeneralAgeContainer(dependencies: dependencies) {
        ThreadViewController(
          appState: dependencies.appState,
          sceneContext: dependencies.sceneContext,
          postURI: uri,
          path: pathBinding,
          visibilityContext: .circle(circle)
        )
      }
      container.navigationItem.title = circle.name
      container.navigationItem.largeTitleDisplayMode = .never
      return container
    }

    private func makeGeneralAgeContainer(
      safetyTarget: String? = nil,
      dependencies: DestinationDependencies,
      makeContentController: @escaping @MainActor () -> UIViewController
    ) -> AgeProtectedContainerViewController {
      AgeProtectedContainerViewController(
        operation: .generalContent,
        safetyTarget: safetyTarget,
        appState: dependencies.appState,
        appStateManager: dependencies.appStateManager,
        sceneContext: dependencies.sceneContext,
        shellEnvironment: dependencies.shellEnvironment,
        makeContentController: makeContentController
      )
    }
  }
#endif
