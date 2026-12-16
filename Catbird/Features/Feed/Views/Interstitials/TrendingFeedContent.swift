import Petrel
import SwiftUI

/// Trending topics and videos shown inside the home feed (`TrendingInterstitialCell`).
struct TrendingFeedContent: Equatable {
    var trends: [AppBskyUnspeccedDefs.TrendView] = []
    var clusterTrends: [ClusterTrendItem] = []
    var videos: [AppBskyFeedDefs.FeedViewPost] = []

    init(
        trends: [AppBskyUnspeccedDefs.TrendView] = [],
        clusterTrends: [ClusterTrendItem] = [],
        videos: [AppBskyFeedDefs.FeedViewPost] = []
    ) {
        self.trends = trends
        self.clusterTrends = clusterTrends
        self.videos = videos
    }

    var isEmpty: Bool { trends.isEmpty && clusterTrends.isEmpty && videos.isEmpty }

    struct LoadOutcome: Equatable {
        var content: TrendingFeedContent
        var trendsFailed: Bool
        var videosFailed: Bool
    }

    /// Loads both lists, reusing what Search or an earlier load fetched within
    /// `TrendingTopicListCache.freshAge` unless `force` (pull to refresh) asks for new ones.
    @MainActor
    static func load(appState: AppState, displayScale: CGFloat, force: Bool = false) async -> Self {
        await loadOutcome(appState: appState, displayScale: displayScale, force: force).content
    }

    @MainActor
    static func loadOutcome(appState: AppState, displayScale: CGFloat, force: Bool = false) async -> LoadOutcome {
        let seededClusterTrends = seedCachedClusterTrends(appState: appState)
        if !seededClusterTrends.isEmpty {
            appState.trendingTopicMediaStore.registerClusterTrends(seededClusterTrends)
        }
        refreshClusterTrendsInBackgroundIfNeeded(appState: appState, displayScale: displayScale, force: force)
        async let trends = loadTrends(appState: appState, displayScale: displayScale, force: force)
        async let videos = loadVideos(appState: appState, force: force)
        let (trendsResult, videosResult) = await (trends, videos)
        let latestClusterTrends = seedCachedClusterTrends(appState: appState)
        let resolvedClusterTrends = latestClusterTrends.isEmpty ? seededClusterTrends : latestClusterTrends
        if !resolvedClusterTrends.isEmpty {
            appState.trendingTopicMediaStore.registerClusterTrends(resolvedClusterTrends)
            let effectiveSource = ClusterTrendFilter.effectiveSource(
                requested: appState.appSettings.resolvedTrendingTopicsSource,
                clusterTrends: resolvedClusterTrends,
                isClusterTrendsAvailable: true
            )
            if effectiveSource == .communities {
                appState.prefetchTopicPreviews(
                    clusterTrends: resolvedClusterTrends,
                    displayScale: displayScale,
                    owner: .timeline
                )
            }
        }
        return LoadOutcome(
            content: Self(
                trends: trendsResult.items,
                clusterTrends: resolvedClusterTrends,
                videos: videosResult.items
            ),
            trendsFailed: trendsResult.failed,
            videosFailed: videosResult.failed
        )
    }

    @MainActor
    static func seedCachedClusterTrends(appState: AppState) -> [ClusterTrendItem] {
        guard appState.appSettings.showTrendingTopics,
              !appState.isAccountSwitchSuspended else {
            return []
        }
        let viewerDID = appState.userDID
        guard !viewerDID.isEmpty,
              let cached = appState.trendingTopicMediaStore.cachedClusterTrends(for: viewerDID) else {
            return []
        }
        let mutedWords = (try? appState.preferencesManager.getLocalPreferences())?.mutedWords ?? []
        return ClusterTrendFilter.prepare(cached.trends, mutedWords: mutedWords)
    }

    /// Refreshes localized cluster trends off the critical Global-trends/videos path and writes
    /// into `TrendingTopicListCache` so `FeedStateManager` and Search adopt updates reactively.
    @MainActor
    static func refreshClusterTrendsInBackgroundIfNeeded(
        appState: AppState,
        displayScale: CGFloat,
        force: Bool = false
    ) {
        guard appState.appSettings.showTrendingTopics,
              !appState.isAccountSwitchSuspended,
              appState.trendingTopicMediaStore.lists.admitsRequests(),
              let client = appState.atProtoClient else {
            return
        }
        let viewerDID = appState.userDID
        guard !viewerDID.isEmpty else { return }
        if !force,
           let cached = appState.trendingTopicMediaStore.cachedClusterTrends(for: viewerDID),
           cached.isFresh {
            return
        }
        Task { @MainActor in
            do {
                let rawTrends = try await appState.trendingTopicMediaStore.fetchOrCoalesceClusterTrends(
                    for: viewerDID,
                    force: force
                ) { [appState] in
                    let intelService = LiveCatbirdIntelligenceService(appState: appState, client: client)
                    let response = try await intelService.getClusterTrends(
                        communityIds: nil,
                        sceneSlug: nil,
                        scope: "auto",
                        dedup: true,
                        excludePolitical: true,
                        includePosts: true,
                        limit: 15,
                        cursor: nil
                    )
                    guard !Task.isCancelled, !appState.isAccountSwitchSuspended, appState.userDID == viewerDID else {
                        throw CancellationError()
                    }
                    return response.trends
                }
                guard !Task.isCancelled, !appState.isAccountSwitchSuspended, appState.userDID == viewerDID else {
                    return
                }
                let mutedWords = (try? appState.preferencesManager.getLocalPreferences())?.mutedWords ?? []
                let prepared = ClusterTrendFilter.prepare(rawTrends, mutedWords: mutedWords)
                if !prepared.isEmpty {
                    appState.trendingTopicMediaStore.registerClusterTrends(prepared)
                    if appState.appSettings.resolvedTrendingTopicsSource == .communities {
                        appState.prefetchTopicPreviews(
                            clusterTrends: prepared,
                            displayScale: displayScale,
                            owner: .timeline
                        )
                    }
                }
            } catch {
                // Keep decoupled from Global trends, Trending Videos, and feed startup.
            }
        }
    }

  /// Search, timeline, and the widget share one account-bound request. The widget
  /// calls just this part, avoiding image prefetches and video requests.
  @MainActor
  static func fetchTopics(
    appState: AppState, client: ATProtoClient, force: Bool = false
  ) async throws -> [AppBskyUnspeccedDefs.TrendView] {
    let viewerDID = appState.userDID
    return try await appState.trendingTopicMediaStore.fetchOrCoalesceTrends(for: viewerDID, force: force) {
      guard !Task.isCancelled, !appState.isAccountSwitchSuspended,
        appState.atProtoClient === client
      else { throw CancellationError() }
      let (_, output) = try await BlueskyTopicsHeader.perform(client: client) {
        try await client.app.bsky.unspecced.getTrends(input: .init(limit: 10))
      }
      guard !Task.isCancelled, !appState.isAccountSwitchSuspended, appState.userDID == viewerDID,
        appState.atProtoClient === client
      else { throw CancellationError() }
      return output?.trends ?? []
    }
  }

  @MainActor
    private static func loadTrends(
        appState: AppState, displayScale: CGFloat, force: Bool
    ) async -> (items: [AppBskyUnspeccedDefs.TrendView], failed: Bool) {
        guard appState.appSettings.showTrendingTopics, let client = appState.atProtoClient else {
            return ([], false)
        }
        let viewerDID = appState.userDID
        do {
      let trends = try await fetchTopics(appState: appState, client: client, force: force)
            guard !Task.isCancelled, !appState.isAccountSwitchSuspended, appState.userDID == viewerDID else {
                return ([], false)
            }
            appState.prefetchTrendingFeedGenerators(for: trends)
            appState.prefetchTopicPreviews(trends: trends, displayScale: displayScale, owner: .timeline)
            return (trends, false)
        } catch {
            // Never a stored list here: an empty set plus `failed: true` tells FeedStateManager to retry on the next appear.
            return ([], true)
        }
    }

    @MainActor
    private static func loadVideos(
        appState: AppState, force: Bool
    ) async -> (items: [AppBskyFeedDefs.FeedViewPost], failed: Bool) {
        guard appState.appSettings.showTrendingVideos, let client = appState.atProtoClient else {
            return ([], false)
        }
        let viewerDID = appState.userDID
        do {
            let posts = try await appState.trendingTopicMediaStore.fetchOrCoalesceVideos(for: viewerDID, force: force) {
                let input = AppBskyFeedGetFeed.Parameters(
                    feed: try ATProtocolURI(uriString: TrendingVideosSection.thevidsURI),
                    limit: 10,
                    cursor: nil
                )
                let (_, response) = try await BlueskyTopicsHeader.performFeed(feedURI: input.feed.uriString(), client: client) {
                    try await client.app.bsky.feed.getFeed(input: input)
                }
                guard !Task.isCancelled, !appState.isAccountSwitchSuspended, appState.userDID == viewerDID else {
                    throw CancellationError()
                }
                return response?.feed ?? []
            }
            guard !Task.isCancelled, !appState.isAccountSwitchSuspended, appState.userDID == viewerDID else {
                return ([], false)
            }
            // Previews the account's policy filters from lists are not kept; the
            // section re-filters with the live policy and covers moderated thumbnails.
            return (TrendingVideoModeration.listed(posts, policy: appState.moderationPolicy), false)
        } catch {
            return ([], true)
        }
    }
}
