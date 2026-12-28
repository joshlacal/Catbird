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
  static func loadOutcome(appState: AppState, displayScale: CGFloat, force: Bool = false) async -> LoadOutcome {
    let viewerDID = appState.userDID
    refreshClusterTrendsInBackgroundIfNeeded(appState: appState, displayScale: displayScale, force: force)
    async let trends = loadTrends(appState: appState, displayScale: displayScale, force: force)
    async let videos = loadVideos(appState: appState, force: force)
    let (trendsResult, videosResult) = await (trends, videos)
    // A refresh may have replaced or withdrawn the list while Global and videos loaded.
    let current = appState.userDID == viewerDID ? seedCachedClusterTrends(appState: appState) : []
    return LoadOutcome(
      content: Self(
        trends: trendsResult.items,
        clusterTrends: current,
        videos: videosResult.items
      ),
      trendsFailed: trendsResult.failed,
      videosFailed: videosResult.failed
    )
  }

  @MainActor
  static func seedCachedClusterTrends(appState: AppState) -> [ClusterTrendItem] {
    guard appState.appSettings.showTrendingTopics,
      !appState.isAccountSwitchSuspended
    else {
      return []
    }
    let viewerDID = appState.userDID
    guard !viewerDID.isEmpty,
      let cached = appState.trendingTopicMediaStore.cachedClusterTrends(for: viewerDID)
    else {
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
      let client = appState.atProtoClient
    else {
      return
    }
    let viewerDID = appState.userDID
    guard !viewerDID.isEmpty else { return }
    if !force, appState.trendingTopicMediaStore.cachedClusterTrends(for: viewerDID) != nil {
      return
    }
    Task { @MainActor in
      do {
        _ = try await appState.trendingTopicMediaStore.fetchOrCoalesceClusterTrends(
          for: viewerDID,
          force: force
        ) { [appState] in
          try await Self.requestClusterTrends(appState: appState, client: client, viewerDID: viewerDID)
        }
        guard !Task.isCancelled, appState.userDID == viewerDID, appState.atProtoClient === client else { return }
        let current = seedCachedClusterTrends(appState: appState)
        guard !current.isEmpty, appState.appSettings.resolvedTrendingTopicsSource == .communities else { return }
        appState.prefetchTopicPreviews(clusterTrends: current, displayScale: displayScale, owner: .timeline)
      } catch {
        // Keep decoupled from Global trends, Trending Videos, and feed startup.
      }
    }
  }

  @MainActor
  static func withdrawTrend(for fetch: FetchType, version: UInt64?, appState: AppState) {
    guard let version, case .feed(let uri) = fetch,
      let trendID = ClusterTrendItem.parseTrendFeedURI(uri.uriString()),
      !appState.isAccountSwitchSuspended, let client = appState.atProtoClient
    else { return }
    let viewerDID = appState.userDID
    appState.trendingTopicMediaStore.lists.withdrawClusterTrend(trendID, for: viewerDID, version: version) {
      try await Self.requestClusterTrends(appState: appState, client: client, viewerDID: viewerDID)
    }
  }

  /// One Intelligence request for the viewer's localized cluster trends.
  @MainActor
  private static func requestClusterTrends(
    appState: AppState,
    client: ATProtoClient,
    viewerDID: String
  ) async throws -> [ClusterTrendItem] {
    guard !appState.isAccountSwitchSuspended, appState.userDID == viewerDID,
      appState.atProtoClient === client
    else { throw CancellationError() }
    let intelService = LiveCatbirdIntelligenceService(appState: appState, client: client)
    let response = try await intelService.getLocalizedClusterTrends()
    guard !Task.isCancelled, !appState.isAccountSwitchSuspended, appState.userDID == viewerDID,
      appState.atProtoClient === client
    else { throw CancellationError() }
    return response.trends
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
