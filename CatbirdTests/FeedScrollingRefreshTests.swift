#if os(iOS) && !targetEnvironment(macCatalyst)
  import Petrel
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird

  extension FeedRefreshCompletionTests {
    @Test("New posts wait until the drag and momentum finish and keep the final reading position")
    func newPostsDuringScroll() async throws {
      let fixture = try await Fixture(initialScenePhase: .background, fetch: FeedManager(client: nil))
      defer { fixture.close() }
      let controller = fixture.controller
      let collection = try #require(controller.collectionView)
      let model = fixture.state.feedModel
      let original = model.posts
      let incoming = try Fixture.makePosts(prefix: "new", count: 9)
      let initialCount = collection.numberOfItems(inSection: 0)

      controller.scrollViewWillBeginDragging(collection)
      collection.scrollToItem(at: IndexPath(item: 2, section: 0), at: .top, animated: false)
      model.posts = Array(incoming.prefix(4)) + original
      await controller.performUpdate()
      #expect(collection.numberOfItems(inSection: 0) == initialCount)

      controller.scrollViewDidEndDragging(collection, willDecelerate: true)
      model.posts = incoming + original
      await controller.performUpdate()
      #expect(collection.numberOfItems(inSection: 0) == initialCount)

      // Keep the part of the post where the reader stopped, even though the response
      // arrived when the reader was several posts higher up the feed.
      collection.scrollToItem(at: IndexPath(item: 6, section: 0), at: .top, animated: false)
      collection.layoutIfNeeded()
      collection.contentOffset.y += 24
      collection.layoutIfNeeded()
      controller.scrollViewDidEndDecelerating(collection)
      let settled = try #require(controller.viewportState.getScrollAnchor())
      #expect(settled.postID == original[6].id)
      try await Self.waitUntil { collection.numberOfItems(inSection: 0) == initialCount + incoming.count }
      await controller.performUpdate()
      collection.layoutIfNeeded()
      let path = IndexPath(item: 6 + incoming.count, section: 0)
      let row = try #require(collection.layoutAttributesForItem(at: path))
      let viewportY = row.frame.minY - collection.contentOffset.y - collection.adjustedContentInset.top
      #expect(abs(viewportY - settled.viewportAnchor.viewportY) < 1)
      try fixture.recordRenderedContent(named: "following-after-scroll", item: path.item)
    }

    @Test("A gap fill waits for release while a normal page at the end can appear during a drag")
    func gapAndPaginationDuringScroll() async throws {
      let fixture = try await Fixture(initialScenePhase: .background, fetch: FeedManager(client: nil))
      defer { fixture.close() }
      let controller = fixture.controller
      let collection = try #require(controller.collectionView)
      let model = fixture.state.feedModel
      let oldCount = collection.numberOfItems(inSection: 0)
      controller.scrollViewWillBeginDragging(collection)
      collection.scrollToItem(at: IndexPath(item: 8, section: 0), at: .top, animated: false)

      model.posts += try Fixture.makePosts(prefix: "older", count: 3)
      await controller.performUpdate()
      #expect(collection.numberOfItems(inSection: 0) == oldCount + 3)

      let missing = try Fixture.makePosts(prefix: "gap", count: 2)
      model.posts.insert(contentsOf: missing, at: 4)
      await controller.performUpdate()
      #expect(collection.numberOfItems(inSection: 0) == oldCount + 3)
      // A later deletion and another page must be reflected even while the gap is held.
      model.posts.removeLast()
      await controller.performUpdate()
      #expect(collection.numberOfItems(inSection: 0) == oldCount + 2)
      model.posts += try Fixture.makePosts(prefix: "tail", count: 4)
      await controller.performUpdate()
      #expect(collection.numberOfItems(inSection: 0) == oldCount + 6)
      controller.scrollViewDidEndDragging(collection, willDecelerate: false)
      try await Self.waitUntil { collection.numberOfItems(inSection: 0) == oldCount + 8 }
    }

    @Test("Home interrupts momentum and reveals the deferred first post")
    func homeRevealsDeferredPosts() async throws {
      let fixture = try await Fixture(initialScenePhase: .background, fetch: FeedManager(client: nil))
      defer { fixture.close() }
      let controller = fixture.controller
      let collection = try #require(controller.collectionView)
      let model = fixture.state.feedModel
      let initialCount = collection.numberOfItems(inSection: 0)
      let incoming = try Fixture.makePosts(prefix: "new", count: 3)

      controller.scrollViewWillBeginDragging(collection)
      collection.scrollToItem(at: IndexPath(item: 10, section: 0), at: .top, animated: false)
      controller.scrollViewDidEndDragging(collection, willDecelerate: true)
      model.posts = incoming + model.posts
      await controller.performUpdate()
      #expect(collection.numberOfItems(inSection: 0) == initialCount)
      controller.scrollToTopAndRefresh()
      try await Self.waitUntil {
        collection.numberOfItems(inSection: 0) == initialCount + incoming.count
          && !controller.isScrollingToTopForTesting
          && abs(ScrollToTopDriver.distanceFromTop(in: collection)) < 1
      }
      try fixture.recordRenderedContent(named: "following-newest-after-home")
    }

    @Test("Switching feeds discards a queued jump to the old feed's newest post")
    func replacementSupersedesJump() async throws {
      let fixture = try await Fixture(initialScenePhase: .background, fetch: FeedManager(client: nil))
      defer { fixture.close() }
      let controller = fixture.controller
      let collection = try #require(controller.collectionView)
      let model = fixture.state.feedModel
      let initialCount = collection.numberOfItems(inSection: 0)
      let replacement = try fixture.makeState(prefix: "replacement", count: 18, scenePhase: .background)
      defer { replacement.cleanup() }
      let viewport = FeedViewportState()
      viewport.setScrollAnchor(
        .init(
          postID: replacement.posts[6].id, offsetFromTop: 18, timestamp: Date()
        ))
      controller.scrollViewWillBeginDragging(collection)
      model.posts.insert(contentsOf: try Fixture.makePosts(prefix: "new", count: 4), at: 0)
      await controller.performUpdate()
      #expect(collection.numberOfItems(inSection: 0) == initialCount)

      controller.scrollToTopAndRefresh()
      controller.updateStateManager(replacement, viewportState: viewport)
      await controller.performUpdate()
      try await Self.waitUntil {
        guard let row = collection.layoutAttributesForItem(at: IndexPath(item: 6, section: 0)) else {
          return false
        }
        return abs(row.frame.minY - collection.contentOffset.y - collection.adjustedContentInset.top + 18) < 2
      }
      #expect(controller.stateManager === replacement)
      #expect(collection.numberOfItems(inSection: 0) == replacement.posts.count + 1)
      #expect(!controller.isScrollingToTopForTesting)
    }

    /// Checking only after the update misses a frame where the new rows briefly replace the
    /// old first row. Track the original row at its new index on every display refresh.
    @MainActor
    private final class FirstPostFrames: NSObject {
      let collection: UICollectionView
      let inserted: Int
      let originalCount: Int
      private(set) var maxDisplacement: CGFloat = 0
      private(set) var framesSinceInsertion = 0
      let originalY: CGFloat

      init(_ collection: UICollectionView, inserted: Int) throws {
        self.collection = collection
        self.inserted = inserted
        let first = try #require(collection.layoutAttributesForItem(at: IndexPath(item: 0, section: 0)))
        originalY = collection.convert(first.frame, to: collection.window).minY
        originalCount = collection.numberOfItems(inSection: 0)
      }

      func start() -> CADisplayLink {
        let link = CADisplayLink(target: self, selector: #selector(sample(_:)))
        link.add(to: .main, forMode: .common)
        return link
      }

      @objc func sample(_: CADisplayLink) {
        guard collection.numberOfItems(inSection: 0) == originalCount + inserted else { return }
        framesSinceInsertion += 1
        guard let row = collection.layoutAttributesForItem(at: IndexPath(item: inserted, section: 0)) else {
          maxDisplacement = .infinity
          return
        }
        let screenY = collection.convert(row.frame, to: collection.window).minY
        maxDisplacement = max(maxDisplacement, abs(screenY - originalY))
      }
    }

    enum ReadingState: String, CaseIterable, Sendable {
      case atTop = "at-top"
      case dragging = "after-release"
      case largeTitle = "large-title"
    }

    @Test("An automatic Following check holds the first post at its screen position", arguments: ReadingState.allCases)
    func followingCheckAtTop(_ reading: ReadingState) async throws {
      let initial = try Fixture.makePosts(prefix: "first", count: 12).map { try $0.feedViewPostBox.value }
      let fresh = try Fixture.makePosts(prefix: "added", count: 5).map { try $0.feedViewPostBox.value }
      let fetch = FeedManager(client: nil) { _, _, since in
        if since == nil {
          return FeedManager.Page(posts: initial, cursor: "tail", startCursor: "head")
        }
        return FeedManager.Page(posts: fresh, cursor: since, startCursor: "next")
      }
      let name = UUID().uuidString
      let defaults = try #require(UserDefaults(suiteName: name))
      defer { defaults.removePersistentDomain(forName: name) }
      let position = FeedReadingPosition(account: "reader", window: nil, defaults: defaults)
      let fixture = try await Fixture(position: position, fetch: fetch, largeTitle: reading == .largeTitle)
      defer { fixture.close() }
      let state = fixture.state
      let controller = fixture.controller
      let collection = try #require(controller.collectionView)
      await state.feedModel.loadFeed(fetch: .timeline)
      await controller.performUpdate()
      let previousHead = try #require(state.posts.first?.id)
      state.headPeekProvider = { _, _ in Array(fresh.prefix(1)) }

      if reading == .largeTitle { try fixture.recordRenderedContent(named: "following-large-title-before") }
      let frames = try FirstPostFrames(collection, inserted: fresh.count)
      let link = frames.start()
      defer { link.invalidate() }

      if reading == .dragging { controller.scrollViewWillBeginDragging(collection) }
      await state.performHeadPeekIfEligible(now: Date(timeIntervalSinceNow: 300))
      // The navigation bar can send a scroll callback while the old first row is still at zero.
      controller.scrollViewDidScroll(collection)
      await controller.performUpdate()
      #expect(state.newPostsCount == fresh.count)
      #expect(state.posts.firstIndex(where: { $0.id == previousHead }) == fresh.count)
      if reading == .dragging {
        controller.scrollViewDidScroll(collection)
        #expect(state.hasNewPosts, "Reaching the old top must not dismiss the new posts button")
        #expect(collection.numberOfItems(inSection: 0) == frames.originalCount)
        controller.scrollViewDidEndDragging(collection, willDecelerate: false)
      }
      try await Self.waitUntil { frames.framesSinceInsertion >= 3 }
      #expect(frames.maxDisplacement < 1)
      #expect(collection.numberOfItems(inSection: 0) == frames.originalCount + fresh.count)
      let row = try #require(collection.layoutAttributesForItem(at: IndexPath(item: fresh.count, section: 0)))
      let finalY = collection.convert(row.frame, to: fixture.window).minY
      #expect(abs(finalY - frames.originalY) < 1)
      #expect(state.hasNewPosts)
      try fixture.recordRenderedContent(named: "following-automatic-\(reading.rawValue)", item: fresh.count)

      collection.contentOffset.y = -collection.adjustedContentInset.top
      controller.scrollViewDidScroll(collection)
      #expect(state.newPostsCount == 0, "Reaching the actual newest row should dismiss the button")
    }

    @MainActor
    private final class CollapsingTitle: NSObject, UICollectionViewDelegate {
      func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView.contentOffset.y > 0, scrollView.contentInset.top == 152 {
          scrollView.contentInset.top = 100
        }
      }
    }

    @Test("A title that shrinks during the first offset change is accounted for before returning")
    func titleShrinksDuringRestore() async throws {
      let fixture = try await Fixture(initialScenePhase: .background, fetch: FeedManager(client: nil))
      defer { fixture.close() }
      let collection = try #require(fixture.controller.collectionView)
      collection.contentInsetAdjustmentBehavior = .never
      collection.contentInset.top = 152
      collection.contentOffset.y = -152
      collection.layoutIfNeeded()
      let delegate = CollapsingTitle()
      collection.delegate = delegate
      defer { collection.delegate = fixture.controller }
      // The former first post is now five rows down. Trigger the inset change from the
      // offset setter itself, without relying on when UIKit schedules a navigation layout.
      let path = IndexPath(item: 5, section: 0)
      let post = FeedViewportAnchor(postID: fixture.state.posts[5].id, viewportY: 0, isAtTop: false)
      let title = try #require(FeedTitleCollapseAnchor(post, in: collection))
      let originalY = collection.convert(CGPoint.zero, to: fixture.window).y
      withExtendedLifetime(delegate) {
        post.restore(in: collection, indexPath: path, titleAnchor: title)
      }
      #expect(collection.adjustedContentInset.top == 100)
      let row = try #require(collection.layoutAttributesForItem(at: path))
      #expect(abs(collection.convert(row.frame, to: fixture.window).minY - originalY) < 1)
    }

    @Test("A stationary touch releases pending work only when the last finger leaves")
    func stationaryTouchRelease() {
      var releases = 0
      let observer = FeedTouchEndObserver { releases += 1 }
      #expect(!observer.cancelsTouchesInView)
      #expect(!observer.delaysTouchesEnded)
      observer.finishTouches(ending: 1, tracked: 2)
      #expect(releases == 0)
      #expect(observer.state == .possible)
      observer.finishTouches(ending: 1, tracked: 1)
      #expect(releases == 1)
    }

    @Test("A late Trending card waits until the reader stops scrolling below its insertion point")
    func lateTrendingDuringScroll() async throws {
      let fixture = try await Fixture(initialScenePhase: .background, fetch: FeedManager(client: nil))
      defer { fixture.close() }
      let controller = fixture.controller
      let collection = try #require(controller.collectionView)
      let initialCount = collection.numberOfItems(inSection: 0)
      let topic = AppBskyUnspeccedDefs.TrendView(
        topic: "fixture", displayName: "Local trend", description: nil, link: "/search?q=fixture",
        startedAt: ATProtocolDate(date: Date()), postCount: 47, status: "hot", category: "technology", actors: [])
      controller.scrollViewWillBeginDragging(collection)
      collection.scrollToItem(at: IndexPath(item: 10, section: 0), at: .top, animated: false)
      collection.layoutIfNeeded()
      controller.setTrendingContent(TrendingFeedContent(trends: [topic]))
      await controller.performUpdate()
      #expect(collection.numberOfItems(inSection: 0) == initialCount)

      controller.scrollViewDidEndDragging(collection, willDecelerate: false)
      let settled = try #require(controller.viewportState.getScrollAnchor())
      try await Self.waitUntil { collection.numberOfItems(inSection: 0) == initialCount + 1 }
      await controller.performUpdate()
      let index = try #require(fixture.state.posts.firstIndex { $0.id == settled.postID })
      #expect(index >= 6)
      let row = try #require(collection.layoutAttributesForItem(at: IndexPath(item: index + 1, section: 0)))
      let viewportY = row.frame.minY - collection.contentOffset.y - collection.adjustedContentInset.top
      #expect(abs(viewportY - settled.viewportAnchor.viewportY) < 1)
    }

    @Test("A whole new page waits for release, but clearing the feed removes every row immediately")
    func replacingAllPostsDuringScroll() async throws {
      let fixture = try await Fixture(initialScenePhase: .background, fetch: FeedManager(client: nil))
      defer { fixture.close() }
      let controller = fixture.controller
      let collection = try #require(controller.collectionView)
      let model = fixture.state.feedModel
      let initialCount = collection.numberOfItems(inSection: 0)
      let replacement = try Fixture.makePosts(prefix: "replacement", count: 8)
      controller.scrollViewWillBeginDragging(collection)
      model.posts = replacement
      await controller.performUpdate()
      #expect(collection.numberOfItems(inSection: 0) == initialCount)

      controller.scrollViewDidEndDragging(collection, willDecelerate: false)
      try await Self.waitUntil { collection.numberOfItems(inSection: 0) == replacement.count + 1 }
      controller.scrollViewWillBeginDragging(collection)
      model.posts = []
      await controller.performUpdate()
      #expect(collection.numberOfItems(inSection: 0) == 0)
      controller.scrollViewDidEndDragging(collection, willDecelerate: false)
    }

    @Test("A refreshed page that reorders old posts or replaces as many as it adds stays stable")
    func overlappingPageDuringScroll() throws {
      let original = try Fixture.makePosts(prefix: "old", count: 6)
      let addition = try Fixture.makePosts(prefix: "new", count: 1)
      let displayed = original.map(\.id)
      let initial = FeedSnapshotPosts(original, previous: [:], invalidated: [], preservingOrderOf: nil)
      let merged = [addition[0], original[3], original[0], original[1], original[2], original[4]]
      let snapshot = FeedSnapshotPosts(
        merged, previous: initial.signatures, invalidated: [original[2].id], preservingOrderOf: displayed)
      #expect(snapshot.deferredPosts == .changes)
      let survivors = Array(displayed.dropLast())
      #expect(snapshot.posts.map(\.id) == survivors)
      #expect(snapshot.changedIDs == [original[2].id])
      #expect(snapshot.byID[original[5].id] == nil)
      #expect(snapshot.byID[addition[0].id] == nil)
      let latest = FeedSnapshotPosts(
        merged, previous: snapshot.signatures, invalidated: [], preservingOrderOf: nil)
      #expect(latest.deferredPosts == .none)
      #expect(latest.posts.map(\.id) == merged.map(\.id))
      #expect(latest.changedIDs == [addition[0].id])
    }
  }
#endif
