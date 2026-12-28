import Foundation
import Observation
import os
@testable import Petrel
import SwiftData
#if os(iOS)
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
    let first = makeClusterTrendFixture(
      id: "t1",
      dedupKey: "tok:sonic4",
      displayName: "Sonic 4 Trailer Reaction",
      communityLabel: "Indie Game Dev"
    )
    let duplicateID = makeClusterTrendFixture(
      id: "t1",
      dedupKey: "tok:other",
      displayName: "Duplicate ID",
      communityLabel: "Indie Game Dev"
    )
    let duplicateKey = makeClusterTrendFixture(
      id: "t2",
      dedupKey: "TOK:SONIC4",
      displayName: "Sonic 4 (Duplicate Key)",
      communityLabel: "Film & Animation"
    )
    let mutedByTitle = makeClusterTrendFixture(
      id: "t3",
      dedupKey: "tok:cafe",
      displayName: "Café Espresso Debate",
      communityLabel: "Specialty Coffee"
    )
    let mutedByCommunity = makeClusterTrendFixture(
      id: "t4",
      dedupKey: "tok:matchday",
      displayName: "Weekend Matchday Thread",
      communityLabel: "Premier League Tactics"
    )
    let expiredMuteSurvivor = makeClusterTrendFixture(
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
    let sample = [makeClusterTrendFixture(id: "t1", dedupKey: "tok:a", displayName: "Topic A", communityLabel: "Rust")]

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
    #expect(
      ClusterTrendVelocityFormatter.postsLabel(count: 3)
        != ClusterTrendVelocityFormatter.postsLabel(count: 51)
    )
    let anchorMetrics = ClusterTrendMetrics(
      authors6h: 3,
      posts6h: 3,
      engagers6h: 60,
      likes6h: 12,
      reposts6h: 48,
      quoteAuthors6h: 1,
      replyAuthors6h: 1
    )
    #expect(ClusterTrendVelocityFormatter.postsLabel(count: anchorMetrics.posts6h) == "3 posts")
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

  @MainActor
  @Test("Mutating selectedTrendSource in read-only mode emits @Observable updates and updates effectiveTrendingSource")
  func readOnlyTrendSourceMutationEmitsObservableUpdatesAndResets() async throws {
    let did = "did:plc:readonlytrendsource-\(UUID().uuidString)"
    defer { TrendingTopicsDiskCache.remove(accountDID: did) }

    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: did, client: client)
    let sample = makeClusterTrendFixture(
      id: "t-readonly",
      dedupKey: "tok:readonly",
      displayName: "Swift Observation",
      communityLabel: "Swift & Indie Apple"
    )
    _ = try await appState.trendingTopicMediaStore.fetchOrCoalesceClusterTrends(for: did) { [sample] }

    let viewModel = RefinedSearchViewModel(appState: appState)
    #expect(!appState.appSettings.canEditPersistedSettings)
    #expect(viewModel.isClusterTrendsAvailable)
    #expect(viewModel.selectedTrendSource == .communities)
    #expect(viewModel.effectiveTrendingSource == .communities)

    let selectedNotifications = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking {
      _ = viewModel.selectedTrendSource
    } onChange: {
      selectedNotifications.withLock { $0 += 1 }
    }

    let effectiveNotifications = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking {
      _ = viewModel.effectiveTrendingSource
    } onChange: {
      effectiveNotifications.withLock { $0 += 1 }
    }

    viewModel.selectedTrendSource = .global
    #expect(selectedNotifications.withLock { $0 } == 1)
    #expect(effectiveNotifications.withLock { $0 } == 1)
    #expect(viewModel.selectedTrendSource == .global)
    #expect(viewModel.effectiveTrendingSource == .global)

    let toggleBackNotifications = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking {
      _ = viewModel.effectiveTrendingSource
    } onChange: {
      toggleBackNotifications.withLock { $0 += 1 }
    }

    viewModel.selectedTrendSource = .communities
    #expect(toggleBackNotifications.withLock { $0 } == 1)
    #expect(viewModel.selectedTrendSource == .communities)
    #expect(viewModel.effectiveTrendingSource == .communities)

    // Switch back to .global ephemerally, then make persisted settings editable and confirm reset.
    viewModel.selectedTrendSource = .global
    #expect(viewModel.selectedTrendSource == .global)

    let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    let container = try ModelContainer(for: AppSettingsModel.self, configurations: config)
    let context = ModelContext(container)
    appState.appSettings.initialize(with: context, accountDID: did)
    #expect(appState.appSettings.canEditPersistedSettings)
    viewModel.syncCachedTrendingContent()
    #expect(viewModel.selectedTrendSource == .communities)
    #expect(viewModel.effectiveTrendingSource == .communities)

    // Verify stale ephemeral state does not resurface if settings become read-only again.
    #expect(appState.appSettings.suspendLocalChanges(for: did))
    #expect(!appState.appSettings.canEditPersistedSettings)
    #expect(viewModel.selectedTrendSource == .communities)

    // Verify account switch invalidation also clears ephemeral state.
    viewModel.selectedTrendSource = .global
    #expect(viewModel.selectedTrendSource == .global)

    await viewModel.handleStateInvalidation(.accountSwitched)
    #expect(viewModel.selectedTrendSource == .communities)
  }
}

func makeClusterTrendFixture(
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
