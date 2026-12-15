#if os(iOS)
  import CatbirdShared
  import Observation
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - Tab & Sidebar Construction

  extension CatbirdMainTabBarController {
    func buildTabControllers() {
      self.homeSplitController = self.makeTabSplitController(
        tabIndex: 0, rootViewController: self.makeHomeRootController()
      )
      self.homeSplitController.onIsRootChanged = { [weak self] isRoot in
        guard let self else { return }
        if self.feedSelectionState.isRootView != isRoot {
          self.feedSelectionState.isRootView = isRoot
        }
        self.onHomeIsRootChanged?(isRoot)
      }
      self.notificationsSplitController = self.makeTabSplitController(
        tabIndex: 2, rootViewController: self.makeNotificationsRootController()
      )
      self.profileSplitController = self.makeTabSplitController(
        tabIndex: 3, rootViewController: self.makeProfileRootController()
      )
      self.messagesRootController = self.makeMessagesRootController()
      self.searchNavigationController = CatbirdNavigationController(
        rootViewController: self.makeSearchRootController(),
        makeViewController: { [weak self] route in
          guard let self else { return UIViewController() }
          return self.destinationFactory.makeViewController(
            for: route, pathBinding: self.sceneContext.navigationManager.pathBinding(for: 1)
          )
        },
        onRoutesChanged: { [weak self] updated in
          self?.sceneContext.navigationManager.setRoutes(updated, for: 1)
        }
      )
      self.searchNavigationController.onHidesBottomBarChanged = { [weak self] _ in
        self?.updateTabBarVisibility(animated: true)
      }
      self.bookmarksSplitController = self.makeSidebarSplitController(
        slot: self.bookmarksRouteSlot,
        rootViewController: self.makeLibraryRootController(kind: .bookmarks, slot: self.bookmarksRouteSlot)
      )
      self.listsSplitController = self.makeSidebarSplitController(
        slot: self.listsRouteSlot,
        rootViewController: self.makeLibraryRootController(kind: .lists, slot: self.listsRouteSlot)
      )
      self.circlesSplitController = self.makeSidebarSplitController(
        slot: self.circlesRouteSlot,
        rootViewController: self.makeLibraryRootController(kind: .circles, slot: self.circlesRouteSlot)
      )
    }

    func buildTabs() {
      self.buildRootTabs()
      self.buildLibraryTabs()
      self.rebuildLibraryAndSidebarTabs()
    }

    private func buildRootTabs() {
      self.homeTab = self.makePrimaryTab(
        title: String(localized: "Home", comment: "Home tab bar title."),
        image: "house", id: Self.homeTabIdentifier, accessibilityID: "tab_home"
      ) { [weak self] in self?.homeSplitController }

      self.notificationsTab = self.makePrimaryTab(
        title: String(localized: "Notifications", comment: "Notifications tab bar title."),
        image: "bell", id: Self.notificationsTabIdentifier, accessibilityID: "tab_notifications"
      ) { [weak self] in self?.notificationsSplitController }

      self.profileTab = self.makePrimaryTab(
        title: String(localized: "Profile", comment: "Profile sidebar tab title."),
        image: "person", id: Self.profileTabIdentifier, accessibilityID: "tab_profile", sidebarOnly: true
      ) { [weak self] in self?.profileSplitController }

      self.messagesTab = self.makePrimaryTab(
        title: String(localized: "Messages", comment: "Messages tab bar title."),
        image: "envelope", id: Self.messagesTabIdentifier, accessibilityID: "tab_messages"
      ) { [weak self] in self?.messagesRootController }

      self.searchTab = UISearchTab { [weak self] _ in
        self?.searchNavigationController ?? UIViewController()
      }
      self.searchTab.accessibilityIdentifier = "tab_search"
      _ = self.searchTab.viewController
    }

    private func buildLibraryTabs() {
      self.bookmarksTab = self.makePrimaryTab(
        title: String(localized: "Bookmarks", comment: "Sidebar Library item for Bookmarks."),
        image: "bookmark", id: Self.bookmarksTabIdentifier, sidebarOnly: true
      ) { [weak self] in self?.bookmarksSplitController }

      self.listsTab = self.makePrimaryTab(
        title: String(localized: "Lists & Packs", comment: "Sidebar Library item for Lists & Packs."),
        image: "list.bullet.rectangle", id: Self.listsTabIdentifier, sidebarOnly: true
      ) { [weak self] in self?.listsSplitController }

      self.circlesTab = self.makePrimaryTab(
        title: String(localized: "Circles", comment: "Sidebar Library item for Circles."),
        image: "person.2.circle", id: Self.circlesTabIdentifier, sidebarOnly: true
      ) { [weak self] in self?.circlesSplitController }

      self.libraryGroup = UITabGroup(
        title: String(
          localized: "Library",
          comment: "iPadOS sidebar section title for Bookmarks, Lists, and Circles."),
        image: UIImage(systemName: "books.vertical"),
        identifier: Self.libraryGroupIdentifier,
        children: self.currentLibraryChildren(),
        viewControllerProvider: nil
      )
      let libraryNav = UINavigationController()
      libraryNav.setNavigationBarHidden(true, animated: false)
      self.libraryGroup.managingNavigationController = libraryNav
      self.libraryGroup.sidebarAppearance = .rootSection
      self.libraryGroup.preferredPlacement = .sidebarOnly
    }

    private func makePrimaryTab(
      title: String, image: String, id: String, accessibilityID: String? = nil,
      sidebarOnly: Bool = false, controller: @escaping @MainActor () -> UIViewController?
    ) -> UITab {
      let tab = UITab(title: title, image: UIImage(systemName: image), identifier: id) { _ in
        controller() ?? UIViewController()
      }
      if sidebarOnly { tab.preferredPlacement = .sidebarOnly }
      if let accessibilityID { tab.accessibilityIdentifier = accessibilityID }
      _ = tab.viewController
      return tab
    }

    private func currentLibraryChildren() -> [UITab] {
      var children: [UITab] = [self.bookmarksTab, self.listsTab]
      if self.appState.circlesEnabled { children.append(self.circlesTab) }
      return children
    }

    func rebuildLibraryAndSidebarTabs() {
      let selectedIdentifier = self.selectedTab?.identifier
      self.libraryGroup.children = self.currentLibraryChildren()

      var nextFeedEntriesByID: [String: IPadSidebarFeedEntry] = [:]
      let pinnedTabs = self.makeSidebarFeedTabs(
        entries: self.sidebarFeedStore.pinnedEntries,
        identifierPrefix: Self.pinnedFeedTabIdentifier(for:),
        entryStore: &nextFeedEntriesByID
      )
      let savedTabs = self.makeSidebarFeedTabs(
        entries: self.sidebarFeedStore.savedEntries,
        identifierPrefix: Self.savedFeedTabIdentifier(for:),
        entryStore: &nextFeedEntriesByID
      )
      self.sidebarFeedEntriesByTabID = nextFeedEntriesByID

      self.pinnedGroup = self.makeSidebarSectionGroup(
        title: String(localized: "Pinned", comment: "iPadOS sidebar section title for pinned feeds."),
        identifier: Self.pinnedGroupIdentifier, children: pinnedTabs
      )
      self.savedGroup = self.makeSidebarSectionGroup(
        title: String(localized: "Saved", comment: "iPadOS sidebar section title for saved feeds."),
        identifier: Self.savedGroupIdentifier, children: savedTabs
      )

      var allTabs: [UITab] = [
        self.homeTab, self.notificationsTab, self.profileTab,
        self.messagesTab, self.searchTab, self.libraryGroup
      ]
      if let pinnedGroup = self.pinnedGroup { allTabs.append(pinnedGroup) }
      if let savedGroup = self.savedGroup { allTabs.append(savedGroup) }
      self.tabs = allTabs
      self.pruneObsoleteFeedSlots(activeKeys: Set(nextFeedEntriesByID.keys))

      if let selectedIdentifier, let matching = self.findTab(withIdentifier: selectedIdentifier),
        self.selectedTab !== matching
      {
        self.selectedTab = matching
      }
    }

    private func makeSidebarSectionGroup(
      title: String, identifier: String, children: [UITab]
    ) -> UITabGroup? {
      guard !children.isEmpty else { return nil }
      let group = UITabGroup(
        title: title, image: nil, identifier: identifier, children: children,
        viewControllerProvider: nil
      )
      let nav = UINavigationController()
      nav.setNavigationBarHidden(true, animated: false)
      group.managingNavigationController = nav
      group.sidebarAppearance = .rootSection
      group.preferredPlacement = .sidebarOnly
      return group
    }

    private func pruneObsoleteFeedSlots(activeKeys: Set<String>) {
      for obsoleteKey in self.feedRouteSlots.keys where !activeKeys.contains(obsoleteKey) {
        if let slot = self.feedRouteSlots.removeValue(forKey: obsoleteKey) {
          self.sidebarSlotObservers.removeValue(forKey: ObjectIdentifier(slot))?.stopObserving()
        }
        self.feedSplitControllers.removeValue(forKey: obsoleteKey)
      }
    }

    private func makeSidebarFeedTabs(
      entries: [IPadSidebarFeedEntry],
      identifierPrefix: (String) -> String,
      entryStore: inout [String: IPadSidebarFeedEntry]
    ) -> [UITab] {
      entries.map { entry in
        let tabIdentifier = identifierPrefix(entry.id)
        entryStore[tabIdentifier] = entry
        let slot = self.feedRouteSlots[tabIdentifier] ?? SidebarRouteSlot()
        self.feedRouteSlots[tabIdentifier] = slot
        let split =
          self.feedSplitControllers[tabIdentifier]
          ?? self.makeSidebarSplitController(
            slot: slot,
            rootViewController: self.makeSidebarFeedRootController(entry: entry, slot: slot)
          )
        self.feedSplitControllers[tabIdentifier] = split
        let tab = UITab(
          title: entry.title, image: UIImage(systemName: entry.systemImage), identifier: tabIdentifier
        ) { _ in split }
        tab.preferredPlacement = .sidebarOnly
        return tab
      }
    }
  }

  // MARK: - Split & Root Factories

  extension CatbirdMainTabBarController {
    func makeTabSplitController(
      tabIndex: Int, rootViewController: UIViewController
    ) -> CatbirdAdaptiveSplitController {
      let split = CatbirdAdaptiveSplitController(
        policy: .wideAdaptive(), primaryRootViewController: rootViewController,
        shellEnvironment: self.shellEnvironment,
        makeViewController: { [weak self] route in
          guard let self else { return UIViewController() }
          return self.destinationFactory.makeViewController(
            for: route, pathBinding: self.sceneContext.navigationManager.pathBinding(for: tabIndex)
          )
        },
        onRoutesChanged: { [weak self] updated in
          self?.sceneContext.navigationManager.setRoutes(updated, for: tabIndex)
        }
      )
      split.onHidesBottomBarChanged = { [weak self] _ in
        self?.updateTabBarVisibility(animated: true)
      }
      return split
    }

    func makeSidebarSplitController(
      slot: SidebarRouteSlot, rootViewController: UIViewController
    ) -> CatbirdAdaptiveSplitController {
      let split = CatbirdAdaptiveSplitController(
        policy: .wideAdaptive(), primaryRootViewController: rootViewController,
        shellEnvironment: self.shellEnvironment,
        makeViewController: { [weak self] route in
          guard let self else { return UIViewController() }
          return self.destinationFactory.makeViewController(for: route, pathBinding: slot.pathBinding)
        },
        onRoutesChanged: { [weak slot] updated in slot?.path = CatbirdNavigationPath(updated) }
      )
      split.onHidesBottomBarChanged = { [weak self] _ in
        self?.updateTabBarVisibility(animated: true)
      }
      let observerKey = ObjectIdentifier(slot)
      self.sidebarSlotObservers[observerKey]?.stopObserving()
      self.sidebarSlotObservers[observerKey] = UIKitStateObserver(
        observing: slot, tracking: { _ = $0.path.routes },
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
        appState: self.appState, appStateManager: self.appStateManager,
        sceneContext: self.sceneContext, shellEnvironment: self.shellEnvironment,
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
      kind: IPadSidebarLibraryRootView.Kind, slot: SidebarRouteSlot
    ) -> UIViewController {
      if kind == .bookmarks {
        let capturedAppState = self.appState
        let capturedManager = self.appStateManager
        let capturedSceneContext = self.sceneContext
        let capturedEnv = self.shellEnvironment
        let pathBinding = slot.pathBinding
        let container = AgeProtectedContainerViewController(
          operation: .generalContent,
          appState: capturedAppState,
          appStateManager: capturedManager,
          sceneContext: capturedSceneContext,
          shellEnvironment: capturedEnv,
          makeContentController: {
            BookmarksViewController(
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
      return CatbirdHostingController(
        appState: self.appState, appStateManager: self.appStateManager,
        sceneContext: self.sceneContext, shellEnvironment: self.shellEnvironment,
        rootView: IPadSidebarLibraryRootView(kind: kind, slot: slot)
      )
    }

    func makeSidebarFeedRootController(
      entry: IPadSidebarFeedEntry, slot: SidebarRouteSlot
    ) -> UIViewController {
      let capturedAppState = self.appState
      let capturedManager = self.appStateManager
      let capturedSceneContext = self.sceneContext
      let capturedEnv = self.shellEnvironment
      let pathBinding = slot.pathBinding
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
            initialTitle: entry.title,
            showsComposeFAB: true,
            showsSettingsAvatar: true
          )
        }
      )
      container.navigationItem.title = entry.title
      container.navigationItem.largeTitleDisplayMode = .always
      return container
    }
  }
#endif
