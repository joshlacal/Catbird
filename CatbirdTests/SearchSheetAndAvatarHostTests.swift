#if os(iOS)
  import Foundation
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  extension PostListAndSearchUIKitTests {
    @MainActor
    private struct SearchTabHarness {
      let appState: AppState
      let sceneContext: SceneNavigationContext
      let tabBar: CatbirdMainTabBarController
      let window: UIWindow
      let searchVC: SearchViewController

      func tearDown() {
        self.window.isHidden = true
        self.sceneContext.invalidate()
        self.appState.cleanup()
      }
    }

    private func makeSearchTabHarness(didSuffix: String) async throws -> SearchTabHarness {
      let (appState, sceneContext) = await self.makeTestAccount(didSuffix: didSuffix)
      let tabBar = CatbirdMainTabBarController(
        appState: appState,
        appStateManager: .isolatedForTesting(),
        sceneContext: sceneContext,
        shellEnvironment: CatbirdShellEnvironment()
      )
      let window = self.makeHostWindow(for: tabBar, size: CGSize(width: 834, height: 1194))
      let searchNav = try #require(tabBar.searchNavigationController)
      try #require(searchNav.parent === tabBar)
      tabBar.selectedTab = tabBar.searchTab
      tabBar.view.layoutIfNeeded()
      let topVC = try #require(searchNav.topViewController)
      topVC.loadViewIfNeeded()
      let searchVC = try #require(self.resolveSearchViewController(from: topVC))
      searchVC.loadViewIfNeeded()
      return SearchTabHarness(
        appState: appState,
        sceneContext: sceneContext,
        tabBar: tabBar,
        window: window,
        searchVC: searchVC
      )
    }

    @Test("Search actions keep UISearchController active for scope bar and reset deactivates it")
    func searchActionsPreserveActiveScopeBarAndResetDeactivatesController() async throws {
      let harness = try await self.makeSearchTabHarness(didSuffix: "searchdeactivate")
      defer { harness.tearDown() }
      let searchVC = harness.searchVC

      searchVC.searchController.isActive = true
      searchVC.setSearchBarText("catbird")
      searchVC.bridgeState.searchText = "catbird"
      searchVC.commitSearch()
      #expect(searchVC.searchController.isActive)
      #expect(!searchVC.searchController.searchBar.isFirstResponder)
      #expect(searchVC.searchController.searchBar.text == "catbird")
      #expect(searchVC.viewModel.searchQuery == "catbird")

      searchVC.handleScopeSelection(.latest)
      #expect(searchVC.searchController.isActive)
      #expect(!searchVC.searchController.searchBar.isFirstResponder)
      #expect(searchVC.searchController.searchBar.text == "catbird")

      searchVC.applyRecentSearch(RecentSearchEntry(query: "atproto", timestamp: Date()))
      #expect(searchVC.searchController.isActive)
      #expect(!searchVC.searchController.searchBar.isFirstResponder)
      #expect(searchVC.searchController.searchBar.text == "atproto")

      let saved = SavedSearch(name: "Saved", query: "bluesky", filters: SearchFilterState(), contentType: .top)
      searchVC.applySavedSearch(saved)
      #expect(searchVC.searchController.isActive)
      #expect(!searchVC.searchController.searchBar.isFirstResponder)
      #expect(searchVC.searchController.searchBar.text == "bluesky")

      searchVC.reset()
      #expect(!searchVC.searchController.isActive)
      #expect((searchVC.searchController.searchBar.text ?? "").isEmpty)
      #expect(searchVC.bridgeState.searchText.isEmpty)
    }

    @Test("Search sheets present during active search and guard duplicate Saved Searches")
    func searchSheetsPresentDuringActiveSearchAndGuardDuplicateSavedSearches() async throws {
      let harness = try await self.makeSearchTabHarness(didSuffix: "searchsheets")
      defer { harness.tearDown() }
      let searchVC = harness.searchVC

      searchVC.searchController.isActive = true
      searchVC.presentFiltersSheet()
      let filtersSheet = try #require(searchVC.activeSheetController)
      #expect(filtersSheet is CatbirdModalContainerController)
      #expect(filtersSheet.presentingViewController != nil)

      searchVC.dismissActiveSheet()
      #expect(searchVC.activeSheetController == nil)
      try await Task.sleep(for: .milliseconds(100))

      searchVC.searchController.isActive = true
      searchVC.presentAllSavedSearchesSheet()
      let savedSheet = try #require(searchVC.activeSheetController)
      #expect(savedSheet is CatbirdModalContainerController)
      #expect(savedSheet.presentingViewController != nil)
      #expect(!searchVC.bridgeState.isShowingAllSavedSearches)

      searchVC.presentAllSavedSearchesSheet()
      #expect(searchVC.activeSheetController === savedSheet)

      let presentationController = try #require(savedSheet.presentationController)
      searchVC.presentationControllerDidDismiss(presentationController)
      #expect(searchVC.activeSheetController == nil)
    }

    @Test("Search tab retains settingsAvatarToolbarHost with non-zero frame size")
    func searchTabRetainsAndSizesSettingsAvatarToolbarHost() async throws {
      #if !targetEnvironment(macCatalyst)
        let harness = try await self.makeSearchTabHarness(didSuffix: "searchavatarhost")
        defer { harness.tearDown() }
        let searchVC = harness.searchVC

        let avatarHost = try #require(searchVC.settingsAvatarToolbarHost)
        #expect(avatarHost.view.frame.size.width > 0)
        #expect(avatarHost.view.frame.size.height > 0)

        let avatarItem = try #require(searchVC.settingsAvatarBarItem)
        #expect(avatarItem.customView === avatarHost.view)

        searchVC.updateToolbarItems(on: searchVC.shellNavigationItem)
        #expect(searchVC.settingsAvatarToolbarHost === avatarHost)
        #expect(avatarHost.view.frame.size.width > 0)
        #expect(avatarHost.view.frame.size.height > 0)
      #endif
    }
  }
#endif
