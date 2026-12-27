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
        children: self.libraryChildren(circlesEnabled: self.appState.circlesEnabled),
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

    private func libraryChildren(circlesEnabled: Bool) -> [UITab] {
      var children: [UITab] = [self.bookmarksTab, self.listsTab]
      if circlesEnabled { children.append(self.circlesTab) }
      return children
    }

    private func currentSidebarTabsSnapshot() -> SidebarTabsSnapshot {
      SidebarTabsSnapshot(
        circlesEnabled: self.appState.circlesEnabled,
        pinnedEntries: self.sidebarFeedStore.pinnedEntries,
        savedEntries: self.sidebarFeedStore.savedEntries
      )
    }

    func rebuildLibraryAndSidebarTabs() {
      let snapshot = self.currentSidebarTabsSnapshot()
      if snapshot == self.lastSidebarTabsSnapshot, !self.tabs.isEmpty {
        return
      }
      self.lastSidebarTabsSnapshot = snapshot

      let selectedIdentifier = self.selectedTab?.identifier
      self.libraryGroup.children = self.libraryChildren(circlesEnabled: snapshot.circlesEnabled)

      var nextFeedEntriesByID: [String: IPadSidebarFeedEntry] = [:]
      let pinnedTabs = self.makeSidebarFeedTabs(
        entries: snapshot.pinnedEntries,
        identifierPrefix: Self.pinnedFeedTabIdentifier(for:),
        entryStore: &nextFeedEntriesByID
      )
      let savedTabs = self.makeSidebarFeedTabs(
        entries: snapshot.savedEntries,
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

      // UIKit can put the fifth controller under More even when compactTabIdentifiers
      // still displays it. Keep all four compact tabs ahead of sidebar-only entries.
      var allTabs: [UITab] = [
        self.homeTab, self.notificationsTab, self.messagesTab, self.searchTab,
        self.profileTab, self.libraryGroup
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
