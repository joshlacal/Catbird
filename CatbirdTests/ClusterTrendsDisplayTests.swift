import Foundation
import Testing

@testable import Catbird
@testable import Petrel

#if os(iOS)
  import SwiftData
  import UIKit
#endif

@Suite("Cluster Trends Display")
struct ClusterTrendsDisplayTests {

  @Test("Decodes optional sceneTitle, prefers honest badge fallback, and deduplicates sample post URIs")
  func sceneTitleAndSamplePostURIs() throws {
    let json = Self.sceneTitleFixtureJSON

    let decoded = try JSONDecoder().decode(ClusterTrendsOutput.self, from: Data(json.utf8))
    let trend = try #require(decoded.trends.first)
    #expect(trend.sceneTitle == "Software Engineering, Rust, Swift & Design")
    #expect(trend.resolvedCommunityBadge == "Software Engineering, Rust, Swift & Design")
    #expect(
      trend.resolvedSamplePostURIs.map { $0.uriString() } == [
        "at://did:plc:abc/app.bsky.feed.post/anchor1",
        "at://did:plc:def/app.bsky.feed.post/sample2",
        "at://did:plc:ghi/app.bsky.feed.post/sample3"
      ])
  }

  @Test("TrendingTopicDisplayItem adapts global trends")
  func globalDisplayItemAdapter() {
    let global = Self.globalDisplayFixture()
    let globalItem = TrendingTopicDisplayItem.global(global)
    #expect(globalItem.id == "/profile/trending.bsky.app/feed/aurora-watch")
    #expect(!globalItem.isCommunity)
    #expect(globalItem.title == "Aurora Watch")
    #expect(globalItem.eyebrowText == "Science")
    #expect(globalItem.isHot)
    #expect(globalItem.postCount == 4200)
    #expect(globalItem.authorsCount == nil)
    #expect(globalItem.lift == nil)
    #expect(globalItem.startedAt != nil)
    #expect(globalItem.filterChipKey == "science")
    #expect(globalItem.filterChipTitle == "Science")
    #expect(globalItem.samplePostURIs.isEmpty)
  }

  @Test("Community topics keep their source and preview without unsupported activity claims on iOS")
  func communityDisplayItemAdapter() {
    let community = Self.communityDisplayFixture()
    let communityItem = TrendingTopicDisplayItem.community(community)
    #expect(communityItem.id == "c105_swift")
    #expect(communityItem.isCommunity)
    #expect(communityItem.title == "Swift 6.2 Strict Concurrency")
    #expect(communityItem.eyebrowText == "iOS & Swift Developers")
    #expect(communityItem.description == "Developers discussing compiler fixes.")
    #expect(communityItem.clusterTrend?.metrics == community.metrics)
    #if os(iOS)
      #expect(!communityItem.isHot)
      #expect(communityItem.postCount == nil)
      #expect(communityItem.authorsCount == nil)
      #expect(communityItem.lift == nil)
    #else
      #expect(communityItem.isHot)
      #expect(communityItem.postCount == 45)
      #expect(communityItem.authorsCount == 18)
      #expect(communityItem.lift == 6.2)
    #endif
    #expect(communityItem.startedAt == nil)
    #expect(communityItem.previewKey == "at://did:web:intel.catbird.blue/app.bsky.feed.generator/trend-c105_swift")
    #expect(communityItem.samplePostURIs.map { $0.uriString() } == ["at://did:plc:abc/app.bsky.feed.post/3k1"])
    #expect(communityItem.filterChipKey == "iOS & Swift Developers")
    #expect(communityItem.filterChipTitle == "iOS & Swift Developers")
    #expect(TrendingTopicCategoryStyle.symbol(for: "art_culture") == "paintpalette")
    #expect(TrendingTopicCategoryStyle.symbol(for: "community_meta") == "person.2")
  }

  @Test("Cluster trend memory and disk caches honor fresh age and invalidations")
  @MainActor
  func clusterTrendsCacheAndInvalidation() async throws {
    let suiteName = "blue.catbird.tests.clustertrendscache.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    var currentTime = Date(timeIntervalSince1970: 1_765_000_000)
    let disk = TrendingTopicsDiskCache(defaults: defaults, now: { currentTime })
    let listCache = TrendingTopicListCache(disk: disk, now: { currentTime })
    let accountDID = "did:plc:clustercachetester"
    let first = [makeClusterTrendFixture(id: "t1", dedupKey: "tok:a", displayName: "Topic One", communityLabel: "Rust")]
    let second = [
      makeClusterTrendFixture(id: "t2", dedupKey: "tok:b", displayName: "Topic Two", communityLabel: "Swift")
    ]

    var fetches = 0
    let fetched1 = try await listCache.fetchOrCoalesceClusterTrends(for: accountDID) {
      fetches += 1
      return first
    }
    #expect(fetched1 == first)
    #expect(fetches == 1)
    #expect(disk.loadClusterTrends(accountDID: accountDID)?.trends == first)
    #expect(listCache.cachedClusterTrends(for: accountDID)?.isFresh == true)

    // Within fresh window, returns cached without refetching.
    currentTime = currentTime.addingTimeInterval(60)
    let fetched2 = try await listCache.fetchOrCoalesceClusterTrends(for: accountDID) {
      fetches += 1
      return second
    }
    #expect(fetched2 == first)
    #expect(fetches == 1)

    // Soft invalidation drops memory freshness while retaining disk seed.
    listCache.invalidate()
    let staleFromDisk = try #require(listCache.cachedClusterTrends(for: accountDID))
    #expect(staleFromDisk.trends == first)
    #expect(!staleFromDisk.isFresh)

    // Hard invalidation wipes memory + disk.
    listCache.invalidateIncludingDisk()
    #expect(listCache.cachedClusterTrends(for: accountDID) == nil)
    #expect(disk.loadClusterTrends(accountDID: accountDID) == nil)
  }

  #if os(iOS)
    private struct NoAgePrompt: AgeRegulatoryChecking {
      func preflight() async -> PlatformAgeSignal { .none }
      func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
    }

    @MainActor
    private static var retainedContainers: [ModelContainer] = []

    @Test("TrendingInterstitialModel resolves communities vs global source and maps unified cards")
    @MainActor
    func interstitialModelSourceSelectionAndMapping() async throws {
      let appState = try await Self.makeInterstitialAppState()
      let (global, clusters) = Self.interstitialFixtures()

      // 1. Default .communities when both sources exist: top 6 cluster trends + community heading + switcher enabled.
      let bothContent = TrendingFeedContent(trends: [global], clusterTrends: clusters)
      let communitiesModel = TrendingInterstitialModel.make(content: bothContent, appState: appState)
      #expect(communitiesModel.effectiveSource == .communities)
      #expect(communitiesModel.availableSources == [.communities, .global])
      #expect(communitiesModel.topicsHeading == TrendingInterstitialLayoutEngine.communitiesTopicsHeading)
      #expect(communitiesModel.topics.count == 6)
      #expect(communitiesModel.topics.first?.layout.categoryName == "Community 1")
      #expect(communitiesModel.topics.first?.layout.title == "Cluster Story 1")
      #expect(communitiesModel.topics.first?.symbol == TrendingTopicCategoryStyle.symbol(for: "tech"))

      let typography = TrendingInterstitialTypography.resolved(
        fontManager: appState.fontManager,
        traits: UITraitCollection(preferredContentSizeCategory: .large)
      )
      let communitiesLayout = TrendingInterstitialLayoutEngine.layout(
        communitiesModel.layoutInput(width: 390, typography: typography)
      )
      #expect(communitiesLayout.height > 0)
      #expect(communitiesLayout.topicCards.count == 6)

      // 2. Switching setting to .global shows Global topics and "Trending on Bluesky".
      appState.appSettings.resolvedTrendingTopicsSource = .global
      let globalModel = TrendingInterstitialModel.make(content: bothContent, appState: appState)
      #expect(globalModel.effectiveSource == .global)
      #expect(globalModel.availableSources == [.communities, .global])
      #expect(globalModel.topicsHeading == TrendingInterstitialLayoutEngine.topicsHeading)
      #expect(globalModel.topics.count == 1)
      #expect(globalModel.topics.first?.layout.title == "Global Topic")

      // 3. When clusterTrends is empty, only the Global source is available.
      appState.appSettings.resolvedTrendingTopicsSource = .communities
      let fallbackModel = TrendingInterstitialModel.make(
        content: TrendingFeedContent(trends: [global], clusterTrends: []),
        appState: appState
      )
      #expect(fallbackModel.effectiveSource == .global)
      #expect(fallbackModel.availableSources == [.global])
      #expect(fallbackModel.topicsHeading == TrendingInterstitialLayoutEngine.topicsHeading)
      #expect(fallbackModel.topics.count == 1)
    }

    @MainActor
    private static func makeInterstitialAppState() async throws -> AppState {
      let accountDID = "did:plc:interstitialclusterfixture"
      let container = try ModelContainer(
        for: AppSettingsModel.self, Preferences.self,
        configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
      )
      container.mainContext.insert(AppSettingsModel(accountDID: accountDID))
      try container.mainContext.save()
      retainedContainers.append(container)
      let client = await ATProtoClient(baseURL: try #require(URL(string: "https://interstitial-cluster.invalid")))
      let appState = AppState(userDID: accountDID, client: client, regulatoryChecker: NoAgePrompt())
      appState.initializePreferencesManager(with: container.mainContext)
      for _ in 0..<150 where !appState.appSettings.canEditPersistedSettings {
        try await Task.sleep(for: .milliseconds(20))
      }
      try #require(appState.appSettings.canEditPersistedSettings)
      appState.appSettings.showTrendingTopics = true
      appState.appSettings.showTrendingVideos = false
      appState.appSettings.resolvedTrendingTopicsSource = .communities
      return appState
    }

    private static func interstitialFixtures() -> (AppBskyUnspeccedDefs.TrendView, [ClusterTrendItem]) {
      let global = AppBskyUnspeccedDefs.TrendView(
        topic: "global-1",
        displayName: "Global Topic",
        description: "Global description",
        link: "/profile/trending.bsky.app/feed/global-1",
        startedAt: ATProtocolDate(date: Date()),
        postCount: 2500,
        status: nil,
        category: "science",
        actors: []
      )
      let clusters = (1...8).map { index in
        ClusterTrendItem(
          trendId: "c_\(index)",
          dedupKey: "tok:c_\(index)",
          scope: "community",
          communityId: 100 + index,
          communityLabel: "Community \(index)",
          channel: "anchor",
          signalKey: "signal \(index)",
          displayName: "Cluster Story \(index)",
          description: "Summary \(index)",
          category: "tech",
          label: "signal \(index)",
          metrics: ClusterTrendMetrics(authors6h: 12 + index, posts6h: 30 + index, lift: 3.0)
        )
      }
      return (global, clusters)
    }
  #endif

}

extension ClusterTrendsDisplayTests {
  private static let sceneTitleFixtureJSON = """
    {
      "sourceVersion": "cand5-full-matched",
      "refreshedAt": "2026-12-16T10:00:00.000Z",
      "trends": [
        {
          "trendId": "sc_soft_1",
          "dedupKey": "tok:swift62",
          "scope": "scene_rollup",
          "communityId": 497,
          "communityLabel": "",
          "sceneSlug": "software-systems-design",
          "sceneTitle": "Software Engineering, Rust, Swift & Design",
          "channel": "multi",
          "signalKey": "swift 6.2",
          "displayName": "Swift 6.2",
          "category": "art_culture",
          "label": "swift 6.2",
          "evidenceFingerprint": "fp-1",
          "metrics": {
            "authors6h": 14,
            "posts6h": 28,
            "expectedAuthors6h": 4.0,
            "burstZ": 3.8,
            "lift": 3.5,
            "rankScore": 0.85,
            "clusterSpecificity": 0.9,
            "engagers6h": 42,
            "likes6h": 110,
            "reposts6h": 18,
            "quoteAuthors6h": 5,
            "replyAuthors6h": 9,
            "globalReplies": 12,
            "globalQuotes": 6,
            "dunkRatio": 0.05
          },
          "anchorPost": { "post": "at://did:plc:abc/app.bsky.feed.post/anchor1" },
          "samplePosts": [
            { "post": "at://did:plc:abc/app.bsky.feed.post/anchor1" },
            { "post": "at://did:plc:def/app.bsky.feed.post/sample2" },
            { "post": "invalid-not-a-uri" },
            { "post": "at://did:plc:ghi/app.bsky.feed.post/sample3" }
          ]
        }
      ]
    }
    """

  private static func globalDisplayFixture() -> AppBskyUnspeccedDefs.TrendView {
    AppBskyUnspeccedDefs.TrendView(
      topic: "aurora-watch",
      displayName: "Aurora Watch",
      description: "Northern lights tonight.",
      link: "/profile/trending.bsky.app/feed/aurora-watch",
      startedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_765_000_000)),
      postCount: 4200,
      status: "hot",
      category: "science",
      actors: []
    )
  }

  private static func communityDisplayFixture() -> ClusterTrendItem {
    ClusterTrendItem(
      trendId: "c105_swift",
      dedupKey: "tok:swift",
      scope: "community",
      communityId: 105,
      communityLabel: "iOS & Swift Developers",
      sceneSlug: "software-systems-design",
      sceneTitle: "Software Engineering, Rust, Swift & Design",
      channel: "anchor",
      signalKey: "swift",
      displayName: "Swift 6.2 Strict Concurrency",
      description: "<p>Developers discussing compiler fixes.</p>",
      category: "community_meta",
      label: "swift",
      metrics: ClusterTrendMetrics(authors6h: 18, posts6h: 45, burstZ: 4.1, lift: 6.2),
      anchorPost: ClusterTrendPostRef(post: "at://did:plc:abc/app.bsky.feed.post/3k1")
    )
  }
}
