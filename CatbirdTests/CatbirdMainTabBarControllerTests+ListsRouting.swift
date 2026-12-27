#if os(iOS)
  import Petrel
  import Testing
  import UIKit
  @testable import Catbird

  extension CatbirdMainTabBarControllerTests {
    @Test func listsRouteSlotAppendsUpdateListsSplitControllerWithoutMutatingHomeRoutes() async throws {
      let (appState, sceneContext) = await self.makeTestAccount(didSuffix: "listsroute")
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
      let window = self.makeHostWindow(for: tabBar, size: CGSize(width: 1024, height: 1366))
      defer { window.isHidden = true }

      tabBar.traitOverrides.horizontalSizeClass = .regular
      tabBar.updateTraitsIfNeeded()
      tabBar.tabBarController(tabBar, didSelectTab: tabBar.listsTab, previousTab: tabBar.homeTab)
      tabBar.selectedTab = tabBar.listsTab
      tabBar.listsSplitController.view.layoutIfNeeded()

      let listURI = try ATProtocolURI(uriString: "at://did:plc:creator1/app.bsky.graph.list/list1")
      let packURI = try ATProtocolURI(uriString: "at://did:plc:creator1/app.bsky.graph.starterpack/pack1")
      let destinations: [NavigationDestination] = [
        .listFeed(listURI),
        .editList(listURI),
        .listMembers(listURI),
        .starterPack(packURI)
      ]

      var expectedRoutes: [CatbirdRoute] = []
      for destination in destinations {
        expectedRoutes.append(.destination(destination))
        tabBar.listsRouteSlot.path.append(destination)
        for _ in 0..<20 where tabBar.listsSplitController.currentRoutes != expectedRoutes {
          await Task.yield()
        }

        let activeRenderedRoutes =
          tabBar.listsSplitController.isSplitActive
          ? tabBar.listsSplitController.detailNavigationController?.renderedRoutes
          : tabBar.listsSplitController.primaryNavigationController.renderedRoutes
        #expect(tabBar.listsSplitController.currentRoutes == expectedRoutes)
        #expect(activeRenderedRoutes == expectedRoutes)
        #expect(sceneContext.navigationManager.routes(in: 0).isEmpty)
      }
    }
  }
#endif
