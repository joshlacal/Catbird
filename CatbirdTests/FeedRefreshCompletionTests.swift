#if os(iOS) && !targetEnvironment(macCatalyst)
import Foundation
import Petrel
import SwiftUI
import Testing
import UIKit
@testable import Catbird

@MainActor
@Suite("Feed refresh completion", .serialized)
struct FeedRefreshCompletionTests {
  @Test("A snapshot update keeps the pull indicator active until refresh failure completes")
  func pendingRefreshSurvivesSnapshotUpdate() async throws {
    let fixture = try await Fixture()
    defer { fixture.close() }
    let originalIDs = fixture.state.posts.map(\.id)
    let control = try await fixture.startRefresh()

    // This is the same snapshot path reached by loading-state, footer and post
    // observations; it must not complete the pull operation that requested it.
    await fixture.controller.performUpdate()
    #expect(control.isRefreshing,
      "An intermediate snapshot must not finish the refresh control's operation")
    #expect(fixture.refreshIsOwned == true)
    #expect(fixture.state.posts.map(\.id) == originalIDs)
    #expect(fixture.controller.collectionView.numberOfItems(inSection: 0) == originalIDs.count + 1)

    try await Self.waitUntil { !control.isRefreshing }
    #expect(fixture.refreshIsOwned == false)
    #expect(fixture.state.feedLoadError != nil)
    #expect(fixture.state.posts.map(\.id) == originalIDs)
    try fixture.recordRenderedContent(named: "feed-refresh-failure-preserves-content")
  }

  @Test("A skipped refresh ends the pull indicator and preserves existing rows")
  func skippedRefreshFinishes() async throws {
    let fixture = try await Fixture(initialScenePhase: .background)
    defer { fixture.close() }
    let originalIDs = fixture.state.posts.map(\.id)
    let control = try #require(fixture.controller.collectionView.refreshControl)

    control.beginRefreshing()
    control.sendActions(for: .valueChanged)
    try await Self.waitUntil { !control.isRefreshing }

    #expect(fixture.refreshIsOwned == false)
    #expect(fixture.state.loadingState == .idle)
    #expect(fixture.state.posts.map(\.id) == originalIDs)
    #expect(fixture.controller.collectionView.numberOfItems(inSection: 0) == originalIDs.count + 1)
  }

  @Test("Replacing the manager invalidates a refresh before its queued task starts")
  func replacementInvalidatesRefreshBeforeDispatch() async throws {
    let fixture = try await Fixture()
    defer { fixture.close() }
    let replacement = try fixture.makeState(prefix: "replacement", count: 2, scenePhase: .background)
    defer { replacement.cleanup() }
    let replacementIDs = replacement.posts.map(\.id)
    let originalIDs = fixture.state.posts.map(\.id)
    let control = try #require(fixture.controller.collectionView.refreshControl)

    // Keep dispatch and replacement in the same main-actor turn. The target
    // reserves ownership synchronously, but its asynchronous work cannot start.
    control.beginRefreshing()
    control.sendActions(for: .valueChanged)
    #expect(fixture.refreshIsOwned == true)
    fixture.controller.updateStateManager(replacement, viewportState: FeedViewportState())
    #expect(!control.isRefreshing, "A feed replacement must release the old pull indicator immediately")
    #expect(fixture.refreshIsOwned == false)
    await fixture.controller.performUpdate()

    #expect(fixture.controller.stateManager === replacement)
    #expect(fixture.state.loadingState == .idle)
    #expect(fixture.state.posts.map(\.id) == originalIDs)
    #expect(replacement.loadingState == .idle)
    #expect(replacement.posts.map(\.id) == replacementIDs)
    #expect(fixture.controller.collectionView.numberOfItems(inSection: 0) == replacementIDs.count + 1)
    #expect(!control.isRefreshing)
    #expect(fixture.refreshIsOwned == false)
    try fixture.recordRenderedContent(named: "feed-refresh-replacement-content")
  }

    static func waitUntil(_ predicate: () -> Bool) async throws {
      let deadline = ContinuousClock.now + .seconds(3)
      while !predicate(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
      try #require(predicate(), "The expected refresh lifecycle boundary did not complete")
    }

    private struct NoAgePrompt: AgeRegulatoryChecking {
      func preflight() async -> PlatformAgeSignal { .none }
      func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
    }

    @MainActor
    final class Fixture {
      let appState: AppState
      let sceneContext: SceneNavigationContext
      let state: FeedStateManager
      let controller: FeedCollectionViewControllerIntegrated
      let window: UIWindow
      private weak var previousKeyWindow: UIWindow?

      init(
        initialScenePhase: ScenePhase = .active, position: FeedReadingPosition? = nil,
        fetch: FeedManager? = nil, largeTitle: Bool = false
      ) async throws {
        let client = await ATProtoClient(baseURL: URL(string: "https://feed-refresh-completion.invalid")!)
        appState = AppState(
          userDID: "did:plc:feedrefreshfixture", client: client,
          regulatoryChecker: NoAgePrompt())
        sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
        let model = FeedModel(feedManager: fetch ?? FeedManager(client: nil, fetchType: .timeline), appState: appState)
        model.posts = try Self.makePosts(prefix: "original", count: fetch == nil ? 1 : 20)
        state = FeedStateManager(
          appState: appState, feedModel: model, feedType: .timeline,
          initialScenePhase: initialScenePhase)
        state.hasReachedEnd = true
        controller = FeedCollectionViewControllerIntegrated(
          stateManager: state,
          viewportState: FeedViewportState(readingPosition: position), sceneContext: sceneContext,
          navigationPath: .constant(CatbirdNavigationPath()))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 800)
        window.backgroundColor = .systemBackground
        if largeTitle {
          controller.navigationItem.title = "Following"
          controller.navigationItem.largeTitleDisplayMode = .always
          let navigation = UINavigationController(rootViewController: controller)
          navigation.navigationBar.prefersLargeTitles = true
          window.rootViewController = navigation
        } else {
          window.rootViewController = controller
        }
        controller.loadViewIfNeeded()
        controller.collectionView.isPrefetchingEnabled = false
        window.isHidden = false
        await controller.performUpdate()
        window.layoutIfNeeded()
        controller.collectionView.layoutIfNeeded()
        let hasSession = await client.hasValidSession()
        #expect(!hasSession, "The fixture must never use an authenticated session")
      }

    // Reflection is local to the test so production does not expose its private
    // operation ownership merely to wait for the target/action task to enter.
    var refreshIsOwned: Bool? {
      Mirror(reflecting: controller).children.first { $0.label == "isRefreshing" }?.value as? Bool
    }

    func startRefresh() async throws -> UIRefreshControl {
      _ = try #require(refreshIsOwned, "The controller's private refresh ownership must be observable by this fixture")
      let control = try #require(controller.collectionView.refreshControl)
      control.beginRefreshing()
      control.sendActions(for: .valueChanged)
      try await FeedRefreshCompletionTests.waitUntil { self.refreshIsOwned == true }
      return control
    }

    func makeState(prefix: String, count: Int, scenePhase: ScenePhase) throws -> FeedStateManager {
      let model = FeedModel(feedManager: FeedManager(client: nil, fetchType: .timeline), appState: appState)
      model.posts = try Self.makePosts(prefix: prefix, count: count)
      let manager = FeedStateManager(appState: appState, feedModel: model, feedType: .timeline,
        initialScenePhase: scenePhase)
      manager.hasReachedEnd = true
      return manager
    }

      func recordRenderedContent(named name: String, item: Int = 0) throws {
      window.layoutIfNeeded()
      controller.view.layoutIfNeeded()
      controller.collectionView.layoutIfNeeded()
        let cell = try #require(controller.collectionView.cellForItem(at: IndexPath(item: item, section: 0)))
      #expect(cell.window === window)
      // A post row is a native cell showing its post, or hosted SwiftUI content.
      #expect(cell.contentConfiguration != nil || (cell as? NativeFeedPostCell)?.postURI != nil)
      #expect(cell.bounds.width > 0 && cell.bounds.height > 0)
      let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
      var drewHierarchy = false
      let image = renderer.image { _ in
        drewHierarchy = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
      }
      #expect(drewHierarchy)
      Attachment.record(Array(try #require(image.pngData())), named: "\(name).png")
    }

    func close() {
      let becameKey = window.isKeyWindow
      window.isHidden = true
      window.rootViewController = nil
      state.cleanup()
      sceneContext.invalidate()
      appState.cleanup()
      if becameKey { previousKeyWindow?.makeKey() }
    }

      static func makePosts(prefix: String, count: Int) throws -> [CachedFeedViewPost] {
      try (0..<count).map { index in
        let timestamp = ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000))
        let author = AppBskyActorDefs.ProfileViewBasic(
          did: try DID(didString: "did:plc:refreshfixtureauthor"),
          handle: try Handle(handleString: "refresh-author.test"), displayName: "Refresh fixture",
          pronouns: nil, avatar: nil, associated: nil, viewer: nil, labels: nil,
          createdAt: nil, verification: nil, status: nil, debug: nil)
        let record = AppBskyFeedPost(text: "\(prefix) refresh fixture post \(index)",
          entities: nil, facets: nil, reply: nil, embed: nil, langs: nil, labels: nil,
          tags: nil, createdAt: timestamp)
        let post = AppBskyFeedDefs.PostView(
          uri: try ATProtocolURI(uriString: "at://did:plc:refreshfixtureauthor/app.bsky.feed.post/\(prefix)\(index)"),
          cid: CIDString(CID.fromDAGCBOR(Data("\(prefix)-\(index)".utf8))), author: author,
          record: .record(record), embed: nil, bookmarkCount: nil,
          replyCount: 0, repostCount: 0, likeCount: 0, quoteCount: nil,
          indexedAt: timestamp, viewer: nil, labels: nil, threadgate: nil, debug: nil)
        let feedPost = AppBskyFeedDefs.FeedViewPost(post: post, reply: nil, reason: nil,
          feedContext: nil, reqId: nil)
        return try #require(CachedFeedViewPost(from: feedPost, feedType: "timeline"))
      }
    }
  }
}

  // MARK: - Keep My Place

  extension FeedRefreshCompletionTests {
    @Test("Pull joins a head load, keeps the old first row visible and offers the new rows above it")
    func pullKeepsPlace() async throws {
      let name = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: name))
      defer { defaults.removePersistentDomain(forName: name) }
      defaults.set(true, forKey: FeedReadingPosition.preferenceKey)
      let position = FeedReadingPosition(account: "reader", window: nil, defaults: defaults)
      let fresh = try Fixture.makePosts(prefix: "new", count: 3).map { try $0.feedViewPostBox.value }
      let fetch = FeedManager(
        client: nil,
        fetchOverride: { _, _, _ in
          try await Task.sleep(for: .milliseconds(150))
          return FeedManager.Page(posts: fresh, cursor: nil)
        })
      let fixture = try await Fixture(position: position, fetch: fetch)
      defer { fixture.close() }
      let state = fixture.state
      let originalIDs = state.posts.map(\.id)
      let collection = try #require(fixture.controller.collectionView)
      let load = Task { await state.feedModel.loadFeed(fetch: .timeline, strategy: .backgroundRefresh) }
      try await Self.waitUntil { state.feedModel.isBackgroundRefreshing }
      let control = try await fixture.startRefresh()
      await load.value
      try await Self.waitUntil { !control.isRefreshing && fixture.refreshIsOwned == false }
      try await Task.sleep(for: .milliseconds(400))
      collection.layoutIfNeeded()
      #expect(Array(state.posts.dropFirst(3).map(\.id)) == originalIDs)
      #expect(state.newPostsCount == 3)
      #expect(position.load()?.postID == originalIDs.first)
      let row = try #require(collection.layoutAttributesForItem(at: IndexPath(item: 3, section: 0)))
      #expect(abs(row.frame.minY - collection.contentOffset.y - collection.adjustedContentInset.top) < 2)
      try fixture.recordRenderedContent(named: "following-after-pull", item: 3)
    }

    @Test("A short inserted post keeps its jump button until the reader reaches the top")
    func shortInsert() async throws {
      let fixture = try await Fixture()
      defer { fixture.close() }
      let state = fixture.state
      state.showInsertedPosts(count: 1)
      state.updateScrollPosition(distanceFromTop: 64)
      state.headPeekProvider = { _, _ in [] }
      await state.performHeadPeekIfEligible()
      #expect(state.isScrolledAwayFromTop && state.hasNewPosts)
      #expect(state.insertedPostsAreVisible)
      state.updateScrollPosition(distanceFromTop: 0)
      #expect(!state.hasNewPosts)
      #expect(!state.insertedPostsAreVisible)
    }

    @Test("A fresh controller restores the saved post and crop below newer posts")
    func reopenAtSavedPost() async throws {
      let name = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: name))
      defer { defaults.removePersistentDomain(forName: name) }
      defaults.set(true, forKey: FeedReadingPosition.preferenceKey)
      let position = FeedReadingPosition(account: "reader", window: nil, defaults: defaults)
      let id = try Fixture.makePosts(prefix: "original", count: 8)[7].id
      position.save(
        .init(
          postID: id, offsetFromTop: -40, timestamp: Date(timeIntervalSinceNow: -600),
          capturedTopInset: 64))
      let fixture = try await Fixture(position: position, fetch: FeedManager(client: nil))
      defer { fixture.close() }
      let collection = try #require(fixture.controller.collectionView)
      try await Self.waitUntil {
        guard let row = collection.layoutAttributesForItem(at: IndexPath(item: 7, section: 0)) else { return false }
        return abs(row.frame.minY - collection.contentOffset.y - collection.adjustedContentInset.top + 24) < 2
      }
      try fixture.recordRenderedContent(named: "following-reopened", item: 7)
    }

    @Test("Following checks one row, prepends a bounded page, and fills a gap up to its original boundary")
    func followingAutomaticPrepend() async throws {
      let initial = try Fixture.makePosts(prefix: "first", count: 10).map { try $0.feedViewPostBox.value }
      let added = try Fixture.makePosts(prefix: "inserted", count: 16).map { try $0.feedViewPostBox.value }
      let bridge = try Fixture.makePosts(prefix: "bridge", count: 2).map { try $0.feedViewPostBox.value }
      let fetch = FeedManager(client: nil) { _, cursor, since in
        if since == nil {
          return FeedManager.Page(posts: initial, cursor: "tail", startCursor: "head")
        }
        #expect(since == "head")
        if cursor == nil {
          return FeedManager.Page(posts: added, cursor: "middle", startCursor: "next")
        }
        #expect(cursor == "middle")
        return FeedManager.Page(posts: bridge, cursor: "head")
      }
      let fixture = try await Fixture(fetch: fetch)
      defer { fixture.close() }
      let state = fixture.state
      let model = state.feedModel
      await model.loadFeed(fetch: .timeline)
      let old = model.posts.map(\.id)
      #expect(state.usesFollowingV2)
      #expect(model.followingBoundary == "head")
      state.headPeekProvider = { _, limit in
        #expect(limit == 1)
        return Array(added.prefix(1))
      }
      await state.performHeadPeekIfEligible(now: Date(timeIntervalSinceNow: 300))
      #expect(state.insertedPostsAreVisible)
      #expect(state.newPostsCount == 16)
      #expect(model.followingBoundary == "next")
      #expect(Array(state.posts.dropFirst(16).map(\.id)) == old)
      let gap = try #require(model.headGaps.first)
      #expect(gap.since == "head")
      await model.fillHeadGap(near: gap.beforePostID)
      #expect(model.headGaps.isEmpty)
      #expect(model.cursor == "tail")
      #expect(Array(model.posts.dropFirst(18).map(\.id)) == old)
      state.updateScrollPosition(distanceFromTop: 6)
      #expect(state.hasNewPosts)
      state.updateScrollPosition(distanceFromTop: 5)
      #expect(!state.hasNewPosts)
    }

    @Test("Following uses the newest server cursor for deltas and preserves the older-page cursor")
    func boundedRefresh() async throws {
      let initial = try Fixture.makePosts(prefix: "first", count: 10).map { try $0.feedViewPostBox.value }
      let added = try Fixture.makePosts(prefix: "inserted", count: 2).map { try $0.feedViewPostBox.value }
      let fetch = FeedManager(
        client: nil,
        fetchOverride: { _, cursor, since in
          #expect(cursor == nil)
          if since == nil {
            return FeedManager.Page(posts: initial, cursor: "tail", startCursor: "head")
          }
          #expect(since == "head")
          return FeedManager.Page(posts: added, cursor: since, startCursor: "next")
        })
      let fixture = try await Fixture(fetch: fetch)
      defer { fixture.close() }
      let model = fixture.state.feedModel
      await model.loadFeed(fetch: .timeline)
      let old = model.posts.map(\.id)
      #expect(old.count == 10)
      await model.loadFeed(fetch: .timeline, strategy: .keepPlace, isUserInitiated: true)
      #expect(Array(model.posts.dropFirst(2).map(\.id)) == old)
      #expect(model.cursor == "tail")
      #expect(model.headGaps.isEmpty)
      #expect(model.error == nil)
    }
  }
#endif
