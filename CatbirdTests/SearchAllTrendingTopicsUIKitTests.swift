#if os(iOS)
  import Foundation
  import Petrel
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  @Suite("Search All Trending Topics UIKit", .serialized)
  @MainActor
  struct SearchAllTrendingTopicsUIKitTests {
    @MainActor
    private struct SearchControllerFixture {
      let appState: AppState
      let sceneContext: SceneNavigationContext
      let searchVC: SearchViewController

      func cleanup() {
        self.sceneContext.invalidate()
        self.appState.cleanup()
      }
    }

    @Test func allTrendingTopicsViewForwardsClusterTrendsSourceAndCallbacks() async throws {
      let fixture = try await self.makeSearchController(didSuffix: "alltopicssheet")
      defer { fixture.cleanup() }
      let searchVC = fixture.searchVC

      let trend = Self.makeClusterTrend()
      _ = try await fixture.appState.trendingTopicMediaStore.lists.fetchOrCoalesceClusterTrends(
        for: fixture.appState.userDID,
        force: true
      ) {
        [trend]
      }
      searchVC.viewModel.selectedTrendSource = .communities

      #expect(searchVC.viewModel.clusterTrends == [trend])
      #expect(searchVC.viewModel.isClusterTrendsAvailable)
      #expect(searchVC.viewModel.effectiveTrendingSource == .communities)

      let sheet = searchVC.makeAllTrendingTopicsView()
      #expect(sheet.topics == searchVC.viewModel.trendingTopics)
      #expect(sheet.clusterTrends == [trend])
      #expect(sheet.onSelectClusterTrend != nil)

      let onSelectSource = try #require(sheet.onSelectSource)
      onSelectSource(.global)
      #expect(searchVC.viewModel.selectedTrendSource == .global)
      #expect(searchVC.viewModel.effectiveTrendingSource == .global)

      onSelectSource(.communities)
      #expect(searchVC.viewModel.selectedTrendSource == .communities)
      #expect(searchVC.viewModel.effectiveTrendingSource == .communities)
    }

    @Test func handleClusterTrendSelectionNavigatesToFeedAndSeedsPlaceholder() async throws {
      let fixture = try await self.makeSearchController(didSuffix: "clustertrendnav")
      defer { fixture.cleanup() }

      let trend = Self.makeClusterTrend()
      let expectedURI = try #require(trend.resolvedFeedURI)

      let sheet = fixture.searchVC.makeAllTrendingTopicsView()
      let select = try #require(sheet.onSelectClusterTrend)
      select(trend)

      let placeholder = fixture.appState.feedGeneratorInfoCache.placeholder(for: expectedURI.uriString())
      #expect(placeholder?.displayName == trend.resolvedDisplayName)
      #expect(fixture.sceneContext.navigationManager.tabPaths[1]?.routes.last == .destination(.feed(expectedURI)))
    }

    @Test func handleClusterTrendSelectionFallsBackToSearchWhenFeedURIIsInvalid() async throws {
      let fixture = try await self.makeSearchController(didSuffix: "clustertrendfallback")
      defer { fixture.cleanup() }
      let searchVC = fixture.searchVC

      let fallbackTrend = Self.makeClusterTrend(feedUri: "not a valid uri")
      #expect(fallbackTrend.resolvedFeedURI == nil)

      let sheet = searchVC.makeAllTrendingTopicsView()
      let select = try #require(sheet.onSelectClusterTrend)
      select(fallbackTrend)

      #expect(searchVC.searchController.searchBar.text == fallbackTrend.resolvedDisplayName)
      #expect(searchVC.bridgeState.searchText == fallbackTrend.resolvedDisplayName)
      #expect(searchVC.viewModel.searchQuery == fallbackTrend.resolvedDisplayName)
      #expect(searchVC.viewModel.isCommittedSearch)
      #expect(fixture.sceneContext.navigationManager.tabPaths[1]?.routes.isEmpty != false)
    }

    private func makeSearchController(didSuffix: String) async throws -> SearchControllerFixture {
      let baseURL = try #require(URL(string: "https://search-all-topics-test.invalid"))
      let client = await ATProtoClient(baseURL: baseURL)
      let did = "did:plc:\(didSuffix)-\(UUID().uuidString.lowercased())"
      let appState = AppState(userDID: did, client: client)
      let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      let manager = AppStateManager.isolatedForTesting()
      let env = CatbirdShellEnvironment()

      var path = CatbirdNavigationPath()
      let pathBinding = Binding(get: { path }, set: { path = $0 })
      let searchVC = SearchViewController(
        appState: appState,
        appStateManager: manager,
        sceneContext: sceneContext,
        shellEnvironment: env,
        pathBinding: pathBinding
      )
      searchVC.loadViewIfNeeded()
      return SearchControllerFixture(appState: appState, sceneContext: sceneContext, searchVC: searchVC)
    }

    private static func makeClusterTrend(feedUri: String? = nil) -> ClusterTrendItem {
      ClusterTrendItem(
        trendId: "c105_swift",
        dedupKey: "tok:swift",
        scope: "community",
        communityId: 105,
        communityLabel: "iOS & Swift Developers",
        channel: "anchor",
        signalKey: "swift",
        displayName: "Swift 6.2 Strict Concurrency",
        description: "Developers discussing compiler fixes.",
        category: "community_meta",
        label: "swift",
        feedUri: feedUri,
        metrics: ClusterTrendMetrics(authors6h: 18, posts6h: 45, burstZ: 4.1, lift: 6.2)
      )
    }
  }
#endif
