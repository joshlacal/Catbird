#if os(iOS)
  import Foundation
  import Petrel
  import Testing
  import UIKit

  @testable import Catbird

  @MainActor
  @Suite("Home community trend navigation", .serialized)
  struct HomeCommunityTrendNavigationTests {
    @MainActor
    private struct Fixture {
      let state: AppState
      let scene: SceneNavigationContext
      let cell = TrendingInterstitialCell(frame: .zero)

      init() async throws {
        let client = await ATProtoClient(baseURL: try #require(URL(string: "catbird-test://home.invalid")))
        let account = "did:plc:home-\(UUID().uuidString.lowercased())"
        state = AppState(userDID: account, client: client)
        scene = SceneNavigationContext(appState: state, sceneID: UUID())
      }

      func cleanup() {
        scene.invalidate()
        TrendingTopicsDiskCache.remove(accountDID: state.userDID)
        state.cleanup()
      }

      func publish(_ rows: [ClusterTrendItem]) async throws {
        _ = try await state.trendingTopicMediaStore.lists.fetchOrCoalesceClusterTrends(
          for: state.userDID, force: true
        ) { rows }
      }

      func card(_ title: String, in content: TrendingFeedContent, sceneOverride: SceneNavigationContext? = nil) throws
        -> TrendingTopicCardView
      {
        cell.configure(.init(content: content, appState: state, sceneContext: sceneOverride ?? scene))
        let size = cell.systemLayoutSizeFitting(
          CGSize(width: 1024, height: 0), withHorizontalFittingPriority: .required,
          verticalFittingPriority: .fittingSizeLevel)
        cell.frame = CGRect(origin: .zero, size: size)
        cell.layoutIfNeeded()
        let cards = cell.contentView.subviews.compactMap { $0 as? UIScrollView }
          .flatMap { $0.subviews.compactMap { $0 as? TrendingTopicCardView } }
        return try #require(cards.first { !$0.isHidden && $0.accessibilityLabel?.contains(title) == true })
      }

      func expectNoRoute(for trend: ClusterTrendItem) {
        #expect(scene.navigationManager.tabPaths.values.allSatisfy { $0.isEmpty })
        #expect(state.feedGeneratorInfoCache.placeholder(for: trend.resolvedFeedURIString) == nil)
      }
    }

    private func trend(
      id: String = "swifts", title: String = "Swifts", scope: String = "community", feed: String? = nil
    ) -> ClusterTrendItem {
      ClusterTrendItem(
        trendId: id, dedupKey: id, scope: scope, communityId: 160, communityLabel: "Birders", sceneTitle: "Nature",
        label: title, feedUri: feed, metrics: .init(authors6h: 12, posts6h: 23))
    }

    @Test("The tapped card opens its own verified feed in Home, even if another row claims its link")
    func sharedLink() async throws {
      let fixture = try await Fixture()
      defer { fixture.cleanup() }
      let target = trend(scope: "scene_rollup")
      let alias = trend(id: "other", title: "Other topic", feed: target.resolvedFeedURIString)
      let rows = [alias, target]
      try await fixture.publish(rows)
      let card = try fixture.card(target.label, in: .init(clusterTrends: rows))
      card.sendActions(for: .touchUpInside)

      let uri = try #require(target.verifiedTrendFeedURI)
      #expect(fixture.scene.navigationManager.tabPaths[0]?.routes == [CatbirdRoute.destination(.feed(uri))])
      #expect(fixture.scene.navigationManager.tabPaths[1]?.isEmpty == true)
      #expect(fixture.state.feedGeneratorInfoCache.placeholder(for: uri.uriString())?.displayName == target.label)
    }

    @Test(
      "Neither a different generator nor a Bluesky link can replace the scoped feed",
      arguments: ["at://did:plc:other/app.bsky.feed.generator/swifts", "/profile/did:plc:other/feed/swifts"])
    func invalidFeed(_ link: String) async throws {
      let fixture = try await Fixture()
      defer { fixture.cleanup() }
      let row = trend(feed: link)
      try await fixture.publish([row])
      let card = try fixture.card(row.label, in: .init(clusterTrends: [row]))
      card.sendActions(for: .touchUpInside)

      #expect(fixture.state.seedClusterTrendFeedPlaceholder(for: row) == nil)
      #expect(fixture.state.toastManager.currentToast?.icon == "arrow.clockwise")
      fixture.expectNoRoute(for: row)
    }

    @Test(
      "A withdrawn row or a different scope with the same ID invalidates the visible card",
      arguments: [false, true])
    func withdrawnOrReplaced(_ replace: Bool) async throws {
      let fixture = try await Fixture()
      defer { fixture.cleanup() }
      let row = trend()
      try await fixture.publish([row])
      let card = try fixture.card(row.label, in: .init(clusterTrends: [row]))
      try await fixture.publish(replace ? [trend(scope: "scene_rollup")] : [])
      card.sendActions(for: .touchUpInside)
      #expect(fixture.state.toastManager.currentToast?.icon == "arrow.clockwise")
      fixture.expectNoRoute(for: row)
    }

    @Test("A reused cell cannot open its replacement row before the replacement is visible")
    func reconfiguration() async throws {
      let fixture = try await Fixture()
      defer { fixture.cleanup() }
      let original = trend()
      let replacement = trend(title: "New topic")
      let card = try fixture.card(original.label, in: .init(clusterTrends: [original]))
      try await fixture.publish([replacement])
      fixture.cell.configure(
        .init(content: .init(clusterTrends: [replacement]), appState: fixture.state, sceneContext: fixture.scene))
      card.sendActions(for: .touchUpInside)
      fixture.expectNoRoute(for: original)
    }

    @Test("Global feed cards still open their Bluesky generator when the local list is absent")
    func globalFallback() async throws {
      let fixture = try await Fixture()
      defer { fixture.cleanup() }
      let row = AppBskyUnspeccedDefs.TrendView(
        topic: "wildlife", displayName: "Wildlife", link: "/profile/did:plc:globalfixture/feed/wildlife",
        startedAt: ATProtocolDate(date: Date()), postCount: 12, actors: [])
      let card = try fixture.card(row.displayName, in: .init(trends: [row]))
      card.sendActions(for: .touchUpInside)
      let uri = try #require(TrendingTopicPreviewPolicy.feedURI(for: row.link))
      #expect(fixture.scene.navigationManager.tabPaths[0]?.routes == [CatbirdRoute.destination(.feed(uri))])
      #expect(fixture.state.feedGeneratorInfoCache.placeholder(for: uri.uriString())?.displayName == row.displayName)
    }

    @Test("A retired scene and another account’s scene both reject a valid topic")
    func invalidScene() async throws {
      let fixture = try await Fixture()
      defer { fixture.cleanup() }
      let other = try await Fixture()
      defer { other.cleanup() }
      let row = trend()
      try await fixture.publish([row])
      let content = TrendingFeedContent(clusterTrends: [row])
      let card = try fixture.card(row.label, in: content, sceneOverride: other.scene)
      card.sendActions(for: .touchUpInside)
      fixture.expectNoRoute(for: row)
      other.expectNoRoute(for: row)

      let own = try fixture.card(row.label, in: content)
      fixture.scene.invalidate()
      own.sendActions(for: .touchUpInside)
      fixture.expectNoRoute(for: row)
    }
  }
#endif
