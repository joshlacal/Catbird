#if os(iOS)
  import SwiftUI
  import UIKit

  extension CatbirdDestinationViewControllerFactory {
    /// Returns a direct UIKit `UIViewController` for `route` when handled by Phase 6
    /// unwrapped collection screens (`ProfileViewController` and the 8 secondary screens),
    /// or `nil` to fall back to other factory branches / `CatbirdHostingController`.
    func makePostListScreenContentController(
      for route: CatbirdRoute,
      pathBinding: Binding<CatbirdNavigationPath>,
      dependencies: DestinationDependencies
    ) -> UIViewController? {
      switch route {
      case .destination(let destination):
        return self.makeDestinationPostListController(
          for: destination,
          pathBinding: pathBinding,
          dependencies: dependencies
        )
      case .profile(let profileDestination):
        return self.makeProfileSectionController(
          for: profileDestination,
          pathBinding: pathBinding,
          dependencies: dependencies
        )
      }
    }

    private func makeDestinationPostListController(
      for destination: NavigationDestination,
      pathBinding: Binding<CatbirdNavigationPath>,
      dependencies: DestinationDependencies
    ) -> UIViewController? {
      switch destination {
      case .profile(let did):
        return ProfileViewController(
          did: did,
          isProfileTabRoot: false,
          appState: dependencies.appState,
          appStateManager: dependencies.appStateManager,
          sceneContext: dependencies.sceneContext,
          shellEnvironment: dependencies.shellEnvironment,
          pathBinding: pathBinding
        )
      case .bookmarks:
        return BookmarksViewController(
          appState: dependencies.appState,
          appStateManager: dependencies.appStateManager,
          sceneContext: dependencies.sceneContext,
          shellEnvironment: dependencies.shellEnvironment,
          pathBinding: pathBinding
        )
      case .hashtag(let tag):
        return HashtagViewController(
          tag: tag,
          appState: dependencies.appState,
          appStateManager: dependencies.appStateManager,
          sceneContext: dependencies.sceneContext,
          shellEnvironment: dependencies.shellEnvironment,
          pathBinding: pathBinding
        )
      case .topic(let topic):
        return TopicFeedViewController(
          topic: topic,
          appState: dependencies.appState,
          appStateManager: dependencies.appStateManager,
          sceneContext: dependencies.sceneContext,
          shellEnvironment: dependencies.shellEnvironment,
          pathBinding: pathBinding
        )
      default:
        return self.makeSecondaryPostListController(
          for: destination,
          pathBinding: pathBinding,
          dependencies: dependencies
        )
      }
    }

    private func makeSecondaryPostListController(
      for destination: NavigationDestination,
      pathBinding: Binding<CatbirdNavigationPath>,
      dependencies: DestinationDependencies
    ) -> UIViewController? {
      switch destination {
      case .postQuotes(let postURI):
        return QuotesViewController(
          postURI: postURI,
          appState: dependencies.appState,
          appStateManager: dependencies.appStateManager,
          sceneContext: dependencies.sceneContext,
          shellEnvironment: dependencies.shellEnvironment,
          pathBinding: pathBinding
        )
      case .notificationActivity(let postURIs):
        return NotificationsActivityListViewController(
          postURIs: postURIs,
          appState: dependencies.appState,
          appStateManager: dependencies.appStateManager,
          sceneContext: dependencies.sceneContext,
          shellEnvironment: dependencies.shellEnvironment,
          pathBinding: pathBinding
        )
      case .list(let uri), .listFeed(let uri):
        return ListDetailViewController(
          listURIString: uri.uriString(),
          appState: dependencies.appState,
          appStateManager: dependencies.appStateManager,
          sceneContext: dependencies.sceneContext,
          shellEnvironment: dependencies.shellEnvironment,
          pathBinding: pathBinding
        )
      case .starterPack(let uri):
        return StarterPackViewController(
          uri: uri,
          appState: dependencies.appState,
          appStateManager: dependencies.appStateManager,
          sceneContext: dependencies.sceneContext,
          shellEnvironment: dependencies.shellEnvironment,
          pathBinding: pathBinding
        )
      case .starterPackShort(let code):
        return StarterPackViewController(
          shortCode: code,
          appState: dependencies.appState,
          appStateManager: dependencies.appStateManager,
          sceneContext: dependencies.sceneContext,
          shellEnvironment: dependencies.shellEnvironment,
          pathBinding: pathBinding
        )
      default:
        return nil
      }
    }

    private func makeProfileSectionController(
      for profileDestination: ProfileNavigationDestination,
      pathBinding: Binding<CatbirdNavigationPath>,
      dependencies: DestinationDependencies
    ) -> UIViewController? {
      switch profileDestination {
      case .section(let tab, let did, let viewModel):
        return ProfileSectionViewController(
          tab: tab,
          did: did,
          profileViewModel: viewModel,
          appState: dependencies.appState,
          appStateManager: dependencies.appStateManager,
          sceneContext: dependencies.sceneContext,
          shellEnvironment: dependencies.shellEnvironment,
          pathBinding: pathBinding
        )
      default:
        return nil
      }
    }
  }

  extension UIViewController {
    /// Walks the parent view-controller chain to locate an enclosing `CatbirdAdaptiveSplitController`.
    var catbirdAdaptiveSplitController: CatbirdAdaptiveSplitController? {
      var cursor: UIViewController? = self.parent
      while let current = cursor {
        if let split = current as? CatbirdAdaptiveSplitController {
          return split
        }
        cursor = current.parent
      }
      return nil
    }
  }
#endif
