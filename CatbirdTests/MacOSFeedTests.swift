#if os(macOS) && DEBUG
  import Foundation
  import Observation
  import Petrel
  import SwiftUI
  import Testing
  @testable import Catbird

  @MainActor
  @Suite("Mac timeline", .serialized)
  struct MacOSFeedTests {
    @Test("A missing or blank profile name still identifies who reposted")
    func repostIdentity() {
      for name in [nil, "", "  \n\t"] {
        #expect(RepostHeaderView.attributionName(displayName: name, handle: "alice.test") == "@alice.test")
      }
      #expect(RepostHeaderView.attributionName(displayName: " Alice ", handle: "alice.test") == "Alice")
    }

    @Test("Creating a new row does not invalidate a visible row's model lookup")
    func unrelatedModelCreation() async throws {
      try await withTimeline { manager, rows in
        let first = manager.viewModel(for: rows[0])
        await confirmation("Unrelated cache insertion", expectedCount: 0) { changed in
          withObservationTracking {
            _ = manager.viewModel(for: rows[0])
          } onChange: {
            changed()
          }
          _ = manager.viewModel(for: rows[1])
        }
        #expect(manager.viewModel(for: rows[0]) === first)
        await confirmation("Displayed post changes still publish") { changed in
          withObservationTracking {
            _ = first.isBookmarked
          } onChange: {
            changed()
          }
          first.isBookmarked.toggle()
        }
      }
    }

    @Test("The offline measurement stays fixed when the timeline becomes active again")
    func fixedMacSample() async throws {
      let session = try await CatbirdCatalogEnvironment.makeSession(
        for: CatbirdCatalogLaunchConfig(), strictOffline: true)
      defer { session.cleanup() }
      let store = FeedStateStore.makeIsolatedMacTestStore()
      defer { store.clearAllStateManagers() }
      let manager = store.stateManager(for: .timeline, appState: session.appState)
      #expect(manager.reconnectRetryKey.isEligible)

      MacOSFeedFixture.preserveMacSample(manager)
      #expect(!manager.reconnectRetryKey.isEligible)
      let restored = store.stateManager(for: .timeline, appState: session.appState)
      #expect(restored === manager)
      #expect(!restored.reconnectRetryKey.isEligible)
    }

    @Test("Only the last five live rows request the next page")
    func paginationThreshold() async throws {
      try await withTimeline { manager, rows in
        #expect(manager.macOSPaginationFooter == .hidden)
        for (index, row) in rows.enumerated() {
          #expect(manager.shouldPrefetchMacOSPage(whenShowing: row) == (index >= rows.count - 5))
        }
        let last = try #require(rows.last)
        let raw = try #require(PreviewFixtures.timeline?.feed.first)
        let replaced = try #require(CachedFeedViewPost(from: raw, feedType: "timeline"))
        replaced.id = last.id
        #expect(!manager.shouldPrefetchMacOSPage(whenShowing: replaced))
        manager.hasReachedEnd = true
        #expect(!manager.shouldPrefetchMacOSPage(whenShowing: last))
        #expect(manager.macOSPaginationFooter == .end)
      }
    }

    @Test("Returning to a timeline resumes the first visible post in that window only")
    func readingPosition() async throws {
      try await withTimeline { manager, rows in
        let store = FeedViewportStore()
        let viewport = store.state(accountDID: "one", feedType: .timeline)
        let visible = [rows[5].id, "removed", rows[3].id, rows[4].id]
        manager.rememberMacOSReadingPosition(visibleIDs: visible, in: viewport)
        let reopened = store.state(accountDID: "one", feedType: .timeline)
        #expect(reopened.getScrollAnchor()?.postID == rows[3].id)
        #expect(store.state(accountDID: "two", feedType: .timeline).getScrollAnchor() == nil)
        #expect(FeedViewportStore().state(accountDID: "one", feedType: .timeline).getScrollAnchor() == nil)

        manager.rememberMacOSReadingPosition(visibleIDs: [], in: viewport)
        #expect(reopened.getScrollAnchor()?.postID == rows[3].id)
        manager.rememberMacOSReadingPosition(visibleIDs: [rows[0].id], in: viewport)
        #expect(reopened.getScrollAnchor() == nil)
      }
    }

    @Test("A refresh that removed every visible post discards the old position")
    func removedAnchor() async throws {
      try await withTimeline { manager, rows in
        let viewport = FeedViewportState()
        manager.rememberMacOSReadingPosition(visibleIDs: [rows[4].id], in: viewport)
        #expect(viewport.getScrollAnchor()?.postID == rows[4].id)
        manager.rememberMacOSReadingPosition(visibleIDs: ["gone"], in: viewport)
        #expect(viewport.getScrollAnchor() == nil)
      }
    }

    @Test("A failed page keeps the timeline and waits for an explicit retry")
    func paginationRetry() async throws {
      try await withTimeline { manager, rows in
        let tail = try #require(rows.last)
        #expect(manager.shouldPrefetchMacOSPage(whenShowing: tail))
        await manager.loadMore()
        #expect(manager.macOSPaginationFooter == .failed)
        #expect(manager.posts.map(\.id) == rows.map(\.id))
        #expect(!manager.shouldPrefetchMacOSPage(whenShowing: tail))

        await manager.loadMore()
        #expect(manager.paginationError == nil)
        #expect(manager.posts.count > rows.count)
        #expect(manager.macOSPaginationFooter == .end)
      }
    }

    @Test("A page with no visible rows still offers the following cursor")
    func emptyIntermediatePage() async throws {
      try await withTimeline(emptyPage: true) { manager, rows in
        await manager.loadMore()
        #expect(manager.posts.map(\.id) == rows.map(\.id))
        #expect(manager.paginationError == nil)
        #expect(manager.macOSPaginationFooter == .hidden)
        let tail = try #require(rows.last)
        #expect(manager.shouldPrefetchMacOSPage(whenShowing: tail))
        await manager.loadMore()
        #expect(manager.posts.count > rows.count)
        #expect(manager.macOSPaginationFooter == .end)
      }
    }

    @Test("A short insert stays visible until the reader returns to the top")
    func newPostThresholds() async throws {
      try await withTimeline { manager, _ in
        manager.updateScrollPosition(distanceFromTop: FeedStateManager.minScrollOffsetForNewPosts)
        #expect(manager.isScrolledAwayFromTop)
        manager.showInsertedPosts(count: 1)
        manager.updateScrollPosition(distanceFromTop: FeedStateManager.scrollDismissNewPostsThreshold)
        #expect(manager.insertedPostsAreVisible)
        manager.updateScrollPosition(distanceFromTop: manager.newPostsDismissDistance)
        #expect(!manager.isScrolledAwayFromTop)
        #expect(!manager.hasNewPosts)
      }
    }

    @Test("AppearanceSettingsView omits iOS-only App Icon and haptics wording on macOS and stays localized")
    func macOSAppearanceCopyOmitsIOSOnlyFeatures() throws {
      let resources = [
        AppearanceSettingsView.accessibilitySummaryResource,
        AppearanceSettingsView.appearanceScopeFooterResource,
        AppearanceSettingsView.resetAppearanceFooterResource
      ]
      for resource in resources {
        #expect(!resource.key.localizedCaseInsensitiveContains("app icon"))
        #expect(!resource.key.localizedCaseInsensitiveContains("haptic"))

        var arabic = resource
        arabic.locale = Locale(identifier: "ar")
        let localizedArabic = String(localized: arabic)
        #expect(!localizedArabic.isEmpty)
        #expect(localizedArabic != resource.key)
      }

      let catalogURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Catbird/Resources/Localizable.xcstrings")
      let data = try Data(contentsOf: catalogURL)
      let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
      let strings = try #require(json["strings"] as? [String: Any])
      let referenceEntry = try #require(strings["Motion, contrast, alt text and haptics"] as? [String: Any])
      let referenceLocales = Set(
        try #require(referenceEntry["localizations"] as? [String: Any]).keys
      )
      #expect(referenceLocales.count == 39)

      for resource in resources {
        let entry = try #require(strings[resource.key] as? [String: Any])
        let localizations = try #require(entry["localizations"] as? [String: Any])
        #expect(Set(localizations.keys) == referenceLocales)
        for locale in referenceLocales {
          let locDict = try #require(localizations[locale] as? [String: Any])
          let unit = try #require(locDict["stringUnit"] as? [String: Any])
          #expect(unit["state"] as? String == "translated")
          let value = try #require(unit["value"] as? String)
          #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
    }

    private func withTimeline(
      emptyPage: Bool = false, _ body: (FeedStateManager, [CachedFeedViewPost]) async throws -> Void
    ) async throws {
      try await withFeed(fetchType: .timeline, emptyPage: emptyPage, body)
    }

    private func withFeed(
      fetchType: FetchType,
      emptyPage: Bool = false,
      _ body: (FeedStateManager, [CachedFeedViewPost]) async throws -> Void
    ) async throws {
      let session = try await CatbirdCatalogEnvironment.makeSession(
        for: CatbirdCatalogLaunchConfig(), strictOffline: true)
      defer { session.cleanup() }
      let posts = try #require(PreviewFixtures.timeline?.feed)
      let rows = try posts.prefix(12).map { post in
        try #require(CachedFeedViewPost(from: post, feedType: fetchType.identifier))
      }
      try #require(rows.count == 12)
      let fetcher = TestPages(next: Array(posts.dropFirst(12).prefix(4)), emptyPage: emptyPage)
      let source = FeedManager(client: nil, fetchType: fetchType) { _, cursor, _ in
        try await fetcher.fetch(cursor: cursor)
      }
      let model = FeedModel(feedManager: source, appState: session.appState)
      await model.restorePersistedPosts(rows, cursor: "page-two")
      let manager = FeedStateManager(appState: session.appState, feedModel: model, feedType: fetchType)
      defer { manager.cleanup() }
      try #require(manager.posts.count >= 6)
      try await body(manager, manager.posts)
    }

    private actor TestPages {
      private var firstAttempt = true
      private let next: [AppBskyFeedDefs.FeedViewPost]
      private let emptyPage: Bool

      init(next: [AppBskyFeedDefs.FeedViewPost], emptyPage: Bool) {
        self.next = next
        self.emptyPage = emptyPage
      }

      func fetch(cursor: String?) throws -> FeedManager.Page {
        if firstAttempt {
          firstAttempt = false
          #expect(cursor == "page-two")
          if emptyPage { return FeedManager.Page(posts: [], cursor: "page-three") }
          throw URLError(.timedOut)
        }
        #expect(cursor == (emptyPage ? "page-three" : "page-two"))
        return FeedManager.Page(posts: next, cursor: nil)
      }
    }
  }

  extension MacOSFeedTests {
    @Test("Shared Mac QA windows share AppState while keeping scene navigation and scroll anchors isolated")
    func sharedQASessionMultiWindowIsolation() async throws {
      let qaStore = MacOSShellQASharedSessionStore()
      let config = CatbirdCatalogLaunchConfig()
      var configureCalls = 0

      let first = try await qaStore.acquireWindowLease(for: config) { _ in
        configureCalls += 1
      }
      let second = try await qaStore.acquireWindowLease(for: config) { _ in
        configureCalls += 1
      }

      #expect(configureCalls == 1)
      #expect(first.isPrimaryWindow)
      #expect(!second.isPrimaryWindow)
      #expect(first.session.appState === second.session.appState)
      #expect(first.sceneContext.sceneID != second.sceneContext.sceneID)
      #expect(qaStore.activeWindowCount == 2)
      #expect(qaStore.hasSharedSession)

      let feedStore = FeedStateStore.makeIsolatedMacTestStore()
      defer { feedStore.clearAllStateManagers() }
      let manager1 = feedStore.stateManager(for: .timeline, appState: first.session.appState)
      let manager2 = feedStore.stateManager(for: .timeline, appState: second.session.appState)
      #expect(manager1 === manager2)
      #expect(!manager1.isCleanedUp)

      // Independent per-window reading anchors.
      let viewport1 = first.sceneContext.feedViewportStore.state(
        accountDID: first.sceneContext.accountDID, feedType: .timeline)
      let viewport2 = second.sceneContext.feedViewportStore.state(
        accountDID: second.sceneContext.accountDID, feedType: .timeline)
      viewport1.setScrollAnchor(.init(postID: "post-a", offsetFromTop: 0, timestamp: Date()))
      viewport2.setScrollAnchor(.init(postID: "post-b", offsetFromTop: 0, timestamp: Date()))
      #expect(viewport1.getScrollAnchor()?.postID == "post-a")
      #expect(viewport2.getScrollAnchor()?.postID == "post-b")

      // Closing Window 2 must leave Window 1 and the shared offline session alive.
      qaStore.releaseWindowLease(second)
      #expect(second.sceneContext.isInvalidated)
      #expect(!first.sceneContext.isInvalidated)
      #expect(qaStore.activeWindowCount == 1)
      #expect(qaStore.hasSharedSession)

      // Closing the final window cleans up the shared session.
      qaStore.releaseWindowLease(first)
      #expect(first.sceneContext.isInvalidated)
      #expect(qaStore.activeWindowCount == 0)
      #expect(!qaStore.hasSharedSession)
    }

    @Test("Returning to a custom feed restores the first visible post and clears at top or after refresh")
    func customFeedReadingPosition() async throws {
      let feedURI = try ATProtocolURI(
        uriString: "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.generator/whats-hot")
      let customFeed: FetchType = .feed(feedURI)

      try await withFeed(fetchType: customFeed) { manager, rows in
        let store = FeedViewportStore()
        let viewport = store.state(accountDID: "one", feedType: customFeed)
        let visible = [rows[5].id, "removed", rows[3].id, rows[4].id]
        manager.rememberMacOSReadingPosition(visibleIDs: visible, in: viewport)

        let reopened = store.state(accountDID: "one", feedType: customFeed)
        #expect(reopened.getScrollAnchor()?.postID == rows[3].id)
        #expect(store.state(accountDID: "two", feedType: customFeed).getScrollAnchor() == nil)
        #expect(store.state(accountDID: "one", feedType: .timeline).getScrollAnchor() == nil)

        manager.rememberMacOSReadingPosition(visibleIDs: [], in: viewport)
        #expect(reopened.getScrollAnchor()?.postID == rows[3].id)

        manager.rememberMacOSReadingPosition(visibleIDs: [rows[0].id], in: viewport)
        #expect(reopened.getScrollAnchor() == nil)

        manager.rememberMacOSReadingPosition(visibleIDs: [rows[4].id], in: viewport)
        #expect(reopened.getScrollAnchor()?.postID == rows[4].id)

        manager.rememberMacOSReadingPosition(visibleIDs: ["gone"], in: viewport)
        #expect(reopened.getScrollAnchor() == nil)
      }
    }

    @Test("Two windows viewing the same custom feed maintain independent reading positions")
    func customFeedMultiWindowIsolation() async throws {
      let feedURI = try ATProtocolURI(
        uriString: "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.generator/whats-hot")
      let customFeed: FetchType = .feed(feedURI)

      try await withFeed(fetchType: customFeed) { manager, rows in
        let windowOne = FeedViewportStore(sceneID: UUID())
        let windowTwo = FeedViewportStore(sceneID: UUID())
        let account = "did:plc:reader"

        let viewportOne = windowOne.state(accountDID: account, feedType: customFeed)
        let viewportTwo = windowTwo.state(accountDID: account, feedType: customFeed)

        manager.rememberMacOSReadingPosition(visibleIDs: [rows[2].id, rows[3].id], in: viewportOne)
        manager.rememberMacOSReadingPosition(visibleIDs: [rows[5].id], in: viewportTwo)

        #expect(windowOne.state(accountDID: account, feedType: customFeed).getScrollAnchor()?.postID == rows[2].id)
        #expect(windowTwo.state(accountDID: account, feedType: customFeed).getScrollAnchor()?.postID == rows[5].id)

        manager.rememberMacOSReadingPosition(visibleIDs: [rows[0].id], in: viewportOne)
        #expect(windowOne.state(accountDID: account, feedType: customFeed).getScrollAnchor() == nil)
        #expect(windowTwo.state(accountDID: account, feedType: customFeed).getScrollAnchor()?.postID == rows[5].id)
      }
    }

    @Test("Feedback-enabled custom feed rows keep post.id identity for restoration and scroll-to-top")
    func feedbackEnabledCustomFeedRowIdentity() async throws {
      let feedURI = try ATProtocolURI(
        uriString: "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.generator/whats-hot")
      let customFeed: FetchType = .feed(feedURI)
      let target = FeedInteractionTarget(
        feedURI: feedURI.uriString(), generatorDID: "did:web:discover.bsky.app")

      try await withFeed(fetchType: customFeed) { manager, rows in
        let firstPost = try #require(rows.first)
        let midPost = rows[3]
        let row = FeedPostRow(
          viewModel: manager.viewModel(for: firstPost),
          navigationPath: .constant(CatbirdNavigationPath()),
          feedTypeIdentifier: customFeed.identifier,
          tracksVisibilityForFeedback: true
        )

        #expect(row.id == firstPost.id)
        #expect(FeedPostRow.macOSRowID(postID: firstPost.id, feedInteractionTarget: target) == firstPost.id)
        #expect(FeedPostRow.macOSRowID(postID: firstPost.id, feedInteractionTarget: nil) == firstPost.id)
        #expect(
          FeedPostRow.macOSRowID(postID: firstPost.id, feedInteractionTarget: target) == manager.posts.first?.id)

        let midRowID = FeedPostRow.macOSRowID(postID: midPost.id, feedInteractionTarget: target)
        let viewport = FeedViewportStore().state(accountDID: "one", feedType: customFeed)
        manager.rememberMacOSReadingPosition(visibleIDs: [midRowID], in: viewport)
        #expect(viewport.getScrollAnchor()?.postID == midPost.id)
      }
    }
  }
#endif
