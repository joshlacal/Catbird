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
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment
    ) -> UIViewController? {
      switch route {
      case .destination(let destination):
        switch destination {
        case .profile(let did):
          return ProfileViewController(
            did: did,
            isProfileTabRoot: false,
            appState: appState,
            appStateManager: appStateManager,
            sceneContext: sceneContext,
            shellEnvironment: shellEnvironment,
            pathBinding: pathBinding
          )
        case .bookmarks:
          return BookmarksViewController(
            appState: appState,
            appStateManager: appStateManager,
            sceneContext: sceneContext,
            shellEnvironment: shellEnvironment,
            pathBinding: pathBinding
          )
        case .hashtag(let tag):
          return HashtagViewController(
            tag: tag,
            appState: appState,
            appStateManager: appStateManager,
            sceneContext: sceneContext,
            shellEnvironment: shellEnvironment,
            pathBinding: pathBinding
          )
        case .topic(let topic):
          return TopicFeedViewController(
            topic: topic,
            appState: appState,
            appStateManager: appStateManager,
            sceneContext: sceneContext,
            shellEnvironment: shellEnvironment,
            pathBinding: pathBinding
          )
        case .postQuotes(let postURI):
          return QuotesViewController(
            postURI: postURI,
            appState: appState,
            appStateManager: appStateManager,
            sceneContext: sceneContext,
            shellEnvironment: shellEnvironment,
            pathBinding: pathBinding
          )
        case .notificationActivity(let postURIs):
          return NotificationsActivityListViewController(
            postURIs: postURIs,
            appState: appState,
            appStateManager: appStateManager,
            sceneContext: sceneContext,
            shellEnvironment: shellEnvironment,
            pathBinding: pathBinding
          )
        case .list(let uri), .listFeed(let uri):
          return ListDetailViewController(
            listURIString: uri.uriString(),
            appState: appState,
            appStateManager: appStateManager,
            sceneContext: sceneContext,
            shellEnvironment: shellEnvironment,
            pathBinding: pathBinding
          )
        case .starterPack(let uri):
          return StarterPackViewController(
            uri: uri,
            appState: appState,
            appStateManager: appStateManager,
            sceneContext: sceneContext,
            shellEnvironment: shellEnvironment,
            pathBinding: pathBinding
          )
        case .starterPackShort(let code):
          return StarterPackViewController(
            shortCode: code,
            appState: appState,
            appStateManager: appStateManager,
            sceneContext: sceneContext,
            shellEnvironment: shellEnvironment,
            pathBinding: pathBinding
          )
        default:
          return nil
        }

      case .profile(let profileDestination):
        switch profileDestination {
        case .section(let tab, let did, let viewModel):
          return ProfileSectionViewController(
            tab: tab,
            did: did,
            profileViewModel: viewModel,
            appState: appState,
            appStateManager: appStateManager,
            sceneContext: sceneContext,
            shellEnvironment: shellEnvironment,
            pathBinding: pathBinding
          )
        default:
          return nil
        }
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
