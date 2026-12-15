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
        default:
          return nil
        }

      case .profile:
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
