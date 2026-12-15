#if os(iOS)
  import CatbirdShared
  import Observation
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - Observation, Feed Restoration & Helpers

  extension CatbirdMainTabBarController {
    func syncInitialNavigationRoutes() {
      let manager = self.sceneContext.navigationManager
      self.homeSplitController.apply(routes: manager.routes(in: 0), animated: false)
      self.searchNavigationController.apply(routes: manager.routes(in: 1), animated: false)
      self.notificationsSplitController.apply(routes: manager.routes(in: 2), animated: false)
      self.profileSplitController.apply(routes: manager.routes(in: 3), animated: false)
    }

    func updateTabBarVisibility(animated: Bool) {
      #if !targetEnvironment(macCatalyst)
      let shouldHide: Bool = {
        guard self.traitCollection.horizontalSizeClass == .compact else { return false }
        let selectedVC = self.selectedTab?.viewController ?? self.selectedViewController
        if let split = selectedVC as? CatbirdAdaptiveSplitController {
          return split.shouldHideBottomBar
        }
        if let nav = selectedVC as? CatbirdNavigationController {
          return nav.hidesBottomBarForStack
        }
        if let nav = selectedVC as? UINavigationController {
          return nav.viewControllers.contains(where: \.hidesBottomBarWhenPushed)
        }
        return false
      }()
      if self.isTabBarHidden != shouldHide {
        self.setTabBarHidden(shouldHide, animated: animated && self.viewIfLoaded?.window != nil)
      }
      #endif
    }

    func startObservingState() {
      self.notificationUnreadObserver = UIKitStateObserver(
        observing: self.appState.notificationManager, tracking: { _ = $0.unreadCount },
        onChange: { [weak self] _ in self?.syncBadgesSynchronously() }
      )
      self.appStateObserver = UIKitStateObserver(
        observing: self.appState,
        tracking: { _ = ($0.totalMessagesUnreadCount, $0.circlesEnabled, $0.userDID) },
        onChange: { [weak self] state in
          guard let self else { return }
          if state.userDID != self.trackedUserDID {
            self.applyAccountSwitch(appState: state, sceneContext: self.sceneContext)
            return
          }
          self.syncBadgesSynchronously()
          self.rebuildLibraryAndSidebarTabs()
        }
      )
      self.sidebarFeedObserver = UIKitStateObserver(
        observing: self.sidebarFeedStore,
        tracking: { _ = ($0.pinnedEntries, $0.savedEntries) },
        onChange: { [weak self] _ in self?.rebuildLibraryAndSidebarTabs() }
      )
      self.startObservingNavigationAndFeedState()
    }

    private func startObservingNavigationAndFeedState() {
      self.navigationObserver = UIKitStateObserver(
        observing: self.sceneContext.navigationManager,
        tracking: { _ = ($0.routes(in: 0), $0.routes(in: 1), $0.routes(in: 2), $0.routes(in: 3)) },
        onChange: { [weak self] manager in
          guard let self else { return }
          self.homeSplitController.apply(routes: manager.routes(in: 0), animated: true)
          self.searchNavigationController.apply(routes: manager.routes(in: 1), animated: true)
          self.notificationsSplitController.apply(routes: manager.routes(in: 2), animated: true)
          self.profileSplitController.apply(routes: manager.routes(in: 3), animated: true)
        }
      )
      self.feedSelectionObserver = UIKitStateObserver(
        observing: self.feedSelectionState,
        tracking: { _ = ($0.selectedFeed, $0.currentFeedName, $0.isDrawerOpen) },
        onChange: { [weak self] state in self?.handleFeedSelectionStateChange(state) }
      )
      self.shellEnvObserver = UIKitStateObserver(
        observing: self.shellEnvironment, tracking: { _ = $0.modelContext },
        onChange: { [weak self] _ in
          guard let self, self.traitCollection.horizontalSizeClass == .regular else { return }
          self.startSidebarFeedObservationIfNeeded()
        }
      )
    }

    func stopObservingState() {
      self.notificationUnreadObserver?.stopObserving()
      self.appStateObserver?.stopObserving()
      self.sidebarFeedObserver?.stopObserving()
      self.navigationObserver?.stopObserving()
      self.feedSelectionObserver?.stopObserving()
      self.shellEnvObserver?.stopObserving()
      (self.notificationUnreadObserver, self.appStateObserver, self.sidebarFeedObserver) = (nil, nil, nil)
      (self.navigationObserver, self.feedSelectionObserver, self.shellEnvObserver) = (nil, nil, nil)
    }

    func syncBadgesSynchronously() {
      let notifCount = self.appState.notificationManager.unreadCount
      self.notificationsTab.badgeValue = notifCount > 0 ? "\(notifCount)" : nil
      let msgCount = self.appState.totalMessagesUnreadCount
      self.messagesTab.badgeValue = msgCount > 0 ? "\(msgCount)" : nil
    }

    func replaceTabRootViewControllersForCurrentAccount() {
      self.homeSplitController.primaryNavigationController.replaceRootViewController(
        self.makeHomeRootController(), animated: false
      )
      self.notificationsSplitController.primaryNavigationController.replaceRootViewController(
        self.makeNotificationsRootController(), animated: false
      )
      self.profileSplitController.primaryNavigationController.replaceRootViewController(
        self.makeProfileRootController(), animated: false
      )
      self.searchNavigationController.replaceRootViewController(
        self.makeSearchRootController(), animated: false
      )
      self.bookmarksSplitController.primaryNavigationController.replaceRootViewController(
        self.makeLibraryRootController(kind: .bookmarks, slot: self.bookmarksRouteSlot), animated: false
      )
      self.listsSplitController.primaryNavigationController.replaceRootViewController(
        self.makeLibraryRootController(kind: .lists, slot: self.listsRouteSlot), animated: false
      )
      self.circlesSplitController.primaryNavigationController.replaceRootViewController(
        self.makeLibraryRootController(kind: .circles, slot: self.circlesRouteSlot), animated: false
      )
      self.replaceMessagesTabController()
    }

    private func replaceMessagesTabController() {
      self.messagesRootController = self.makeMessagesRootController()
      guard let messagesIndex = self.tabs.firstIndex(where: { $0.identifier == Self.messagesTabIdentifier }) else {
        return
      }
      let wasSelected = self.selectedTab?.identifier == Self.messagesTabIdentifier
      let updatedTab = UITab(
        title: String(localized: "Messages", comment: "Messages tab bar title."),
        image: UIImage(systemName: "envelope"),
        identifier: Self.messagesTabIdentifier
      ) { [weak self] _ in
        self?.messagesRootController ?? UIViewController()
      }
      updatedTab.accessibilityIdentifier = "tab_messages"
      let msgCount = self.appState.totalMessagesUnreadCount
      updatedTab.badgeValue = msgCount > 0 ? "\(msgCount)" : nil
      _ = updatedTab.viewController
      self.messagesTab = updatedTab
      var updatedTabs = self.tabs
      updatedTabs[messagesIndex] = updatedTab
      self.tabs = updatedTabs
      if wasSelected { self.selectedTab = updatedTab }
      self.updateTabBarVisibility(animated: false)
    }

    func resetAllNavigationStacks(
      oldContext: SceneNavigationContext, newContext: SceneNavigationContext
    ) {
      for index in 0..<5 {
        oldContext.navigationManager.clearPath(for: index)
        newContext.navigationManager.clearPath(for: index)
      }
      self.bookmarksRouteSlot.path = CatbirdNavigationPath()
      self.listsRouteSlot.path = CatbirdNavigationPath()
      self.circlesRouteSlot.path = CatbirdNavigationPath()
      for slot in self.feedRouteSlots.values { slot.path = CatbirdNavigationPath() }
      self.homeSplitController.apply(routes: [], animated: false)
      self.notificationsSplitController.apply(routes: [], animated: false)
      self.profileSplitController.apply(routes: [], animated: false)
      self.searchNavigationController.apply(routes: [], animated: false)
      self.bookmarksSplitController.apply(routes: [], animated: false)
      self.listsSplitController.apply(routes: [], animated: false)
      self.circlesSplitController.apply(routes: [], animated: false)
      for split in self.feedSplitControllers.values { split.apply(routes: [], animated: false) }
    }

    func closeAndResetSideDrawer(appState: AppState, sceneContext: SceneNavigationContext) {
      self.feedSelectionState.isDrawerOpen = false
      self.sideDrawerController?.setOpen(false, animated: false)
      self.sideDrawerController?.resetForAccountSwitch(appState: appState, sceneContext: sceneContext)
    }

    func restoreInitialFeedState() {
      self.restoreFeedAfterAccountSwitch(for: self.appState)
    }

    func restoreFeedAfterAccountSwitch(for targetState: AppState) {
      let resolvedSync = self.seedSavedFeedSynchronouslyIfAvailable(for: targetState.userDID)
      if !resolvedSync {
        self.feedSelectionState.selectedFeed = .timeline
        self.feedSelectionState.currentFeedName = HomeFeedShellState.timelineFeedTitle
      }
      self.sideDrawerController?.updateSelectedFeed(
        self.feedSelectionState.selectedFeed, name: self.feedSelectionState.currentFeedName
      )
      self.onFeedSelectionChanged?(
        self.feedSelectionState.selectedFeed, self.feedSelectionState.currentFeedName
      )
      if !resolvedSync {
        let targetDID = targetState.userDID
        self.defaultFeedTask = Task { @MainActor [weak self] in
          guard !Task.isCancelled,
            let preferences = try? await targetState.preferencesManager.getPreferences(),
            !Task.isCancelled, let self, self.appState.userDID == targetDID,
            self.feedSelectionState.selectedFeed == .timeline,
            let firstPinned = preferences.pinnedFeeds.first,
            let uri = try? ATProtocolURI(uriString: firstPinned)
          else { return }
          let feed: FetchType = firstPinned.contains("/app.bsky.graph.list/") ? .list(uri) : .feed(uri)
          self.feedSelectionState.selectedFeed = feed
          self.feedSelectionState.currentFeedName = Self.displayName(for: feed)
        }
      }
    }

    @discardableResult
    private func seedSavedFeedSynchronouslyIfAvailable(for userDID: String) -> Bool {
      guard let savedID = UserDefaults.standard.string(forKey: "lastSelectedFeed_\(userDID)") else {
        return false
      }
      if savedID == "timeline" {
        self.feedSelectionState.selectedFeed = .timeline
        self.feedSelectionState.currentFeedName = HomeFeedShellState.timelineFeedTitle
        return true
      }
      if savedID.hasPrefix("feed:"),
        let uri = try? ATProtocolURI(uriString: String(savedID.dropFirst("feed:".count)))
      {
        let target: FetchType = .feed(uri)
        self.feedSelectionState.selectedFeed = target
        self.feedSelectionState.currentFeedName =
          FetchType.lookupCachedGeneratorName(for: uri) ?? target.displayName
        return true
      }
      if savedID.hasPrefix("list:") {
        let remainder = String(savedID.dropFirst("list:".count))
        let candidate = remainder.range(of: "at://").map { String(remainder[$0.lowerBound...]) } ?? remainder
        if let uri = try? ATProtocolURI(uriString: candidate) {
          let target: FetchType = .list(uri)
          self.feedSelectionState.selectedFeed = target
          self.feedSelectionState.currentFeedName =
            FetchType.lookupCachedGeneratorName(for: uri) ?? target.displayName
          return true
        }
      }
      return false
    }

    private func handleFeedSelectionStateChange(_ state: HomeFeedShellState) {
      if self.appState.userDID == self.trackedUserDID {
        let key = "lastSelectedFeed_\(self.appState.userDID)"
        UserDefaults.standard.set(state.selectedFeed.identifier, forKey: key)
        self.tabShellLogger.debug("Saved last feed for \(self.appState.userDID): \(state.selectedFeed.identifier)")
      }
      self.sideDrawerController?.updateSelectedFeed(state.selectedFeed, name: state.currentFeedName)
      self.onFeedSelectionChanged?(state.selectedFeed, state.currentFeedName)
      self.resolveFeedDisplayNameIfNeeded(for: state.selectedFeed)
      if let sideDrawer = self.sideDrawerController, sideDrawer.isOpen != state.isDrawerOpen {
        self.onDrawerOpenRequested?(state.isDrawerOpen)
      }
    }

    private func resolveFeedDisplayNameIfNeeded(for feed: FetchType) {
      self.feedNameResolutionTask?.cancel()
      switch feed {
      case .timeline:
        if self.feedSelectionState.currentFeedName != HomeFeedShellState.timelineFeedTitle {
          self.feedSelectionState.currentFeedName = HomeFeedShellState.timelineFeedTitle
        }
      case .feed(let uri): self.resolveCustomFeedName(uri: uri, feed: feed)
      case .list(let uri): self.resolveListFeedName(uri: uri, feed: feed)
      default: break
      }
    }

    private func resolveCustomFeedName(uri: ATProtocolURI, feed: FetchType) {
      guard Self.isPlaceholderFeedName(self.feedSelectionState.currentFeedName) else { return }
      if let cached = FetchType.lookupCachedGeneratorName(for: uri) {
        self.feedSelectionState.currentFeedName = cached
        return
      }
      let targetState = self.appState
      self.feedNameResolutionTask = Task { @MainActor [weak self] in
        guard let client = targetState.atProtoClient,
          let result = try? await client.app.bsky.feed.getFeedGenerator(input: .init(feed: uri)),
          result.responseCode == 200, let data = result.data,
          !Task.isCancelled, let self, self.feedSelectionState.selectedFeed == feed
        else { return }
        self.feedSelectionState.currentFeedName = data.view.displayName ?? HomeFeedShellState.fallbackFeedTitle
      }
    }

    private func resolveListFeedName(uri: ATProtocolURI, feed: FetchType) {
      guard Self.isPlaceholderFeedName(self.feedSelectionState.currentFeedName) else { return }
      if let cached = FetchType.lookupCachedGeneratorName(for: uri) {
        self.feedSelectionState.currentFeedName = cached
        return
      }
      let targetState = self.appState
      self.feedNameResolutionTask = Task { @MainActor [weak self] in
        guard let details = try? await targetState.listManager.getListDetails(uri.uriString()),
          !Task.isCancelled, let self, self.feedSelectionState.selectedFeed == feed
        else { return }
        self.feedSelectionState.currentFeedName = details.name
      }
    }

    private static func isPlaceholderFeedName(_ name: String) -> Bool {
      name.isEmpty || name == "Feed" || name == HomeFeedShellState.fallbackFeedTitle
        || name == "List" || name == HomeFeedShellState.fallbackListTitle
        || name == "Timeline" || name == HomeFeedShellState.timelineFeedTitle
    }

    func handleHorizontalSizeClassChange() {
      let newSizeClass = self.traitCollection.horizontalSizeClass
      guard newSizeClass != self.lastHorizontalSizeClass else { return }
      let previousSizeClass = self.lastHorizontalSizeClass
      self.lastHorizontalSizeClass = newSizeClass
      if newSizeClass == .regular {
        self.sideDrawerController?.setOpen(false, animated: false)
        self.startSidebarFeedObservationIfNeeded()
      } else if previousSizeClass == .regular || newSizeClass == .compact {
        self.handleRegularToCompactHandoff()
      }
      self.updateTabBarVisibility(animated: false)
    }

    func startSidebarFeedObservationIfNeeded() {
      guard let modelContext = self.shellEnvironment.modelContext else { return }
      let targetState = self.appState
      self.sidebarObservationTask?.cancel()
      self.sidebarObservationTask = Task { @MainActor [sidebarFeedStore] in
        await sidebarFeedStore.loadAndObserve(appState: targetState, modelContext: modelContext)
      }
    }

    func pushCompactHomeDestination(_ destination: NavigationDestination) {
      self.sceneContext.navigationManager.updateCurrentTab(0)
      self.sceneContext.navigationManager.navigate(to: destination, in: 0)
      self.homeSplitController.apply(
        routes: self.sceneContext.navigationManager.routes(in: 0), animated: false
      )
    }

    func handoffToCompactHome(pushing destination: NavigationDestination?) {
      self.selectedTab = self.homeTab
      self.sceneContext.navigationManager.updateCurrentTab(0)
      if let destination { self.pushCompactHomeDestination(destination) }
      self.onPrimaryTabSelected?(0)
    }

    func primaryTabIndex(for tab: UITab) -> Int? {
      switch tab.identifier {
      case Self.homeTabIdentifier: return 0
      case self.searchTab.identifier: return 1
      case Self.notificationsTabIdentifier: return 2
      case Self.profileTabIdentifier: return 3
      case Self.messagesTabIdentifier: return 4
      default: return nil
      }
    }

    func tab(forPrimaryIndex index: Int) -> UITab? {
      switch index {
      case 0: return self.homeTab
      case 1: return self.searchTab
      case 2: return self.notificationsTab
      case 3: return self.profileTab
      case 4: return self.messagesTab
      default: return self.homeTab
      }
    }

    func findTab(withIdentifier identifier: String) -> UITab? {
      for tab in self.tabs {
        if tab.identifier == identifier { return tab }
        if let group = tab as? UITabGroup, let child = group.tab(forIdentifier: identifier) {
          return child
        }
      }
      return nil
    }

    func popSidebarTabToRootIfNeeded(identifier: String) {
      switch identifier {
      case Self.bookmarksTabIdentifier: self.bookmarksRouteSlot.path = CatbirdNavigationPath()
      case Self.listsTabIdentifier: self.listsRouteSlot.path = CatbirdNavigationPath()
      case Self.circlesTabIdentifier: self.circlesRouteSlot.path = CatbirdNavigationPath()
      default: self.feedRouteSlots[identifier]?.path = CatbirdNavigationPath()
      }
    }

    static func displayName(for feed: FetchType) -> String {
      switch feed {
      case .timeline: return HomeFeedShellState.timelineFeedTitle
      case .feed(let uri), .list(let uri): return FetchType.lookupCachedGeneratorName(for: uri) ?? feed.displayName
      default: return feed.displayName
      }
    }
  }
#endif
