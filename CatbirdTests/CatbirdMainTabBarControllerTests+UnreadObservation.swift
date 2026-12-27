#if os(iOS)
  import Petrel
  import Testing
  import UIKit
  @testable import Catbird

  extension CatbirdMainTabBarControllerTests {
    @Test func messageUnreadChangesUpdateBadgeWithoutRebuildingSidebarTabs() async throws {
      let (appState, sceneContext) = await self.makeTestAccount(didSuffix: "unreadisolation")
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

      let pinnedGroup = try #require(tabBar.pinnedGroup)
      let savedGroup = try #require(tabBar.savedGroup)
      let pinnedTab = try #require(pinnedGroup.children.first)
      let savedTab = try #require(savedGroup.children.first)

      appState.chatUnreadCount = 3
      await self.waitForMessagesBadge(on: tabBar, expected: "3")
      self.assertSidebarIdentityPreserved(
        on: tabBar, pinnedGroup: pinnedGroup, savedGroup: savedGroup, pinnedTab: pinnedTab, savedTab: savedTab)

      appState.mlsUnreadCount = 4
      await self.waitForMessagesBadge(on: tabBar, expected: "7")
      self.assertSidebarIdentityPreserved(
        on: tabBar, pinnedGroup: pinnedGroup, savedGroup: savedGroup, pinnedTab: pinnedTab, savedTab: savedTab)

      appState.chatUnreadCount = 0
      appState.mlsUnreadCount = 0
      await self.waitForMessagesBadge(on: tabBar, expected: nil)
      self.assertSidebarIdentityPreserved(
        on: tabBar, pinnedGroup: pinnedGroup, savedGroup: savedGroup, pinnedTab: pinnedTab, savedTab: savedTab)
    }

    @Test func sidebarRebuildsOnCircleCapabilityFeedStoreAndAccountSwitch() async throws {
      let (accountA, contextA) = await self.makeTestAccount(didSuffix: "rebuildA")
      let (accountB, contextB) = await self.makeTestAccount(didSuffix: "rebuildB")
      defer {
        contextA.invalidate()
        contextB.invalidate()
        accountA.cleanup()
        accountB.cleanup()
      }

      let feedURI = try ATProtocolURI(uriString: "at://did:plc:creator3/app.bsky.feed.generator/science")
      let feedStore = IPadSidebarFeedStore()
      let tabBar = CatbirdMainTabBarController(
        appState: accountA,
        appStateManager: AppStateManager.isolatedForTesting(),
        sceneContext: contextA,
        shellEnvironment: CatbirdShellEnvironment(),
        sidebarFeedStore: feedStore
      )
      tabBar.traitOverrides.horizontalSizeClass = .regular
      _ = tabBar.view

      let circlesID = CatbirdMainTabBarController.circlesTabIdentifier
      #expect(!tabBar.libraryGroup.children.contains { $0.identifier == circlesID })

      accountA.circleCapability = .supported
      for _ in 0..<20 where !tabBar.libraryGroup.children.contains(where: { $0.identifier == circlesID }) {
        await Task.yield()
      }
      #expect(tabBar.libraryGroup.children.contains { $0.identifier == circlesID })

      feedStore.pinnedEntries = [
        IPadSidebarFeedEntry(
          id: feedURI.uriString(), title: "Science", systemImage: "number", fetchType: .feed(feedURI))
      ]
      for _ in 0..<20 where tabBar.pinnedGroup == nil { await Task.yield() }
      #expect(tabBar.pinnedGroup?.children.count == 1)

      let previousMessagesTab = tabBar.messagesTab
      tabBar.applyAccountSwitch(appState: accountB, sceneContext: contextB)
      #expect(tabBar.pinnedGroup == nil)
      #expect(!tabBar.libraryGroup.children.contains { $0.identifier == circlesID })
      #expect(tabBar.messagesTab !== previousMessagesTab)
      #expect(tabBar.tabs.contains { $0 === tabBar.messagesTab })

      // Switching between two accounts with identical empty sidebar inputs still refreshes tabs.
      accountA.circleCapability = .unknown
      let secondPreviousMessagesTab = tabBar.messagesTab
      tabBar.applyAccountSwitch(appState: accountA, sceneContext: contextA)
      #expect(tabBar.messagesTab !== secondPreviousMessagesTab)
      #expect(tabBar.tabs.contains { $0 === tabBar.messagesTab })
    }

    private func waitForMessagesBadge(on tabBar: CatbirdMainTabBarController, expected: String?) async {
      for _ in 0..<20 where tabBar.messagesTab.badgeValue != expected {
        await Task.yield()
      }
      #expect(tabBar.messagesTab.badgeValue == expected)
    }

    private func assertSidebarIdentityPreserved(
      on tabBar: CatbirdMainTabBarController,
      pinnedGroup: UITabGroup,
      savedGroup: UITabGroup,
      pinnedTab: UITab,
      savedTab: UITab
    ) {
      #expect(tabBar.pinnedGroup === pinnedGroup)
      #expect(tabBar.savedGroup === savedGroup)
      #expect(tabBar.pinnedGroup?.children.first === pinnedTab)
      #expect(tabBar.savedGroup?.children.first === savedTab)
    }
  }
#endif
