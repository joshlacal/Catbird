#if os(iOS)
  import Petrel
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  @Suite("CatbirdMainTabBarController", .serialized)
  @MainActor
  struct CatbirdMainTabBarControllerTests {
    @Test func followingBadgeTracksOnlyThisScenesActiveTimeline() async {
      let (account, scene) = await makeTestAccount(didSuffix: "tabfollowing")
      let other = SceneNavigationContext(appState: account, sceneID: UUID())
      let model = FeedModel(feedManager: FeedManager(client: nil), appState: account)
      let manager = FeedStateManager(appState: account, feedModel: model, feedType: .timeline)
      defer {
        FeedExperiencePreferences.setClassicFollowing(false, for: account.userDID)
        UserDefaults.standard.removeObject(
          forKey: FeedExperiencePreferences.Timeline.following.key(for: account.userDID))
        manager.cleanup()
        other.invalidate()
        scene.invalidate()
        account.cleanup()
      }
      let shell = CatbirdMainTabBarController(
        appState: account, appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: scene, shellEnvironment: CatbirdShellEnvironment()
      )
      shell.feedSelectionState.selectedFeed = .timeline
      other.feedViewportStore.followingBadge.manager = manager
      manager.showInsertedPosts(count: 12)
      shell.syncBadgesSynchronously()
      #expect(shell.homeTab.badgeValue == nil)
      scene.feedViewportStore.followingBadge.manager = manager
      for _ in 0..<20 where shell.homeTab.badgeValue == nil { await Task.yield() }
      #expect(shell.homeTab.badgeValue == "")
      shell.feedSelectionState.selectedFeed = .author(account.userDID)
      shell.syncBadgesSynchronously()
      #expect(shell.homeTab.badgeValue == nil)
      shell.feedSelectionState.selectedFeed = .timeline
      manager.clearNewPostsIndicator()
      shell.syncBadgesSynchronously()
      #expect(shell.homeTab.badgeValue == nil)
      manager.showInsertedPosts(count: 1)
      FeedExperiencePreferences.setClassicFollowing(true, for: account.userDID)
      shell.syncBadgesSynchronously()
      #expect(shell.homeTab.badgeValue == nil)
    }
  }

  extension CatbirdMainTabBarControllerTests {
    @Test func compactTabBarHasFourTabsWithDirectSearchNavController() async {
      let (appState, sceneContext) = await self.makeTestAccount(didSuffix: "tabcompact")
      defer {
        sceneContext.invalidate()
        appState.cleanup()
      }

      let tabBar = CatbirdMainTabBarController(
        appState: appState,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: sceneContext,
        shellEnvironment: CatbirdShellEnvironment()
      )

      let expectedSearchID: String
      if #available(iOS 26.4, *) {
        expectedSearchID = UISearchTab.identifier
      } else {
        expectedSearchID = tabBar.searchTab.identifier
      }

      #expect(tabBar.mode == .tabSidebar)
      #expect(
        tabBar.compactTabIdentifiers == [
          "catbird.tab.home",
          "catbird.tab.notifications",
          "catbird.tab.messages",
          expectedSearchID
        ])
      #expect(tabBar.compactTabIdentifiers?.count == 4)
      #expect(tabBar.compactTabIdentifiers?.last == expectedSearchID)

      #expect(tabBar.searchTab.viewController === tabBar.searchNavigationController)
      #expect(tabBar.searchTab.viewController is CatbirdNavigationController)
    }

    @Test func regularSidebarIncludesProfileLibraryPinnedAndSavedSections() async throws {
      let (appState, sceneContext) = await self.makeTestAccount(didSuffix: "tabsidebar")
      defer {
        sceneContext.invalidate()
        appState.cleanup()
      }

      let pinnedURI = try ATProtocolURI(uriString: "at://did:plc:creator1/app.bsky.feed.generator/pinned1")
      let savedURI = try ATProtocolURI(uriString: "at://did:plc:creator2/app.bsky.feed.generator/saved1")

      let feedStore = IPadSidebarFeedStore()
      feedStore.pinnedEntries = [
        IPadSidebarFeedEntry(
          id: pinnedURI.uriString(), title: "Pinned Feed", systemImage: "number", fetchType: .feed(pinnedURI))
      ]
      feedStore.savedEntries = [
        IPadSidebarFeedEntry(
          id: savedURI.uriString(), title: "Saved Feed", systemImage: "number", fetchType: .feed(savedURI))
      ]

      appState.circleCapability = .supported
      let tabBar = CatbirdMainTabBarController(
        appState: appState,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: sceneContext,
        shellEnvironment: CatbirdShellEnvironment(),
        sidebarFeedStore: feedStore
      )
      tabBar.traitOverrides.horizontalSizeClass = .regular
      _ = tabBar.view

      #expect(tabBar.profileTab.preferredPlacement == .sidebarOnly)

      #expect(tabBar.libraryGroup.sidebarAppearance == .rootSection)
      #expect(tabBar.libraryGroup.preferredPlacement == .sidebarOnly)
      #expect(
        tabBar.libraryGroup.children.map(\.identifier) == [
          CatbirdMainTabBarController.bookmarksTabIdentifier,
          CatbirdMainTabBarController.listsTabIdentifier,
          CatbirdMainTabBarController.circlesTabIdentifier
        ])

      let pinnedGroup = try #require(tabBar.pinnedGroup)
      #expect(pinnedGroup.sidebarAppearance == .rootSection)
      #expect(pinnedGroup.preferredPlacement == .sidebarOnly)
      #expect(pinnedGroup.children.count == 1)

      let savedGroup = try #require(tabBar.savedGroup)
      #expect(savedGroup.sidebarAppearance == .rootSection)
      #expect(savedGroup.preferredPlacement == .sidebarOnly)
      #expect(savedGroup.children.count == 1)
    }

    @Test func regularToCompactTraitHandoffRoutesSidebarSelectionsToHome() async throws {
      let (appState, sceneContext) = await self.makeTestAccount(didSuffix: "tabhandoff")
      defer {
        sceneContext.invalidate()
        appState.cleanup()
      }

      let feedURI = try ATProtocolURI(uriString: "at://did:plc:creator3/app.bsky.feed.generator/science")
      let feedStore = IPadSidebarFeedStore()
      feedStore.pinnedEntries = [
        IPadSidebarFeedEntry(
          id: feedURI.uriString(), title: "Science", systemImage: "number", fetchType: .feed(feedURI))
      ]
      appState.circleCapability = .supported

      let tabBar = CatbirdMainTabBarController(
        appState: appState,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: sceneContext,
        shellEnvironment: CatbirdShellEnvironment(),
        sidebarFeedStore: feedStore
      )
      let window = self.makeHostWindow(for: tabBar, size: CGSize(width: 1024, height: 1366))
      defer { window.isHidden = true }

      self.assertSidebarHandoff(
        tabBar: tabBar, context: sceneContext, from: tabBar.profileTab,
        expectedRoute: .destination(.profile(appState.userDID)))
      self.assertSidebarHandoff(
        tabBar: tabBar, context: sceneContext, from: tabBar.bookmarksTab, expectedRoute: .destination(.bookmarks))
      self.assertSidebarHandoff(
        tabBar: tabBar, context: sceneContext, from: tabBar.listsTab, expectedRoute: .destination(.listManager))
      self.assertSidebarHandoff(
        tabBar: tabBar, context: sceneContext, from: tabBar.circlesTab, expectedRoute: .destination(.circlesFeed))

      sceneContext.navigationManager.clearPath(for: 0)
      tabBar.traitOverrides.horizontalSizeClass = .regular
      tabBar.updateTraitsIfNeeded()
      tabBar.selectedTab = try #require(tabBar.pinnedGroup?.children.first)
      tabBar.traitOverrides.horizontalSizeClass = .compact
      tabBar.updateTraitsIfNeeded()
      #expect(tabBar.selectedTab === tabBar.homeTab)
      #expect(tabBar.feedSelectionState.selectedFeed == .feed(feedURI))
      #expect(tabBar.feedSelectionState.currentFeedName == "Science")
    }

    @Test func accountSwitchDropsOldSidebarTabsAndRoutesSettingsToNewAccount() async throws {
      let (accountA, contextA) = await self.makeTestAccount(didSuffix: "sidebarA")
      let (accountB, contextB) = await self.makeTestAccount(didSuffix: "sidebarB")
      defer {
        contextA.invalidate()
        contextB.invalidate()
        accountA.cleanup()
        accountB.cleanup()
      }

      let shell = CatbirdRootShellViewController(
        appState: accountA,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: contextA,
        shellEnvironment: CatbirdShellEnvironment()
      )
      let window = self.makeHostWindow(for: shell, size: CGSize(width: 1024, height: 1366))
      defer { window.isHidden = true }
      let savedFeedURI = try ATProtocolURI(uriString: "at://did:plc:feedmaker/app.bsky.feed.generator/whats-hot")
      let tabs = shell.mainTabBarController
      tabs.traitOverrides.horizontalSizeClass = .regular
      tabs.updateTraitsIfNeeded()
      let oldFeed = IPadSidebarFeedEntry(
        id: savedFeedURI.uriString(), title: "Account A feed", systemImage: "number", fetchType: .feed(savedFeedURI))
      tabs.sidebarFeedStore.pinnedEntries = [oldFeed]
      tabs.rebuildLibraryAndSidebarTabs()
      let oldTab = try #require(tabs.pinnedGroup?.children.first)
      tabs.selectedTab = oldTab

      shell.updateAccount(appState: accountB, sceneContext: contextB)

      #expect(tabs.pinnedGroup == nil)
      #expect(tabs.savedGroup == nil)
      #expect(tabs.selectedTab !== oldTab)
      #expect(tabs.feedRouteSlots.isEmpty)
      #expect(tabs.feedSplitControllers.isEmpty)
      _ = tabs.destinationFactory.makeViewController(
        for: .destination(.settings(.home)), pathBinding: contextB.navigationManager.pathBinding(for: 0))
      #expect(contextA.settingsRequest == nil)
      #expect(contextB.settingsRequest != nil)
    }

    @Test func accountSwitchMidNavigationResetsRoutesClosesDrawerRestoresFeedAndUpdatesBadges() async throws {
      let (accountA, contextA) = await self.makeTestAccount(didSuffix: "acctA")
      let (accountB, contextB) = await self.makeTestAccount(didSuffix: "acctB")
      let savedFeedURI = try ATProtocolURI(uriString: "at://did:plc:feedmaker/app.bsky.feed.generator/whats-hot")
      let feedKeyB = "lastSelectedFeed_\(accountB.userDID)"
      UserDefaults.standard.set("feed:\(savedFeedURI.uriString())", forKey: feedKeyB)
      defer {
        UserDefaults.standard.removeObject(forKey: "lastSelectedFeed_\(accountA.userDID)")
        UserDefaults.standard.removeObject(forKey: feedKeyB)
        contextA.invalidate()
        contextB.invalidate()
        accountA.cleanup()
        accountB.cleanup()
      }

      accountA.notificationManager.unreadCount = 1
      accountA.chatUnreadCount = 2

      accountB.notificationManager.unreadCount = 7
      accountB.chatUnreadCount = 4
      accountB.mlsUnreadCount = 2

      let shell = CatbirdRootShellViewController(
        appState: accountA,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: contextA,
        shellEnvironment: CatbirdShellEnvironment()
      )
      let window = self.makeHostWindow(for: shell, size: CGSize(width: 420, height: 912))
      defer { window.isHidden = true }

      // Push Home 2 levels deep and open the side drawer.
      contextA.navigationManager.navigate(to: .profile("did:plc:alice"), in: 0)
      contextA.navigationManager.navigate(to: .bookmarks, in: 0)
      shell.mainTabBarController.homeSplitController.apply(
        routes: contextA.navigationManager.routes(in: 0),
        animated: false
      )
      #expect(shell.mainTabBarController.homeSplitController.primaryNavigationController.renderedRoutes.count == 2)

      shell.sideDrawerController.setOpen(true, animated: false)
      #expect(shell.sideDrawerController.isOpen)
      #expect(shell.mainTabBarController.notificationsTab.badgeValue == "1")
      #expect(shell.mainTabBarController.messagesTab.badgeValue == "2")

      shell.updateAccount(appState: accountB, sceneContext: contextB)
      for tabIndex in 0..<5 {
        #expect(contextA.navigationManager.routes(in: tabIndex).isEmpty)
        #expect(contextB.navigationManager.routes(in: tabIndex).isEmpty)
      }
      #expect(shell.mainTabBarController.homeSplitController.primaryNavigationController.renderedRoutes.isEmpty)
      #expect(!shell.sideDrawerController.isOpen)
      #expect(shell.mainTabBarController.feedSelectionState.selectedFeed == .feed(savedFeedURI))
      #expect(shell.mainTabBarController.notificationsTab.badgeValue == "7")
      #expect(shell.mainTabBarController.messagesTab.badgeValue == "6")
    }

    @Test func initialNavigationManagerRoutesSyncOnMount() async {
      let (appState, sceneContext) = await self.makeTestAccount(didSuffix: "initialroutes")
      defer {
        sceneContext.invalidate()
        appState.cleanup()
      }

      sceneContext.navigationManager.navigate(to: .profile(appState.userDID), in: 0)
      sceneContext.navigationManager.navigate(to: .hashtag("localtopic"), in: 1)

      let tabBar = CatbirdMainTabBarController(
        appState: appState,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: sceneContext,
        shellEnvironment: CatbirdShellEnvironment()
      )
      let window = self.makeHostWindow(for: tabBar, size: CGSize(width: 420, height: 912))
      defer { window.isHidden = true }

      #expect(
        tabBar.homeSplitController.primaryNavigationController.renderedRoutes == [
          .destination(.profile(appState.userDID))
        ])
      #expect(
        tabBar.searchNavigationController.renderedRoutes == [
          .destination(.hashtag("localtopic"))
        ])
    }
  }

  extension CatbirdMainTabBarControllerTests {
    @Test func sidebarDestinationSetsCurrentPrimaryTabIndexToNil() async throws {
      let (appState, sceneContext) = await self.makeTestAccount(didSuffix: "tabnil")
      defer {
        sceneContext.invalidate()
        appState.cleanup()
      }

      let shell = CatbirdRootShellViewController(
        appState: appState,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: sceneContext,
        shellEnvironment: CatbirdShellEnvironment()
      )
      let window = self.makeHostWindow(for: shell, size: CGSize(width: 1024, height: 1366))
      defer { window.isHidden = true }

      let tabs = shell.mainTabBarController
      tabs.traitOverrides.horizontalSizeClass = .regular
      tabs.updateTraitsIfNeeded()

      #expect(tabs.currentPrimaryTabIndex == 0)
      #expect(shell.currentPrimaryTabIndex == 0)

      tabs.tabBarController(tabs, didSelectTab: tabs.bookmarksTab, previousTab: tabs.homeTab)
      tabs.selectedTab = tabs.bookmarksTab

      #expect(tabs.currentPrimaryTabIndex == nil)
      #expect(shell.currentPrimaryTabIndex == nil)

      shell.selectPrimaryTab(index: 0)
      #expect(tabs.currentPrimaryTabIndex == 0)
      #expect(shell.currentPrimaryTabIndex == 0)
    }
  }

  extension CatbirdMainTabBarControllerTests {
    private func makeTestAccount(didSuffix: String) async -> (AppState, SceneNavigationContext) {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let did = "did:plc:\(didSuffix)-\(UUID().uuidString.lowercased())"
      let appState = AppState(userDID: did, client: client)
      let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      return (appState, sceneContext)
    }

    private func makeHostWindow(for controller: UIViewController, size: CGSize) -> UIWindow {
      let window = UIWindow(frame: CGRect(origin: .zero, size: size))
      window.rootViewController = controller
      window.makeKeyAndVisible()
      controller.view.frame = window.bounds
      controller.view.layoutIfNeeded()
      return window
    }

    private func assertSidebarHandoff(
      tabBar: CatbirdMainTabBarController,
      context: SceneNavigationContext,
      from sidebarTab: UITab,
      expectedRoute: CatbirdRoute
    ) {
      context.navigationManager.clearPath(for: 0)
      tabBar.traitOverrides.horizontalSizeClass = .regular
      tabBar.updateTraitsIfNeeded()
      tabBar.selectedTab = sidebarTab
      tabBar.traitOverrides.horizontalSizeClass = .compact
      tabBar.updateTraitsIfNeeded()
      #expect(tabBar.selectedTab === tabBar.homeTab)
      #expect(context.navigationManager.routes(in: 0) == [expectedRoute])
    }
  }
#endif
