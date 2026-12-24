#if os(iOS)
  import Foundation
  @testable import Petrel
  import Testing
  import UIKit

  @testable import Catbird

  /// Drive the real navigation control. The old second picker stayed on its initial selection
  /// even after the navigation bar highlighted the newly requested section.
  @MainActor
  @Suite("List and starter pack navigation", .serialized)
  struct ListAndStarterPackNavigationTests {
    @Test("The More badge counts available lists only after the last page")
    func listCount() async throws {
      try await withScreen { app, _, window, server in
        defer { server.releaseHeldPages() }
        let model = ProfileViewModel(
          client: try #require(app.atProtoClient), userDID: ProfileSectionStubServer.ownerDID,
          currentUserDID: app.userDID
        )
        await model.loadProfile()
        try #require(model.profile?.associated?.lists == 26)
        #expect(model.visibleListCount == nil)
        try await model.refreshLists()
        #expect(model.lists.count == 1)
        #expect(model.visibleListCount == nil)

        let next = Task { await model.loadMoreLists() }
        try await PostListTestSupport.waitUntil(window: window, timeout: .seconds(5)) {
          server.heldRequestCount == 1
        }
        server.releaseHeldPages()
        await next.value
        #expect(model.lists.count == 2)
        #expect(model.visibleListCount == 2)

        await model.handleStateInvalidation(.accountSwitched)
        #expect(model.visibleListCount == nil)
      }
    }

    @Test("One tap on People replaces the list feed with members and Posts brings the feed back")
    func curatedList() async throws {
      try await withScreen { app, scene, window, _ in
        let controller = ListDetailViewController(
          listURIString: "at://\(ProfileSectionStubServer.ownerDID)/app.bsky.graph.list/l1",
          appState: app, appStateManager: .isolatedForTesting(), sceneContext: scene,
          shellEnvironment: CatbirdShellEnvironment(), pathBinding: .constant(CatbirdNavigationPath())
        )
        self.show(controller, in: window)
        try await PostListTestSupport.waitUntil(window: window, timeout: .seconds(5)) {
          controller.viewModel?.listDetails != nil
        }
        let model = try #require(controller.viewModel)
        try #require(model.hasPostsFeed)
        let tabs = try #require(controller.navigationItem.titleView as? UISegmentedControl)
        #expect(tabs.numberOfSegments == 2)
        #expect(controller.activeFeedCollectionController != nil)
        self.select(1, in: tabs)
        #expect(controller.activeFeedCollectionController == nil)
        #expect(model.selectedTab == .members)
        try await self.expectContent("List Reader", in: controller, window: window)
        #expect(model.members.map(\.displayName) == ["List Reader"])
        self.select(0, in: tabs)
        #expect(model.selectedTab == .feed)
        #expect(controller.activeFeedCollectionController?.parent === controller)
        self.select(1, in: tabs)
        try await self.expectContent("List Reader", in: controller, window: window)
      }
    }

    @Test("The starter pack's Feeds tab leaves People and returning from Posts keeps tabs in sync")
    func starterPack() async throws {
      try await withScreen { app, scene, window, server in
        let controller = StarterPackViewController(
          uri: try ATProtocolURI(uriString: "at://\(ProfileSectionStubServer.ownerDID)/app.bsky.graph.starterpack/s1"),
          appState: app, appStateManager: .isolatedForTesting(), sceneContext: scene,
          shellEnvironment: CatbirdShellEnvironment(), pathBinding: .constant(CatbirdNavigationPath())
        )
        self.show(controller, in: window)
        try await self.expectContent("List Reader", in: controller, window: window)
        try await PostListTestSupport.waitUntil(window: window, timeout: .seconds(5)) {
          controller.navigationItem.titleView != nil
        }
        let tabs = try #require(controller.navigationItem.titleView as? UISegmentedControl)
        #expect(tabs.numberOfSegments == 3)
        self.select(1, in: tabs)
        try await self.expectContent("No Suggested Feeds", in: controller, window: window)
        self.select(2, in: tabs)
        #expect(controller.activeFeedCollectionController?.parent === controller)
        self.select(1, in: tabs)
        try await self.expectContent("No Suggested Feeds", in: controller, window: window)
        #expect(controller.activeFeedCollectionController == nil)
        self.select(0, in: tabs)
        try await self.expectContent("List Reader", in: controller, window: window)
        #expect(server.starterPackLoads == 1)
      }
    }

    @Test("Packs without a list offer only People and Feeds")
    func packWithoutList() async throws {
      try await withScreen { app, scene, window, server in
        let owner = ProfileSectionStubServer.ownerDID
        let controller = StarterPackViewController(
          uri: try ATProtocolURI(uriString: "at://\(owner)/app.bsky.graph.starterpack/without-list"),
          appState: app, appStateManager: .isolatedForTesting(), sceneContext: scene,
          shellEnvironment: CatbirdShellEnvironment(), pathBinding: .constant(CatbirdNavigationPath())
        )
        self.show(controller, in: window)
        try await PostListTestSupport.waitUntil(window: window, timeout: .seconds(5)) {
          controller.navigationItem.titleView != nil
        }
        let tabs = try #require(controller.navigationItem.titleView as? UISegmentedControl)
        #expect(tabs.numberOfSegments == 2)
        self.select(1, in: tabs)
        try await self.expectContent("No Suggested Feeds", in: controller, window: window)
        #expect(server.starterPackLoads == 1)
      }
    }

    @Test("A moderation list stays people-only")
    func moderationList() async throws {
      try await withScreen { app, scene, window, _ in
        let controller = ListDetailViewController(
          listURIString: "at://\(ProfileSectionStubServer.ownerDID)/app.bsky.graph.list/moderation-list",
          appState: app, appStateManager: .isolatedForTesting(), sceneContext: scene,
          shellEnvironment: CatbirdShellEnvironment(), pathBinding: .constant(CatbirdNavigationPath())
        )
        self.show(controller, in: window)
        try await self.expectContent("List Reader", in: controller, window: window)
        #expect(controller.navigationItem.titleView == nil)
        #expect(controller.activeFeedCollectionController == nil)
      }
    }

    private func withScreen(
      _ body: @MainActor (AppState, SceneNavigationContext, UIWindow, ProfileSectionStubServer) async throws -> Void
    ) async throws {
      let server = ProfileSectionStubProtocol.makeServer()
      defer { ProfileSectionStubProtocol.release(server) }
      let client = try await ModerationStateNetworkHook.withProtocol(ProfileSectionStubProtocol.self) {
        await ATProtoClient(baseURL: server.baseURL)
      }
      let app = AppState(userDID: "did:plc:sectionviewer", client: client)
      let scene = SceneNavigationContext(appState: app, sceneID: UUID())
      let restore = AppAccessibility.enable()
      let windowScene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: windowScene)
      window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
      defer {
        window.isHidden = true
        window.rootViewController = nil
        restore()
        scene.invalidate()
        app.cleanup()
      }
      try await body(app, scene, window, server)
    }

    private func show(_ controller: UIViewController, in window: UIWindow) {
      window.rootViewController = UINavigationController(rootViewController: controller)
      window.makeKeyAndVisible()
      window.layoutIfNeeded()
    }

    private func select(_ index: Int, in control: UISegmentedControl) {
      control.selectedSegmentIndex = index
      control.sendActions(for: .valueChanged)
    }

    private func expectContent(_ text: String, in controller: UIViewController, window: UIWindow) async throws {
      try await PostListTestSupport.waitUntil(window: window, timeout: .seconds(5)) {
        AppAccessibility.elements(in: controller.view).contains { $0.label?.contains(text) == true }
      }
      #expect(
        !AppAccessibility.elements(in: controller.view).contains { $0.label == "Posts" },
        "The navigation bar should be the only place to switch to Posts"
      )
    }
  }
#endif
