#if os(iOS)
  import Petrel
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  @Suite("PostList, Profile, and Search UIKit Controllers", .serialized)
  @MainActor
  struct PostListAndSearchUIKitTests {
    private func makeTestAccount(didSuffix: String) async -> (AppState, SceneNavigationContext) {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let did = "did:plc:\(didSuffix)-\(UUID().uuidString.lowercased())"
      let appState = AppState(userDID: did, client: client)
      await appState.ageAccess.refreshRequirements()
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

    private func makeSamplePost(rkey: String = "sample") throws -> AppBskyFeedDefs.PostView {
      let uri = try ATProtocolURI(uriString: "at://did:plc:author1/app.bsky.feed.post/\(rkey)")
      let cid = try CIDString(CID.fromDAGCBOR(Data("post-\(rkey)".utf8)))
      let author = AppBskyActorDefs.ProfileViewBasic(
        did: try DID(didString: "did:plc:author1"),
        handle: try Handle(handleString: "author1.bsky.social"),
        displayName: "Author One"
      )
      let record = AppBskyFeedPost(text: "Hello search result \(rkey)", createdAt: ATProtocolDate(date: Date()))
      return AppBskyFeedDefs.PostView(
        uri: uri,
        cid: cid,
        author: author,
        record: .record(record),
        indexedAt: ATProtocolDate(date: Date())
      )
    }

    @Test func postListCollectionControllerRegistersBottomContentScrollView() {
      let controller = PostListCollectionController()
      controller.loadViewIfNeeded()
      #expect(controller.contentScrollView(for: .bottom) === controller.collectionView)
      #expect(controller.contentScrollView(for: .top) === controller.collectionView)
    }

    @Test func profileViewControllerEmbedsPostListDirectlyWithUnderTopBarAndFAB() async {
      let (appState, sceneContext) = await self.makeTestAccount(didSuffix: "profileuikit")
      let manager = AppStateManager.isolatedForTesting()
      let env = CatbirdShellEnvironment()
      defer {
        sceneContext.invalidate()
        appState.cleanup()
      }

      var path = CatbirdNavigationPath()
      let pathBinding = Binding(get: { path }, set: { path = $0 })

      let rootProfileVC = ProfileViewController(
        did: nil,
        isProfileTabRoot: true,
        appState: appState,
        appStateManager: manager,
        sceneContext: sceneContext,
        shellEnvironment: env,
        pathBinding: pathBinding
      )
      let window = self.makeHostWindow(for: rootProfileVC, size: CGSize(width: 420, height: 912))
      defer { window.isHidden = true }

      #expect(rootProfileVC.postListController.parent === rootProfileVC)
      #expect(!(rootProfileVC.postListController.parent is UIHostingController<AnyView>))
      #expect(rootProfileVC.postListController.extendingUnderTopBar == true)
      #expect(rootProfileVC.contentScrollView(for: .bottom) === rootProfileVC.postListController.collectionView)
      #expect(rootProfileVC.fabZoomSourceView != nil)

      let pushedProfileVC = ProfileViewController(
        did: "did:plc:otheruser",
        isProfileTabRoot: false,
        appState: appState,
        appStateManager: manager,
        sceneContext: sceneContext,
        shellEnvironment: env,
        pathBinding: pathBinding
      )
      pushedProfileVC.loadViewIfNeeded()
      #expect(pushedProfileVC.fabZoomSourceView == nil)

      let factory = CatbirdDestinationViewControllerFactory(
        appState: appState,
        appStateManager: manager,
        sceneContext: sceneContext,
        shellEnvironment: env
      )
      let built = factory.makeViewController(for: .destination(.profile("did:plc:otheruser")), pathBinding: pathBinding)
      let container = built as? AgeProtectedContainerViewController
      #expect(container?.unwrappedContentController is ProfileViewController)
    }

    @Test func searchViewControllerInsideUISearchTabWiresSearchControllerScopesPostListAndHistoryRefill() async throws {
      let (appState, sceneContext) = await self.makeTestAccount(didSuffix: "searchuikit")
      let manager = AppStateManager.isolatedForTesting()
      let env = CatbirdShellEnvironment()
      defer {
        sceneContext.invalidate()
        appState.cleanup()
      }

      let tabBar = CatbirdMainTabBarController(
        appState: appState,
        appStateManager: manager,
        sceneContext: sceneContext,
        shellEnvironment: env
      )
      let window = self.makeHostWindow(for: tabBar, size: CGSize(width: 834, height: 1194))
      defer { window.isHidden = true }

      tabBar.selectedTab = tabBar.searchTab
      tabBar.view.layoutIfNeeded()

      let searchNav = tabBar.searchNavigationController!
      #expect(tabBar.searchTab.viewController === searchNav)

      let topVC = try #require(searchNav.topViewController)
      topVC.loadViewIfNeeded()

      let searchVC: SearchViewController
      if let direct = topVC as? SearchViewController {
        searchVC = direct
      } else if let container = topVC as? AgeProtectedContainerViewController,
                let unwrapped = container.unwrappedContentController as? SearchViewController {
        searchVC = unwrapped
      } else {
        Issue.record("Expected SearchViewController as search tab root, got \(type(of: topVC))")
        return
      }

      let navItemSearchController = try #require(topVC.navigationItem.searchController)
      #expect(navItemSearchController === searchVC.searchController)
      #expect(
        navItemSearchController.searchBar.scopeButtonTitles
          == ContentType.allCases.map(\.scopeTitle)
      )
      #expect(navItemSearchController.searchBar.scopeButtonTitles?.count == 5)

      // Swap directly to PostListCollectionController when showing Top/Latest results.
      let post = try self.makeSamplePost(rkey: "top1")
      searchVC.viewModel.selectedContentType = .top
      searchVC.viewModel.searchQuery = "catbird"
      searchVC.viewModel.postResults = [post]
      searchVC.viewModel.searchState = .results
      searchVC.reconcileContentForTesting()

      let postList = try #require(searchVC.activePostListController)
      #expect(postList.parent === searchVC)
      #expect(topVC.contentScrollView(for: .bottom) === postList.collectionView)

      // History refill arrow (ctl #13) preserves typed text and focus without clearing on deactivation.
      let entry = RecentSearchEntry(query: "catbird mls", timestamp: Date())
      searchVC.fillRecentSearch(entry)
      #expect(searchVC.searchController.searchBar.text == "catbird mls")
      try await Task.sleep(for: .milliseconds(100))
      #expect(searchVC.searchController.searchBar.text == "catbird mls")
    }
  }
#endif
