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

      func publish(_ trend: ClusterTrendItem) async throws {
        searchVC.appStateManager.setLifecycleForTesting(.authenticated(appState))
        searchVC.viewModel.selectedTrendSource = .communities
        _ = try await appState.trendingTopicMediaStore.lists.fetchOrCoalesceClusterTrends(
          for: appState.userDID, force: true
        ) { [trend] }
        try #require(searchVC.viewModel.clusterTrends == [trend])
      }

      func cleanup() {
        if searchVC.appStateManager.lifecycle.appState === appState {
          searchVC.appStateManager.setLifecycleForTesting(.launching)
        }
        TrendingTopicsDiskCache.remove(accountDID: appState.userDID)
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
      try await fixture.publish(trend)

      let sheet = fixture.searchVC.makeAllTrendingTopicsView()
      let select = try #require(sheet.onSelectClusterTrend)
      select(trend)

      let placeholder = fixture.appState.feedGeneratorInfoCache.placeholder(for: expectedURI.uriString())
      #expect(placeholder?.displayName == trend.resolvedDisplayName)
      #expect(fixture.sceneContext.navigationManager.tabPaths[1]?.routes.last == .destination(.feed(expectedURI)))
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
        let current = try await self.readSource(.communities, in: view, containing: "Swift 6.2 Strict Concurrency")
        let labels = current.compactMap(\.label).joined(separator: " ")
        #expect(labels.contains("across the network"))
        for stale in ["Try Communities", "45 posts", "18 people", "Hot", "× usual"] {
          #expect(!labels.contains(stale))
        }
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
          // Capture the selected source, even if VoiceOver changes before the old pixels fade out.
          .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
          }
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

    private static func makeClusterTrend(
      feedUri: String? = nil, title: String = "Swift 6.2 Strict Concurrency", parameters: ClusterTrendFeedParams? = nil
    ) -> ClusterTrendItem {
      ClusterTrendItem(
        trendId: "c105_swift",
        dedupKey: "tok:swift",
        scope: "community",
        communityId: 105,
        communityLabel: "iOS & Swift Developers",
        channel: "anchor",
        signalKey: "swift",
        displayName: title,
        description: "Developers discussing compiler fixes.",
        category: "community_meta",
        label: "swift",
        feedUri: feedUri,
        metrics: ClusterTrendMetrics(authors6h: 18, posts6h: 45, burstZ: 4.1, lift: 6.2),
        feedParams: parameters
      )
    }
  }

  extension SearchAllTrendingTopicsUIKitTests {
    @Test(
      "A malformed or unrelated topic link never starts a broad search",
      arguments: [
        "not a valid uri", "", "at://did:plc:other/app.bsky.feed.generator/topic",
        ClusterTrendItem.feedURIPrefix + "different"
      ])
    func invalidCommunityLink(link: String) async throws {
      let fixture = try await makeSearchController(didSuffix: "invalidlink")
      defer { fixture.cleanup() }
      let searchVC = fixture.searchVC
      let trend = Self.makeClusterTrend(feedUri: link)
      try await fixture.publish(trend)
      let select = try #require(searchVC.makeAllTrendingTopicsView().onSelectClusterTrend)
      let original = searchVC.searchController.searchBar.text
      select(trend)

      #expect(trend.verifiedTrendFeedURI == nil)
      #expect(searchVC.searchController.searchBar.text == original)
      #expect(searchVC.bridgeState.searchText.isEmpty)
      #expect(searchVC.viewModel.searchQuery.isEmpty)
      #expect(!searchVC.viewModel.isCommittedSearch)
      #expect(fixture.sceneContext.navigationManager.tabPaths[1]?.routes.isEmpty != false)
      #expect(fixture.appState.toastManager.currentToast?.icon == "arrow.clockwise")
    }

    @Test("Replacing a topic with the same ID invalidates the old sheet tap")
    func replacedCommunityRow() async throws {
      let fixture = try await makeSearchController(didSuffix: "newrow")
      defer { fixture.cleanup() }
      let trend = Self.makeClusterTrend()
      try await fixture.publish(trend)
      let select = try #require(fixture.searchVC.makeAllTrendingTopicsView().onSelectClusterTrend)
      try await fixture.publish(Self.makeClusterTrend(title: "Updated topic"))
      select(trend)
      #expect(fixture.sceneContext.navigationManager.tabPaths[1]?.routes.isEmpty != false)
      #expect(fixture.appState.feedGeneratorInfoCache.placeholder(for: trend.resolvedFeedURIString) == nil)
      #expect(!fixture.searchVC.viewModel.isCommittedSearch)
    }

    @Test("A callback from an earlier account or scene cannot route even an unchanged row", arguments: [false, true])
    func earlierViewer(retireScene: Bool) async throws {
      let fixture = try await makeSearchController(didSuffix: "oldviewer")
      defer { fixture.cleanup() }
      let trend = Self.makeClusterTrend()
      try await fixture.publish(trend)
      let select = try #require(fixture.searchVC.makeAllTrendingTopicsView().onSelectClusterTrend)
      if retireScene {
        fixture.sceneContext.invalidate()
      } else {
        fixture.searchVC.appStateManager.setLifecycleForTesting(.launching)
        fixture.searchVC.appStateManager.setLifecycleForTesting(.authenticated(fixture.appState))
      }
      select(trend)
      #expect(fixture.sceneContext.navigationManager.tabPaths[1]?.routes.isEmpty != false)
      #expect(fixture.appState.feedGeneratorInfoCache.placeholder(for: trend.resolvedFeedURIString) == nil)
      #expect(!fixture.searchVC.viewModel.isCommittedSearch)
    }

    @Test("The feed parameters and optional URI must agree with the topic")
    func consistentCommunityFeed() {
      let feed = ClusterTrendItem.feedURIPrefix + "c105_swift"
      let correct = ClusterTrendFeedParams(feed: feed, trendId: "c105_swift", communityId: 105)
      #expect(Self.makeClusterTrend(feedUri: feed, parameters: correct).verifiedTrendFeedURI?.uriString() == feed)
      let mismatches = [
        ClusterTrendFeedParams(feed: feed + "_v2", trendId: "c105_swift", communityId: 105),
        ClusterTrendFeedParams(feed: feed, trendId: "different", communityId: 105),
        ClusterTrendFeedParams(feed: feed, trendId: "c105_swift", communityId: 106)
      ]
      for parameters in mismatches {
        #expect(Self.makeClusterTrend(feedUri: feed, parameters: parameters).verifiedTrendFeedURI == nil)
      }
    }

    @Test("The Discovery row rechecks the cache before running a supplied action")
    func withdrawnSelection() async throws {
      let fixture = try await makeSearchController(didSuffix: "oldcard")
      defer { fixture.cleanup() }
      let trend = Self.makeClusterTrend()
      try await fixture.publish(trend)
      var opened: [ClusterTrendItem] = []
      func tap() {
        CommunityTrendNavigation.open(
          trend, displayed: [trend], appState: fixture.appState, scene: fixture.sceneContext
        ) { opened.append($0) }
      }
      tap()
      #expect(opened == [trend])
      fixture.appState.trendingTopicMediaStore.lists.invalidate()
      tap()
      #expect(opened == [trend])
      #expect(fixture.appState.toastManager.currentToast?.icon == "arrow.clockwise")
    }
  }
#endif
