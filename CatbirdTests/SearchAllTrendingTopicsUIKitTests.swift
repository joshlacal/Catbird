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
        // The invalid-feed fallback commits a search. Cancel it before releasing the fixture.
        self.searchVC.viewModel.resetSearch()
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

    @Test(
      "Both source chips remain selectable while Discovery has no community topics",
      arguments: [false, true])
    func discoverySources(loading: Bool) async throws {
      let fixture = try await makeSearchController(didSuffix: "emptytrends")
      defer { fixture.cleanup() }
      let topic = Self.globalFixture
      let section = TrendingTopicsSection(
        topics: [topic], isLoading: loading, onSelect: { _ in }, onSeeAll: {},
        selectedSource: .communities, onSelectSource: { fixture.searchVC.viewModel.selectedTrendSource = $0 })
      try await withHost(section, fixture: fixture) { view in
        let elements = try await self.readSource(.communities, in: view)
        let text = elements.compactMap(\.label).joined(separator: " ")
        #expect(!text.contains(topic.displayName))
        #expect(!text.contains("Your Communities"))
        if !loading {
          #expect(text.contains("Try Global"))
          try self.capture(view, named: "discovery-empty-communities")
        }
        let global = try #require(elements.first { $0.identifier == "trends.source.global" })
        #expect(global.object.accessibilityActivate())
        #expect(fixture.searchVC.viewModel.selectedTrendSource == .global)
      }
    }

    @Test("All Topics honors an empty choice, live invalidation and source changes")
    func allTopicsLiveSources() async throws {
      let fixture = try await makeSearchController(didSuffix: "switchtrends")
      defer { fixture.cleanup() }
      let model = fixture.searchVC.viewModel
      model.trendingTopics = [Self.globalFixture]
      model.selectedTrendSource = .communities
      let sheet = fixture.searchVC.makeAllTrendingTopicsView()
      try await withHost(sheet, fixture: fixture) { view in
        let initial = try await self.readSource(.communities, in: view)
        #expect(initial.contains { $0.label?.contains("Try Global") == true })
        let global = try #require(initial.first { $0.identifier == "trends.source.global" })
        #expect(global.object.accessibilityActivate())
        _ = try await self.readSource(.global, in: view)
        #expect(model.selectedTrendSource == .global)
        model.trendingTopics = []
        model.clusterTrends = [Self.makeClusterTrend()]
        #expect(sheet.topics.isEmpty)
        #expect(sheet.clusterTrends == model.clusterTrends)
        let emptied = try await self.readSource(.global, in: view, containing: "Try Communities")
        let communities = try #require(emptied.first { $0.identifier == "trends.source.communities" })
        #expect(communities.object.accessibilityActivate())
        _ = try await self.readSource(.communities, in: view, containing: "across the network")
        #expect(model.selectedTrendSource == .communities)
        try self.capture(view, named: "all-topics-communities")
      }
    }

    private func readSource(
      _ source: TrendingTopicsSource, in view: UIView, containing text: String? = nil
    ) async throws -> [AppAccessibility.Element] {
      let expected = "trends.source.\(source.rawValue)"
      let deadline = ContinuousClock.now + .seconds(4)
      var elements: [AppAccessibility.Element] = []
      repeat {
        view.layoutIfNeeded()
        elements = AppAccessibility.elements(in: view)
        let chips = elements.filter { $0.identifier?.hasPrefix("trends.source.") == true }
        let selected = chips.first { $0.traits.contains(.selected) }
        let hasText = text.map { needle in elements.contains { $0.label?.contains(needle) == true } } ?? true
        if selected?.identifier == expected, chips.count == 2, hasText {
          #expect(chips.compactMap(\.identifier) == ["trends.source.global", "trends.source.communities"])
          #expect(chips.allSatisfy { $0.traits.contains(.button) && $0.frame.height >= 44 })
          return elements
        }
        try await Task.sleep(for: .milliseconds(15))
      } while ContinuousClock.now < deadline
      Issue.record("Missing source selection \(expected) or expected trend text")
      return elements
    }

    private func withHost(
      _ content: some View, fixture: SearchControllerFixture, perform: (UIView) async throws -> Void
    ) async throws {
      let restore = AppAccessibility.enable()
      defer { restore() }
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let host = UIHostingController(
        rootView:
          content
          .applyAppStateEnvironment(fixture.appState)
          .environment(fixture.sceneContext)
          .environment(\.fontManager, fixture.appState.fontManager))
      let window = UIWindow(windowScene: scene)
      window.frame = CGRect(x: 0, y: 0, width: 390, height: 820)
      window.rootViewController = host
      window.isHidden = false
      defer {
        window.isHidden = true
        window.rootViewController = nil
      }
      window.layoutIfNeeded()
      try await perform(host.view)
    }

    private func capture(_ view: UIView, named name: String) throws {
      let image = UIGraphicsImageRenderer(bounds: view.bounds).image { _ in
        _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
      }
      Attachment.record(Array(try #require(image.pngData())), named: "\(name).png")
    }

    private static var globalFixture: AppBskyUnspeccedDefs.TrendView {
      .init(
        topic: "astronomy", displayName: "Meteor shower", description: nil, link: "",
        startedAt: ATProtocolDate(date: Date()), postCount: 3, status: "hot", category: "science", actors: [])
    }

    private func makeSearchController(didSuffix: String) async throws -> SearchControllerFixture {
      // Petrel rejects non-network schemes before DNS, even for work scheduled during teardown.
      let baseURL = try #require(URL(string: "catbird-test://search.invalid"))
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
      // withHost mounts the controls under test. Loading the parent also starts the account toolbar.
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
