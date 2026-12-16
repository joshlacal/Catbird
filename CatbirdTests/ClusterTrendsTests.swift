import Foundation
@testable import Petrel
#if os(iOS)
import SwiftData
import UIKit
#endif
import Testing
@testable import Catbird

@Suite("Cluster Trends")
struct ClusterTrendsTests {

  @Test("Decodes full getClusterTrends response with namer fields")
  func decodesFullClusterTrendsResponse() throws {
    let json = """
    {
      "sourceVersion": "cand5-full-matched",
      "windowHours": 6,
      "baselineHours": 162,
      "refreshedAt": "2026-12-09T17:00:00.000Z",
      "unauthenticated": false,
      "rollupsApplied": [
        {
          "communityId": 105,
          "sceneSlug": "apple-swift-indie",
          "reason": "insufficient_local_trends",
          "addedCount": 2
        }
      ],
      "trends": [
        {
          "trendId": "c105_swift62",
          "dedupKey": "tok:swift62",
          "scope": "community",
          "communityId": 105,
          "communityLabel": "Swift & Indie Apple",
          "sceneSlug": "apple-swift-indie",
          "macroCategory": "software_ai_tech",
          "alsoTrendingInCommunityIds": [204, 311],
          "channel": "multi",
          "signalKey": "swift 6.2",
          "displayName": "Swift 6.2 Concurrency Updates",
          "description": "<b>Developers</b> are discussing   approachable concurrency changes.",
          "category": "technology",
          "label": "swift 6.2",
          "summary": "Fallback summary",
          "feedUri": "at://did:web:intel.catbird.blue/app.bsky.feed.generator/trend-c105_swift62",
          "evidenceFingerprint": "fp-123",
          "metrics": {
            "authors6h": 48,
            "posts6h": 142,
            "expectedAuthors6h": 12.5,
            "burstZ": 4.2,
            "lift": 3.84,
            "rankScore": 0.912,
            "clusterSpecificity": 0.87,
            "engagers6h": 310,
            "likes6h": 920,
            "reposts6h": 180,
            "quoteAuthors6h": 14,
            "replyAuthors6h": 29,
            "globalReplies": 41,
            "globalQuotes": 19,
            "dunkRatio": 0.12
          },
          "anchorPost": { "post": "at://did:plc:abc/app.bsky.feed.post/3k1" },
          "samplePosts": [
            { "post": "at://did:plc:abc/app.bsky.feed.post/3k1" },
            { "post": "at://did:plc:def/app.bsky.feed.post/3k2" }
          ],
          "feedParams": {
            "feed": "at://did:web:intel.catbird.blue/app.bsky.feed.generator/trend-c105_swift62",
            "trendId": "c105_swift62",
            "communityId": 105
          }
        }
      ],
      "cursor": "15"
    }
    """

    let decoded = try JSONDecoder().decode(ClusterTrendsOutput.self, from: Data(json.utf8))
    #expect(decoded.sourceVersion == "cand5-full-matched")
    #expect(decoded.windowHours == 6)
    #expect(decoded.baselineHours == 162)
    #expect(decoded.unauthenticated == false)
    #expect(decoded.rollupsApplied.count == 1)
    #expect(decoded.cursor == "15")

    let trend = try #require(decoded.trends.first)
    #expect(trend.id == "c105_swift62")
    #expect(trend.trendScope == .community)
    #expect(trend.trendChannel == .multi)
    #expect(trend.resolvedDisplayName == "Swift 6.2 Concurrency Updates")
    #expect(trend.resolvedCommunityBadge == "Swift & Indie Apple")
    #expect(
      TrendingTopicPresentation.description(for: trend)
        == "Developers are discussing approachable concurrency changes."
    )
    #expect(
      trend.resolvedFeedURIString
        == "at://did:web:intel.catbird.blue/app.bsky.feed.generator/trend-c105_swift62"
    )
    #expect(trend.resolvedFeedURI != nil)
    #expect(trend.alsoTrendingInCommunityIds == [204, 311])
    #expect(trend.metrics.posts6h == 142)
    #expect(trend.metrics.authors6h == 48)
  }

  @Test("Decodes legacy payload without optional namer fields and falls back cleanly")
  func decodesLegacyPayloadWithFallbacks() throws {
    let json = """
    {
      "sourceVersion": "cand5-full-matched",
      "refreshedAt": "2026-12-09T17:00:00.000Z",
      "trends": [
        {
          "trendId": "sc_rust_1",
          "dedupKey": "url:rust-lang.org/release",
          "scope": "scene_rollup",
          "communityId": 42,
          "communityLabel": "",
          "sceneSlug": "systems-rust",
          "channel": "link",
          "signalKey": "rust-lang.org/release",
          "label": "Rust 1.92 Release Notes",
          "summary": "New async diagnostics and faster incremental builds.",
          "evidenceFingerprint": "fp-rust",
          "metrics": {
            "authors6h": 22,
            "posts6h": 54,
            "expectedAuthors6h": 5.0,
            "burstZ": 3.5,
            "lift": 4.4,
            "rankScore": 0.78,
            "clusterSpecificity": 0.91,
            "engagers6h": 120,
            "likes6h": 410,
            "reposts6h": 95,
            "quoteAuthors6h": 8,
            "replyAuthors6h": 15,
            "globalReplies": 20,
            "globalQuotes": 10,
            "dunkRatio": 0.08
          },
          "feedParams": {
            "feed": "at://did:web:intel.catbird.blue/app.bsky.feed.generator/trend-sc_rust_1",
            "trendId": "sc_rust_1",
            "communityId": 42
          }
        }
      ]
    }
    """

    let decoded = try JSONDecoder().decode(ClusterTrendsOutput.self, from: Data(json.utf8))
    let trend = try #require(decoded.trends.first)
    #expect(trend.trendScope == .sceneRollup)
    #expect(trend.resolvedDisplayName == "Rust 1.92 Release Notes")
    #expect(trend.resolvedCommunityBadge == "Systems Rust")
    #expect(
      TrendingTopicPresentation.description(for: trend)
        == "New async diagnostics and faster incremental builds."
    )
    #expect(
      trend.resolvedFeedURIString
        == "at://did:web:intel.catbird.blue/app.bsky.feed.generator/trend-sc_rust_1"
    )
  }

  @Test("Decodes getClusterTrendFeed response")
  func decodesClusterTrendFeedResponse() throws {
    let json = """
    {
      "trendId": "c105_swift62",
      "feed": [
        { "post": "at://did:plc:abc/app.bsky.feed.post/3k1" },
        { "post": "at://did:plc:def/app.bsky.feed.post/3k2" }
      ],
      "cursor": "30",
      "unauthenticated": false
    }
    """

    let decoded = try JSONDecoder().decode(ClusterTrendFeedOutput.self, from: Data(json.utf8))
    #expect(decoded.trendId == "c105_swift62")
    #expect(decoded.feed.count == 2)
    #expect(decoded.cursor == "30")
  }

  @Test("Deduplicates by trendId and dedupKey while filtering active muted words")
  func deduplicatesAndFiltersMutedWords() {
    let now = Date(timeIntervalSince1970: 1_765_000_000)
    let first = makeTrend(
      id: "t1",
      dedupKey: "tok:sonic4",
      displayName: "Sonic 4 Trailer Reaction",
      communityLabel: "Indie Game Dev"
    )
    let duplicateID = makeTrend(
      id: "t1",
      dedupKey: "tok:other",
      displayName: "Duplicate ID",
      communityLabel: "Indie Game Dev"
    )
    let duplicateKey = makeTrend(
      id: "t2",
      dedupKey: "TOK:SONIC4",
      displayName: "Sonic 4 (Duplicate Key)",
      communityLabel: "Film & Animation"
    )
    let mutedByTitle = makeTrend(
      id: "t3",
      dedupKey: "tok:cafe",
      displayName: "Café Espresso Debate",
      communityLabel: "Specialty Coffee"
    )
    let mutedByCommunity = makeTrend(
      id: "t4",
      dedupKey: "tok:matchday",
      displayName: "Weekend Matchday Thread",
      communityLabel: "Premier League Tactics"
    )
    let expiredMuteSurvivor = makeTrend(
      id: "t5",
      dedupKey: "tok:homelab",
      displayName: "Proxmox Homelab Migration",
      communityLabel: "Hardware & Homelab"
    )

    let mutedWords: [MutedWord] = [
      MutedWord(id: "m1", value: "cafe", targets: ["content"], actorTarget: "all", expiresAt: nil),
      MutedWord(id: "m2", value: "premier league", targets: ["content"], actorTarget: "all", expiresAt: now.addingTimeInterval(3600)),
      MutedWord(id: "m3", value: "proxmox", targets: ["content"], actorTarget: "all", expiresAt: now.addingTimeInterval(-60)),
    ]

    let result = ClusterTrendFilter.prepare(
      [first, duplicateID, duplicateKey, mutedByTitle, mutedByCommunity, expiredMuteSurvivor],
      mutedWords: mutedWords,
      now: now
    )

    #expect(result.map(\.trendId) == ["t1", "t5"])
  }

  @Test("Falls back to global trends when cluster trends are unavailable or empty")
  func safeFallbackBehavior() {
    let sample = [makeTrend(id: "t1", dedupKey: "tok:a", displayName: "Topic A", communityLabel: "Rust")]

    #expect(
      ClusterTrendFilter.effectiveSource(
        requested: .communities,
        clusterTrends: [],
        isClusterTrendsAvailable: false
      ) == .global
    )

    #expect(
      ClusterTrendFilter.effectiveSource(
        requested: .communities,
        clusterTrends: [],
        isClusterTrendsAvailable: true
      ) == .global
    )

    #expect(
      ClusterTrendFilter.effectiveSource(
        requested: .communities,
        clusterTrends: sample,
        isClusterTrendsAvailable: false
      ) == .global
    )

    #expect(
      ClusterTrendFilter.effectiveSource(
        requested: .communities,
        clusterTrends: sample,
        isClusterTrendsAvailable: true
      ) == .communities
    )

    #expect(
      ClusterTrendFilter.effectiveSource(
        requested: .global,
        clusterTrends: sample,
        isClusterTrendsAvailable: true
      ) == .global
    )
  }

  @Test("Formats post/author velocity and lift multiplier")
  func formatsVelocityMetrics() {
    let enUS = Locale(identifier: "en_US")
    #expect(ClusterTrendVelocityFormatter.compactCount(42) == "42")
    #expect(ClusterTrendVelocityFormatter.compactCount(1_450) == "1.4K")
    #expect(ClusterTrendVelocityFormatter.compactCount(2_300_000) == "2.3M")
    #expect(ClusterTrendVelocityFormatter.liftBadgeText(lift: 1.8, locale: enUS) == nil)
    #expect(ClusterTrendVelocityFormatter.liftBadgeText(lift: 3.45, locale: enUS) == "3.5× usual")
  }

  @Test("Parses scoped cluster trend feed URIs and rejects ordinary feed URIs")
  func parsesClusterTrendFeedURIs() {
    #expect(
      ClusterTrendItem.parseTrendFeedURI(
        "at://did:web:intel.catbird.blue/app.bsky.feed.generator/trend-c105_swift-62"
      ) == "c105_swift-62"
    )
    #expect(
      ClusterTrendItem.parseTrendFeedURI(
        "  at://did:web:intel.catbird.blue/app.bsky.feed.generator/trend-sc_rust_1  "
      ) == "sc_rust_1"
    )
    // Ordinary Bluesky feed generator URIs must return nil so standard getFeed routing stays untouched
    #expect(
      ClusterTrendItem.parseTrendFeedURI(
        "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.generator/whats-hot"
      ) == nil
    )
    #expect(
      ClusterTrendItem.parseTrendFeedURI(
        "at://did:web:intel.catbird.blue/app.bsky.feed.generator/discover"
      ) == nil
    )
    // Reject too-short, path-traversing, or malformed IDs
    #expect(
      ClusterTrendItem.parseTrendFeedURI(
        "at://did:web:intel.catbird.blue/app.bsky.feed.generator/trend-ab"
      ) == nil
    )
    #expect(
      ClusterTrendItem.parseTrendFeedURI(
        "at://did:web:intel.catbird.blue/app.bsky.feed.generator/trend-abc/def"
      ) == nil
    )
  }

  @Test("Assembles hydrated trend feed posts preserving server rank order and skipping missing posts")
  func assemblesOrderedClusterTrendFeedPosts() throws {
    let postA = try #require(PreviewFixtures.post(.textShort))
    let postB = try #require(PreviewFixtures.post(.facets))
    let uriA = postA.uri.uriString()
    let uriB = postB.uri.uriString()
    let missingURI = "at://did:plc:missing000000000000000/app.bsky.feed.post/3kmissing"

    // Hydrated dictionary simulates getPosts returning out-of-order and omitting a deleted post
    let hydrated = [
      uriA: postA,
      uriB: postB,
    ]
    let orderedSkeletonURIs = [uriB, missingURI, uriA, uriB]

    let assembled = LiveCatbirdIntelligenceService.assembleOrderedFeedViewPosts(
      orderedURIs: orderedSkeletonURIs,
      hydratedPostsByURI: hydrated
    )

    #expect(assembled.map { $0.post.uri.uriString() } == [uriB, uriA])
  }

  @Test("Decodes optional sceneTitle, prefers honest badge fallback, and deduplicates sample post URIs")
  func sceneTitleAndSamplePostURIs() throws {
    let json = """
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

    let decoded = try JSONDecoder().decode(ClusterTrendsOutput.self, from: Data(json.utf8))
    let trend = try #require(decoded.trends.first)
    #expect(trend.sceneTitle == "Software Engineering, Rust, Swift & Design")
    #expect(trend.resolvedCommunityBadge == "Software Engineering, Rust, Swift & Design")
    #expect(trend.resolvedSamplePostURIs.map { $0.uriString() } == [
      "at://did:plc:abc/app.bsky.feed.post/anchor1",
      "at://did:plc:def/app.bsky.feed.post/sample2",
      "at://did:plc:ghi/app.bsky.feed.post/sample3",
    ])
  }

  @Test("TrendingTopicDisplayItem adapts both global and community trends uniformly")
  func unifiedDisplayItemAdapter() {
    let global = AppBskyUnspeccedDefs.TrendView(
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
    let community = ClusterTrendItem(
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

    let communityItem = TrendingTopicDisplayItem.community(community)
    #expect(communityItem.id == "c105_swift")
    #expect(communityItem.isCommunity)
    #expect(communityItem.title == "Swift 6.2 Strict Concurrency")
    #expect(communityItem.eyebrowText == "iOS & Swift Developers")
    #expect(communityItem.description == "Developers discussing compiler fixes.")
    #expect(communityItem.isHot)
    #expect(communityItem.postCount == 45)
    #expect(communityItem.authorsCount == 18)
    #expect(communityItem.lift == 6.2)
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
    let first = [makeTrend(id: "t1", dedupKey: "tok:a", displayName: "Topic One", communityLabel: "Rust")]
    let second = [makeTrend(id: "t2", dedupKey: "tok:b", displayName: "Topic Two", communityLabel: "Swift")]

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
    let accountDID = "did:plc:interstitialclusterfixture"
    let container = try ModelContainer(
      for: AppSettingsModel.self, Preferences.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    )
    container.mainContext.insert(AppSettingsModel(accountDID: accountDID))
    try container.mainContext.save()
    Self.retainedContainers.append(container)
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

    // 1. Default .communities when both sources exist: top 6 cluster trends + community heading + switcher enabled.
    let bothContent = TrendingFeedContent(trends: [global], clusterTrends: clusters)
    let communitiesModel = TrendingInterstitialModel.make(content: bothContent, appState: appState)
    #expect(communitiesModel.effectiveSource == .communities)
    #expect(communitiesModel.canSwitchTopicSource)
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
    #expect(globalModel.canSwitchTopicSource)
    #expect(globalModel.topicsHeading == TrendingInterstitialLayoutEngine.topicsHeading)
    #expect(globalModel.topics.count == 1)
    #expect(globalModel.topics.first?.layout.title == "Global Topic")

    // 3. When clusterTrends is empty, even .communities falls back cleanly to .global without switcher.
    appState.appSettings.resolvedTrendingTopicsSource = .communities
    let fallbackModel = TrendingInterstitialModel.make(
      content: TrendingFeedContent(trends: [global], clusterTrends: []),
      appState: appState
    )
    #expect(fallbackModel.effectiveSource == .global)
    #expect(!fallbackModel.canSwitchTopicSource)
    #expect(fallbackModel.topicsHeading == TrendingInterstitialLayoutEngine.topicsHeading)
    #expect(fallbackModel.topics.count == 1)
  }
  #endif

  private func makeTrend(
    id: String,
    dedupKey: String,
    displayName: String,
    communityLabel: String,
    description: String? = nil
  ) -> ClusterTrendItem {
    ClusterTrendItem(
      trendId: id,
      dedupKey: dedupKey,
      communityId: 100,
      communityLabel: communityLabel,
      displayName: displayName,
      description: description,
      label: displayName,
      metrics: ClusterTrendMetrics(authors6h: 24, posts6h: 64, burstZ: 3.2, lift: 2.8)
    )
  }
}
