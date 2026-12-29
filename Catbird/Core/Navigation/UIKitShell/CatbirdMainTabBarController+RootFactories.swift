#if os(iOS)
  import CatbirdShared
  import Observation
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - Split & Root Factories

  extension CatbirdMainTabBarController {
    func makeTabSplitController(
      tabIndex: Int,
      rootViewController: UIViewController
    ) -> CatbirdAdaptiveSplitController {
      let split = CatbirdAdaptiveSplitController(
        policy: .wideAdaptive(),
        primaryRootViewController: rootViewController,
        shellEnvironment: self.shellEnvironment,
        dockedThreadState: self.sceneContext.dockedThreadState,
        makeViewController: { [weak self] route in
          guard let self else { return UIViewController() }
          return self.destinationFactory.makeViewController(
            for: route,
            pathBinding: self.sceneContext.navigationManager.pathBinding(for: tabIndex)
          )
        },
        makeDetailViewController: { [weak self] route, detailBinding in
          guard let self else { return UIViewController() }
          return self.destinationFactory.makeViewController(
            for: route,
            pathBinding: detailBinding
          )
        },
        onRoutesChanged: { [weak self] updated in
          self?.sceneContext.navigationManager.setRoutes(updated, for: tabIndex)
        }
      )
      split.onHidesBottomBarChanged = { [weak self] _ in
        self?.updateTabBarVisibility(animated: true)
      }
      split.onPinStateChanged = { [weak self] in
        self?.syncActiveSplitSceneCapabilities()
      }
      return split
    }

    func makeSidebarSplitController(
      slot: SidebarRouteSlot,
      rootViewController: UIViewController
    ) -> CatbirdAdaptiveSplitController {
      let split = CatbirdAdaptiveSplitController(
        policy: .wideAdaptive(),
        primaryRootViewController: rootViewController,
        shellEnvironment: self.shellEnvironment,
        dockedThreadState: self.sceneContext.dockedThreadState,
        makeViewController: { [weak self] route in
          guard let self else { return UIViewController() }
          return self.destinationFactory.makeViewController(for: route, pathBinding: slot.pathBinding)
        },
        makeDetailViewController: { [weak self] route, detailBinding in
          guard let self else { return UIViewController() }
          return self.destinationFactory.makeViewController(for: route, pathBinding: detailBinding)
        },
        onRoutesChanged: { [weak slot] updated in slot?.path = CatbirdNavigationPath(updated) }
      )
      split.onHidesBottomBarChanged = { [weak self] _ in
        self?.updateTabBarVisibility(animated: true)
      }
      split.onPinStateChanged = { [weak self] in
        self?.syncActiveSplitSceneCapabilities()
      }
      let observerKey = ObjectIdentifier(slot)
      self.sidebarSlotObservers[observerKey]?.stopObserving()
      self.sidebarSlotObservers[observerKey] = UIKitStateObserver(
        observing: slot,
        tracking: { _ = $0.path.routes },
        onChange: { [weak split] observed in split?.apply(routes: observed.path.routes, animated: true) }
      )
      return split
    }

    func makeHomeRootController() -> UIViewController {
      let capturedAppState = self.appState
      let capturedManager = self.appStateManager
      let capturedSceneContext = self.sceneContext
      let capturedEnv = self.shellEnvironment
      let capturedFeedState = self.feedSelectionState
      let pathBinding = capturedSceneContext.navigationManager.pathBinding(for: 0)
      let container = AgeProtectedContainerViewController(
        operation: .generalContent,
        appState: capturedAppState,
        appStateManager: capturedManager,
        sceneContext: capturedSceneContext,
        shellEnvironment: capturedEnv,
        makeContentController: { [weak self] in
          HomeFeedViewController(
            appState: capturedAppState,
            appStateManager: capturedManager,
            sceneContext: capturedSceneContext,
            shellEnvironment: capturedEnv,
            feedState: capturedFeedState,
            navigationPath: pathBinding,
            onOpenDrawer: { [weak self] in
              self?.onDrawerOpenRequested?(true)
            }
          )
        }
      )
      container.navigationItem.title = capturedFeedState.currentFeedName
      container.navigationItem.largeTitleDisplayMode = .always
      return container
    }

    func makeNotificationsRootController() -> UIViewController {
      CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: NotificationsTabRootView(appState: self.appState)
      )
    }

    func makeProfileRootController() -> UIViewController {
      let capturedAppState = self.appState
      let capturedManager = self.appStateManager
      let capturedSceneContext = self.sceneContext
      let capturedEnv = self.shellEnvironment
      let pathBinding = self.sceneContext.navigationManager.pathBinding(for: 3)
      return AgeProtectedContainerViewController(
        operation: .generalContent,
        appState: capturedAppState,
        appStateManager: capturedManager,
        sceneContext: capturedSceneContext,
        shellEnvironment: capturedEnv,
        makeContentController: {
          ProfileViewController(
            did: nil,
            isProfileTabRoot: true,
            appState: capturedAppState,
            appStateManager: capturedManager,
            sceneContext: capturedSceneContext,
            shellEnvironment: capturedEnv,
            pathBinding: pathBinding
          )
        }
      )
    }

    func makeSearchRootController() -> UIViewController {
      let capturedAppState = self.appState
      let capturedManager = self.appStateManager
      let capturedSceneContext = self.sceneContext
      let capturedEnv = self.shellEnvironment
      let pathBinding = self.sceneContext.navigationManager.pathBinding(for: 1)
      let container = AgeProtectedContainerViewController(
        operation: .generalContent,
        appState: capturedAppState,
        appStateManager: capturedManager,
        sceneContext: capturedSceneContext,
        shellEnvironment: capturedEnv,
        makeContentController: {
          SearchViewController(
            appState: capturedAppState,
            appStateManager: capturedManager,
            sceneContext: capturedSceneContext,
            shellEnvironment: capturedEnv,
            pathBinding: pathBinding
          )
        }
      )
      container.loadViewIfNeeded()
      return container
    }

    func makeMessagesRootController() -> UIViewController {
      let chatListHost = ChatListHostViewController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment
      )
      let protectedRoot = AgeProtectedContainerViewController(
        operation: .directMessaging,
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        contentController: chatListHost
      )
      let placeholder = EmptyConversationViewController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment
      )
      let split = CatbirdAdaptiveSplitController(
        policy: .regularSplit(),
        primaryRootViewController: protectedRoot,
        detailPlaceholderViewController: placeholder,
        shellEnvironment: self.shellEnvironment,
        makeViewController: { [weak self, weak chatListHost] route in
          if let prebuilt = chatListHost?.controllerForCompactRoute(route) {
            return prebuilt
          }
          guard let self else { return UIViewController() }
          return self.destinationFactory.makeViewController(
            for: route,
            pathBinding: self.sceneContext.navigationManager.pathBinding(
              for: AppNavigationManager.chatTabIndex
            )
          )
        },
        onRoutesChanged: { [weak chatListHost] updated in
          chatListHost?.handleSplitRoutesChanged(updated)
        }
      )
      chatListHost.splitController = split
      split.onHidesBottomBarChanged = { [weak self] _ in
        self?.updateTabBarVisibility(animated: true)
      }
      return split
    }

    func makeLibraryRootController(
      kind: IPadSidebarLibraryRootView.Kind,
      slot: SidebarRouteSlot
    ) -> UIViewController {
      let capturedAppState = self.appState
      let capturedManager = self.appStateManager
      let capturedSceneContext = self.sceneContext
      let capturedEnv = self.shellEnvironment
      let makeHosted: @MainActor () -> UIViewController = {
        CatbirdHostingController(
          appState: capturedAppState,
          appStateManager: capturedManager,
          sceneContext: capturedSceneContext,
          shellEnvironment: capturedEnv,
          rootView: AnyView(IPadSidebarLibraryRootView(kind: kind, slot: slot))
        )
      }
      guard kind == .bookmarks else { return makeHosted() }
      // Saved posts stay behind the UIKit age gate, as they were with the native screen.
      return AgeProtectedContainerViewController(
        operation: .generalContent,
        appState: capturedAppState,
        appStateManager: capturedManager,
        sceneContext: capturedSceneContext,
        shellEnvironment: capturedEnv,
        makeContentController: makeHosted
      )
    }

    func makeSidebarFeedRootController(
      entry: IPadSidebarFeedEntry,
      slot: SidebarRouteSlot
    ) -> UIViewController {
      let capturedAppState = self.appState
      let capturedManager = self.appStateManager
      let capturedSceneContext = self.sceneContext
      let capturedEnv = self.shellEnvironment
      let pathBinding = slot.pathBinding
      let cachedGenerator: AppBskyFeedDefs.GeneratorView?
      let initialTitle: String
      let initialDescription: String?
      if case .feed(let uri) = entry.fetchType {
        let feedURI = uri.uriString()
        cachedGenerator = capturedAppState.feedGeneratorInfoCache.generator(for: feedURI)
        let placeholder = capturedAppState.feedGeneratorInfoCache.placeholder(for: feedURI)
        let cachedTitle = cachedGenerator?.displayName
        initialTitle = (cachedTitle?.isEmpty == false ? cachedTitle : nil) ?? placeholder?.displayName ?? entry.title
        initialDescription = cachedGenerator?.description ?? placeholder?.description
      } else {
        cachedGenerator = nil
        initialTitle = entry.title
        initialDescription = nil
      }
      let container = AgeProtectedContainerViewController(
        operation: .generalContent,
        appState: capturedAppState,
        appStateManager: capturedManager,
        sceneContext: capturedSceneContext,
        shellEnvironment: capturedEnv,
        makeContentController: {
          FeedScreenViewController(
            fetchType: entry.fetchType,
            appState: capturedAppState,
            appStateManager: capturedManager,
            sceneContext: capturedSceneContext,
            shellEnvironment: capturedEnv,
            pathBinding: pathBinding,
            initialGenerator: cachedGenerator,
            initialTitle: initialTitle,
            initialDescription: initialDescription,
            showsComposeFAB: true,
            showsSettingsAvatar: true
          )
        }
      )
      container.navigationItem.title = initialTitle
      container.navigationItem.largeTitleDisplayMode = .always
      return container
    }
  }
#endif
