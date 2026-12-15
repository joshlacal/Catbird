#if os(iOS)
  import SwiftUI
  import UIKit

  /// Maps every `CatbirdRoute` case to its UIKit view controller or leaf `CatbirdHostingController`.
  /// Non-settings routes are wrapped in `AgeProtectedContainerViewController` so UIKit collections
  /// mount directly without an outer SwiftUI wrapper when age access is allowed.
  @MainActor
  final class CatbirdDestinationViewControllerFactory {
    var appState: AppState
    let appStateManager: AppStateManager
    var sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    private let onSettingsRoute: @MainActor (SettingsRoute) -> Void

    init(
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      onSettingsRoute: @escaping @MainActor (SettingsRoute) -> Void = { _ in }
    ) {
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.shellEnvironment = shellEnvironment
      self.onSettingsRoute = onSettingsRoute
    }

    func updateAccount(appState: AppState, sceneContext: SceneNavigationContext) {
      self.appState = appState
      self.sceneContext = sceneContext
    }

    static func ageRestriction(
      for route: CatbirdRoute
    ) -> (operation: AgeRestrictedOperation, safetyTarget: String?)? {
      switch route {
      case .destination(let destination):
        switch destination {
        case .settings:
          return nil
        case .conversation, .mlsConversation, .chatTab:
          return (.directMessaging, nil)
        case .profile(let actor):
          return (.generalContent, actor)
        case .post(let uri):
          return (.generalContent, uri.uriString())
        default:
          return (.generalContent, nil)
        }
      case .profile:
        return (.generalContent, nil)
      }
    }

    func makeViewController(
      for route: CatbirdRoute,
      pathBinding: Binding<CatbirdNavigationPath>
    ) -> UIViewController {
      switch route {
      case .destination(.settings(let settingsRoute)):
        self.onSettingsRoute(settingsRoute)
        return UIViewController()
      case .destination(.conversation(let convoId)):
        return self.makeBlueskyConversationController(convoId: convoId)
      case .destination(.mlsConversation(let convoId)):
        return self.makeMLSConversationController(convoId: convoId)
      default:
        break
      }

      if let directController = self.makeDirectFeedOrThreadController(for: route, pathBinding: pathBinding) {
        return directController
      }

      let restriction = Self.ageRestriction(for: route) ?? (.generalContent, nil)
      let hidesBottomBar = Self.hidesBottomBarWhenPushed(for: route)
      let capturedAppState = self.appState
      let capturedManager = self.appStateManager
      let capturedSceneContext = self.sceneContext
      let capturedEnv = self.shellEnvironment

      let container = AgeProtectedContainerViewController(
        operation: restriction.operation,
        safetyTarget: restriction.safetyTarget,
        appState: capturedAppState,
        appStateManager: capturedManager,
        sceneContext: capturedSceneContext,
        shellEnvironment: capturedEnv,
        makeContentController: {
          if let directController = self.makePostListScreenContentController(
            for: route,
            pathBinding: pathBinding,
            appState: capturedAppState,
            appStateManager: capturedManager,
            sceneContext: capturedSceneContext,
            shellEnvironment: capturedEnv
          ) {
            directController.hidesBottomBarWhenPushed = hidesBottomBar
            return directController
          }
          let hosted = CatbirdHostingController(
            appState: capturedAppState,
            appStateManager: capturedManager,
            sceneContext: capturedSceneContext,
            shellEnvironment: capturedEnv,
            rootView: NavigationHandler.viewForRoute(
              route,
              path: pathBinding,
              appState: capturedAppState
            )
          )
          hosted.hidesBottomBarWhenPushed = hidesBottomBar
          return hosted
        }
      )

      container.hidesBottomBarWhenPushed = hidesBottomBar
      if case .destination(let destination) = route {
        container.navigationItem.title = NavigationHandler.titleForDestination(destination)
      }
      return container
    }

    private static func hidesBottomBarWhenPushed(for route: CatbirdRoute) -> Bool {
      switch route {
      case .destination(.conversation), .destination(.mlsConversation):
        return true
      default:
        return false
      }
    }
  }
#endif
