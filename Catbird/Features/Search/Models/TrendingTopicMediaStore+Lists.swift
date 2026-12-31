extension TrendingTopicMediaStore {
  func cachedTrends(for accountDID: String) -> TrendingTopicListCache.CachedTrends? {
    lists.cachedTrends(for: accountDID)
  }

  func fetchOrCoalesceTrends(
    for accountDID: String,
    force: Bool = false,
    fetch: @escaping @MainActor () async throws -> [TrendingTopicListCache.Trend]
  ) async throws -> [TrendingTopicListCache.Trend] {
    try await lists.fetchOrCoalesceTrends(for: accountDID, force: force, fetch: fetch)
  }

  func cachedClusterTrends(for accountDID: String) -> TrendingTopicListCache.CachedClusterTrends? {
    lists.currentClusterTrends(for: accountDID)
  }

  func fetchOrCoalesceClusterTrends(
    for accountDID: String,
    force: Bool = false,
    fetch: @escaping @MainActor () async throws -> [TrendingTopicListCache.ClusterTrend]
  ) async throws -> [TrendingTopicListCache.ClusterTrend] {
    try await lists.fetchOrCoalesceClusterTrends(for: accountDID, force: force, fetch: fetch)
  }

  func cachedVideos(for accountDID: String) -> TrendingTopicListCache.CachedVideos? {
    lists.cachedVideos(for: accountDID)
  }

  func fetchOrCoalesceVideos(
    for accountDID: String,
    force: Bool = false,
    fetch: @escaping @MainActor () async throws -> [TrendingTopicListCache.Video]
  ) async throws -> [TrendingTopicListCache.Video] {
    try await lists.fetchOrCoalesceVideos(for: accountDID, force: force, fetch: fetch)
  }
}
