#if os(iOS) && !targetEnvironment(macCatalyst)
  import Foundation
  import Petrel
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  @MainActor
  @Suite("Community feed pagination", .serialized)
  struct FeedCommunityPaginationTests {
    private struct NoAgePrompt: AgeRegulatoryChecking {
      func preflight() async -> PlatformAgeSignal { .none }
      func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
    }

    @MainActor
    private final class Pages {
      var requests: [String?] = []
      var responses: [Result<FeedManager.Page, URLError>]
      var pauseOn: Int?
      var waiting: CheckedContinuation<Void, Never>?

      init(_ responses: [Result<FeedManager.Page, URLError>]) {
        self.responses = responses
      }

      func next(_ cursor: String?) async throws -> FeedManager.Page {
        requests.append(cursor)
        if pauseOn == requests.count {
          await withCheckedContinuation { waiting = $0 }
        }
        guard !responses.isEmpty else { throw URLError(.badServerResponse) }
        return try responses.removeFirst().get()
      }

      func resume() {
        waiting?.resume()
        waiting = nil
      }
    }

    private func makeApp(_ did: String = "did:plc:communitypagefixture") async throws -> AppState {
      let client = await ATProtoClient(baseURL: try #require(URL(string: "https://community-pagination.invalid")))
      return AppState(userDID: did, client: client, regulatoryChecker: NoAgePrompt())
    }

    private func load(
      _ pages: Pages, app: AppState, feedURI: String = OnboardingFirstPartyFeeds.uri(forSlug: "test-topic"),
      filterFirstPage: Bool = false
    ) async throws -> FeedModel {
      let uri = try ATProtocolURI(uriString: feedURI)
      let feed = FetchType.feed(uri)
      let manager = FeedManager(
        client: nil, fetchType: feed,
        fetchOverride: { _, cursor, _ in
          try await pages.next(cursor)
        })
      let model = FeedModel(
        feedManager: manager, appState: app,
        prepareSlices: { slices in
          if filterFirstPage, await pages.requests.count == 1 { return [] }
          return try await PreparedFeedSlice.prepare(slices)
        })
      await model.loadFeedWithFiltering(fetch: feed, filterSettings: app.feedFilterSettings)
      return model
    }

    private func makeRetryPages(filtered: Bool) throws -> Pages {
      let first = try FeedRowTestPosts.cachedPost(postKey: "first").feedViewPostBox.value
      let next = try FeedRowTestPosts.cachedPost(postKey: "next").feedViewPostBox.value
      let hidden = try FeedRowTestPosts.cachedPost(postKey: "hidden").feedViewPostBox.value
      return Pages([
        .success(.init(posts: filtered ? [hidden] : [], cursor: "a")),
        .success(.init(posts: [first], cursor: "b")),
        .success(.init(posts: [first], cursor: "c")),
        .failure(URLError(.timedOut)),
        .success(.init(posts: [next], cursor: nil))
      ])
    }

    @Test(
      "Load More reaches a short page, pauses on duplicates and retries the same cursor",
      arguments: [false, true])
    func readThroughEmptyPages(switchDuringRetry: Bool) async throws {
      let restore = AppAccessibility.enable()
      defer { restore() }
      let app = try await makeApp()
      defer { app.cleanup() }
      let pages = try makeRetryPages(filtered: switchDuringRetry)
      defer { pages.resume() }
      let model = try await load(pages, app: app, filterFirstPage: switchDuringRetry)
      let state = FeedStateManager(appState: app, feedModel: model, feedType: model.lastFeedType)
      defer { if !state.isCleanedUp { state.cleanup() } }
      let context = SceneNavigationContext(appState: app, sceneID: UUID())
      defer { context.invalidate() }
      let controller = FeedCollectionViewControllerIntegrated(
        stateManager: state, viewportState: FeedViewportState(), sceneContext: context,
        navigationPath: .constant(CatbirdNavigationPath()))
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: scene)
      window.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
      // The feed is transparent. Give the test window the canvas normally provided by its shell.
      let theme = CatbirdThemeColors.resolve(
        themeManager: app.themeManager,
        colorScheme: window.traitCollection.userInterfaceStyle == .dark ? .dark : .light,
        contrast: window.traitCollection.accessibilityContrast == .high ? .increased : .standard)
      window.backgroundColor = UIColor(theme.surface(.canvas))
      window.rootViewController = controller
      defer {
        window.isHidden = true
        window.rootViewController = nil
      }
      controller.loadViewIfNeeded()
      let list = try #require(controller.collectionView)
      list.isPrefetchingEnabled = false
      window.isHidden = false
      await controller.performUpdate()
      window.layoutIfNeeded()

      let reader = ReadingContext(
        window: window, list: list, pages: pages, controller: controller, state: state, model: model)
      try await reader.openFirstPage(filtered: switchDuringRetry)
      let (retained, originalY) = try await reader.pauseDuringRetry(filtered: switchDuringRetry)
      if switchDuringRetry {
        let other = try await makeApp("did:plc:othercommunityfixture")
        defer { other.cleanup() }
        try await reader.verifySwitch(to: other, retaining: retained)
      } else {
        try await reader.verifyContinuation(retaining: retained, offset: originalY)
      }
      #expect(pages.requests.count == 5)
    }

    @Test("Repeated and cyclic Discover cursors require a fresh start", arguments: [false, true])
    func cursorCycle(longerCycle: Bool) async throws {
      let app = try await makeApp()
      defer { app.cleanup() }
      let pages = Pages(
        (longerCycle ? ["a", "b", "a", "a"] : ["a", "a", "a"]).map {
          .success(.init(posts: [], cursor: $0))
        })
      let model = try await load(pages, app: app, feedURI: OnboardingFirstPartyFeeds.discoverFeedURI)
      if longerCycle { await model.loadMore() }
      await model.loadMore()
      #expect(model.pageAction == .refresh)
      #expect(!model.hasMore)
      #expect(model.cursor == nil)
      await model.loadMore()
      #expect(pages.responses.count == 1)
      await model.loadFeedWithFiltering(fetch: model.lastFeedType, filterSettings: app.feedFilterSettings)
      #expect(model.pageAction == .loadMore)
      #expect(model.cursor == "a")
    }

    @Test("An empty filtered page keeps the same continuation after a network error")
    func filteredPage() async throws {
      let app = try await makeApp()
      defer { app.cleanup() }
      let first = try FeedRowTestPosts.cachedPost(postKey: "filtered").feedViewPostBox.value
      let pages = Pages([
        .success(.init(posts: [first], cursor: "a")),
        .failure(URLError(.timedOut)),
        .success(.init(posts: [], cursor: nil))
      ])
      let model = try await load(pages, app: app, filterFirstPage: true)
      let state = FeedStateManager(appState: app, feedModel: model, feedType: model.lastFeedType)
      defer { state.cleanup() }
      #expect(state.contentState == .filteredEmpty)
      #expect(model.pageAction == .loadMore)
      await state.loadMore()
      #expect(state.paginationError != nil)
      #expect(state.contentState == .filteredEmpty)
      await state.loadMore()
      #expect(pages.requests == [nil, "a", "a"])
      #expect(state.hasReachedEnd)
      #expect(model.pageAction == nil)
    }

    @Test("Cluster trends continue past empty pages and stop on a cursor cycle", arguments: [false, true])
    func trendPagination(filtered: Bool) async throws {
      let app = try await makeApp()
      defer { app.cleanup() }
      let hidden = try FeedRowTestPosts.cachedPost(postKey: "hidden").feedViewPostBox.value
      let visible = try FeedRowTestPosts.cachedPost(postKey: "visible").feedViewPostBox.value
      let pages = Pages([
        .success(.init(posts: filtered ? [hidden] : [], cursor: "a")),
        .success(.init(posts: [visible], cursor: "b")),
        .success(.init(posts: [], cursor: "a"))
      ])
      let model = try await load(
        pages, app: app, feedURI: ClusterTrendItem.feedURIPrefix + "c105_swift62", filterFirstPage: filtered)
      let state = FeedStateManager(appState: app, feedModel: model, feedType: model.lastFeedType)
      defer { state.cleanup() }
      #expect(model.posts.isEmpty)
      #expect(model.pageAction == .loadMore)
      await state.loadMore()
      #expect(model.posts.count == 1)
      #expect(model.pageAction == nil)
      await state.loadMore()
      #expect(model.pageAction == .refresh)
      #expect(model.cursor == nil && state.hasReachedEnd)
      await state.loadMore()
      #expect(pages.requests == [nil, "a", "b"])
      #expect(model.posts.count == 1)
    }

    @Test(
      "For You and unrelated generators keep regular pagination",
      arguments: [
        OnboardingFirstPartyFeeds.forYouFeedURI,
        ClusterTrendItem.feedURIPrefix + "ab",
        "at://did:web:example.test/app.bsky.feed.generator/trend-c105_swift62"
      ])
    func unrelatedGenerator(feedURI: String) async throws {
      let app = try await makeApp()
      defer { app.cleanup() }
      let pages = Pages([.success(.init(posts: [], cursor: "a"))])
      let model = try await load(pages, app: app, feedURI: feedURI)
      #expect(model.pageAction == nil)
      #expect(model.cursor == "a")
    }
  }

  extension FeedCommunityPaginationTests {
    @MainActor
    private struct ReadingContext {
      let window: UIWindow
      let list: UICollectionView
      let pages: Pages
      let controller: FeedCollectionViewControllerIntegrated
      let state: FeedStateManager
      let model: FeedModel
      let index = IndexPath(item: 0, section: 0)

      private func waitUntil(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !ready(), ContinuousClock.now < deadline {
          try await Task.sleep(for: .milliseconds(10))
        }
        try #require(ready())
      }

      private func record(_ name: String) throws {
        window.layoutIfNeeded()
        var rendered = false
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
          rendered = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        try #require(rendered)
        Attachment.record(Array(try #require(image.pngData())), named: "community-page-\(name).png")
      }

      private func loadMore() -> AppAccessibility.Element? {
        AppAccessibility.elements(in: list).first { $0.identifier == "feed.page.loadMore" }
      }

      private func footer() -> FeedPaginationFooterCell? {
        list.visibleCells.compactMap { $0 as? FeedPaginationFooterCell }.first
      }

      func openFirstPage(filtered: Bool) async throws {
        try await waitUntil { loadMore() != nil }
        #expect(state.posts.isEmpty)
        if filtered {
          let ids = AppAccessibility.elements(in: list).compactMap(\.identifier)
          #expect(ids.contains("feed.filteredEmpty.editFilters"))
          #expect(ids.contains("feed.filteredEmpty.clearQuickFilters"))
        }
        try record(filtered ? "filtered" : "empty")
        #expect(pages.requests == [nil])
        let button = try #require(loadMore())
        #expect(button.traits.contains(.button))
        #expect(button.frame.height >= 44)
        #expect(button.object.accessibilityActivate())
        try await waitUntil { state.posts.count == 1 && state.loadingState == .idle }
        await controller.performUpdate()
        list.layoutIfNeeded()
      }

      func pauseDuringRetry(filtered: Bool) async throws -> (post: CachedFeedViewPost, offset: CGFloat) {
        let retained = try #require(state.posts.first)
        let row = try #require(list.cellForItem(at: index))
        let originalY = row.frame.minY - list.contentOffset.y
        controller.collectionView(list, willDisplay: row, forItemAt: index)
        try await waitUntil { footer()?.state == .action(.loadMore) }
        #expect(pages.requests == [nil, "a", "b"])
        if !filtered { try record("duplicate") }
        #expect(model.cursor == "c")
        controller.collectionView(list, willDisplay: row, forItemAt: index)
        let more = try #require(footer()?.retryButton)
        more.sendActions(for: .primaryActionTriggered)
        more.sendActions(for: .primaryActionTriggered)
        try await waitUntil { footer()?.state == .failed }
        #expect(pages.requests == [nil, "a", "b", "c"])
        if !filtered { try record("retry") }
        #expect(state.posts.first === retained)
        #expect(model.cursor == "c")
        pages.pauseOn = 5
        let retry = try #require(footer()?.retryButton)
        #expect(retry.accessibilityActivate())
        try await waitUntil { pages.waiting != nil }
        #expect(pages.requests == [nil, "a", "b", "c", "c"])
        return (retained, originalY)
      }

      func verifySwitch(to other: AppState, retaining retained: CachedFeedViewPost) async throws {
        let otherModel = FeedModel(
          feedManager: FeedManager(client: nil, fetchType: model.lastFeedType), appState: other)
        let replacementPost = try FeedRowTestPosts.cachedPost(postKey: "other")
        otherModel.posts = [replacementPost]
        let replacement = FeedStateManager(
          appState: other, feedModel: otherModel,
          feedType: model.lastFeedType, initialScenePhase: .background)
        replacement.hasReachedEnd = true
        defer { replacement.cleanup() }
        controller.updateStateManager(replacement, viewportState: FeedViewportState())
        state.cleanup()
        pages.resume()
        try await waitUntil { !model.isLoadingMore }
        await controller.performUpdate()
        #expect(controller.stateManager.posts.map(\.id) == [replacementPost.id])
        #expect(list.numberOfItems(inSection: 0) == 2)
        if let native = list.cellForItem(at: index) as? NativeFeedPostCell {
          #expect(native.postURI == replacementPost.postURIString)
        }
        #expect(model.posts.map(\.id) == [retained.id])
      }

      func verifyContinuation(retaining retained: CachedFeedViewPost, offset originalY: CGFloat) async throws {
        pages.resume()
        try await waitUntil { footer()?.state == .end && state.posts.count == 2 }
        let visible = try #require(list.cellForItem(at: index))
        #expect(state.posts.first === retained)
        #expect(abs(visible.frame.minY - list.contentOffset.y - originalY) < 1)
        #expect(model.cursor == nil)
      }
    }
  }
#endif
