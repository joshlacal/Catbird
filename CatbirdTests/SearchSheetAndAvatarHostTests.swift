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
      // UIKit only presents from a window that belongs to a scene, as every window in the app does.
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = self.makeHostWindow(for: tabBar, size: CGSize(width: 834, height: 1194))
      window.windowScene = scene
      window.layoutIfNeeded()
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

    /// Waits until no presentation or dismissal is in flight above `root`.
    private func settlePresentations(from root: UIViewController) async throws {
      try await Task.sleep(for: .milliseconds(200))
      for _ in 0..<100 {
        var busy = root.transitionCoordinator != nil
        var next = root.presentedViewController
        while let controller = next {
          busy = busy || controller.isBeingPresented || controller.isBeingDismissed
          next = controller.presentedViewController
        }
        if !busy { return }
        try await Task.sleep(for: .milliseconds(50))
      }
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

    @Test("Explicit text search commits ATProto queries while default commitSearch redirects them")
    func explicitTextSearchCommitsATProtoQueriesWhileDefaultCommitSearchRedirects() async throws {
      let harness = try await self.makeSearchTabHarness(didSuffix: "searchatprototext")
      defer { harness.tearDown() }
      let searchVC = harness.searchVC

      let sampleDID = "did:plc:z72i7hdynmk6r22z27h6tvur"
      let sampleATURI = "at://\(sampleDID)/app.bsky.feed.post/3k2yihcrp6f2c"

      searchVC.searchController.isActive = true
      searchVC.setSearchFieldFocused(true)
      searchVC.setSearchBarText("  \(sampleDID)  ")
      searchVC.bridgeState.searchText = "  \(sampleDID)  "
      searchVC.commitSearch(allowATProtoRedirect: false)

      #expect(!searchVC.bridgeState.isSearchFieldFocused)
      #expect(!searchVC.searchController.searchBar.isFirstResponder)
      #expect(searchVC.viewModel.searchQuery == sampleDID)
      #expect(searchVC.viewModel.isCommittedSearch)
      #expect(searchVC.viewModel.searchState == .results)
      #expect(harness.sceneContext.navigationManager.tabPaths[1]?.isEmpty ?? true)

      searchVC.reset()
      searchVC.searchController.isActive = true
      searchVC.setSearchFieldFocused(true)
      searchVC.setSearchBarText(sampleATURI)
      searchVC.bridgeState.searchText = sampleATURI
      searchVC.commitSearch(allowATProtoRedirect: false)

      #expect(!searchVC.bridgeState.isSearchFieldFocused)
      #expect(searchVC.viewModel.searchQuery == sampleATURI)
      #expect(searchVC.viewModel.isCommittedSearch)
      #expect(searchVC.viewModel.searchState == .results)
      #expect(harness.sceneContext.navigationManager.tabPaths[1]?.isEmpty ?? true)

      searchVC.reset()
      searchVC.searchController.isActive = true
      searchVC.setSearchFieldFocused(true)
      searchVC.setSearchBarText(sampleDID)
      searchVC.bridgeState.searchText = sampleDID
      searchVC.commitSearch()

      #expect(!searchVC.bridgeState.isSearchFieldFocused)
      #expect(!searchVC.searchController.searchBar.isFirstResponder)
      #expect(searchVC.viewModel.searchQuery.isEmpty)
      #expect(!searchVC.viewModel.isCommittedSearch)

      for _ in 0..<20 {
        if harness.sceneContext.navigationManager.tabPaths[1]?.routes.last == .destination(.profile(sampleDID)) {
          break
        }
        try await Task.sleep(for: .milliseconds(25))
      }
      #expect(harness.sceneContext.navigationManager.tabPaths[1]?.routes.last == .destination(.profile(sampleDID)))
    }

    @Test("Search sheets present during active search and guard duplicate Saved Searches")
    func searchSheetsPresentDuringActiveSearchAndGuardDuplicateSavedSearches() async throws {
      let harness = try await self.makeSearchTabHarness(didSuffix: "searchsheets")
      defer { harness.tearDown() }
      let searchVC = harness.searchVC

      searchVC.searchController.isActive = true
      // UIKit refuses a second presentation while the search controller is still presenting.
      try await self.settlePresentations(from: harness.tabBar)
      searchVC.presentFiltersSheet()
      let filtersSheet = try #require(searchVC.activeSheetController)
      #expect(filtersSheet is CatbirdModalContainerController)
      #expect(filtersSheet.presentingViewController != nil)

      searchVC.dismissActiveSheet()
      #expect(searchVC.activeSheetController == nil)
      try await self.settlePresentations(from: harness.tabBar)

      searchVC.searchController.isActive = true
      try await self.settlePresentations(from: harness.tabBar)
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
