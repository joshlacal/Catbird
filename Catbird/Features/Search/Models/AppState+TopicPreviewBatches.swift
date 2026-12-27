import Foundation
import Petrel

// MARK: - Batched Topic Preview Hydration

private struct TopicPreviewBatchScope: Sendable {
  let batchID: UUID
  let client: ATProtoClient
  let viewerDID: String
  let labelers: String
  let revision: Int
}

/// Batched preview hydration for visible trends: localized trends with sample posts hydrate those
/// samples together, and every other trend Nest serves hydrates Nest's moderated candidates together.
/// A trend neither batch caches keeps the per-trend feed read in `loadTopicPreview(for:sampleURIs:)`.
extension AppState {
  /// True while a topic-preview operation started for this account, labeler set and store revision may still write.
  @MainActor
  private func topicPreviewScopeIsCurrent(_ scope: TopicPreviewBatchScope) -> Bool {
    trendingTopicMediaStore.isActive && !Task.isCancelled && !isAccountSwitchSuspended
      && userDID == scope.viewerDID && topicPreviewLabelers == scope.labelers
      && topicPreviewLabelerScopeIsCurrent && trendingTopicMediaStore.revision == scope.revision
  }

  @MainActor
  private func makeTopicPreviewBatchContext(
    scope: TopicPreviewBatchScope
  ) -> TopicPreviewBatchHydration.BatchContext {
    TopicPreviewBatchHydration.BatchContext(
      batchID: scope.batchID,
      revision: scope.revision,
      store: trendingTopicMediaStore,
      scopeIsCurrent: { [weak self] in
        self?.topicPreviewScopeIsCurrent(scope) ?? false
      },
      hydratePosts: { [weak self] uris in
        guard let self else { throw CancellationError() }
        return try await self.fetchHydratedPostsByURI(
          uris: uris,
          client: scope.client,
          viewerDID: scope.viewerDID,
          labelers: scope.labelers
        )
      }
    )
  }

  /// Hydrates the sample posts of every visible localized trend in a two-wave concurrent batch.
  @MainActor
  func startClusterTopicPreviewBatch(
    _ clusterTrends: [ClusterTrendItem],
    links: [String],
    client: ATProtoClient,
    revision: Int
  ) {
    let labelers = topicPreviewLabelers
    let uncachedWithSamples = uncachedClusterTrendsWithSamples(clusterTrends, links: links, labelers: labelers)
    guard !uncachedWithSamples.isEmpty else { return }
    let scope = TopicPreviewBatchScope(
      batchID: UUID(),
      client: client,
      viewerDID: userDID,
      labelers: labelers,
      revision: revision
    )
    let batchKeys = uncachedWithSamples.map { labelers + "|" + $0.resolvedFeedURIString }
    let batchTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { self.trendingTopicMediaStore.finishPreviewBatch(id: scope.batchID) }
      await self.hydrateClusterTrendBatch(uncachedWithSamples, scope: scope)
    }
    trendingTopicMediaStore.registerPreviewBatch(id: scope.batchID, task: batchTask, for: batchKeys)
  }

  /// Bounded, de-duplicated cluster trends that have sample posts and no fresh or in-flight preview.
  @MainActor
  private func uncachedClusterTrendsWithSamples(
    _ clusterTrends: [ClusterTrendItem],
    links: [String],
    labelers: String
  ) -> [ClusterTrendItem] {
    let boundedLinkSet = Set(links)
    var seenLinks = Set<String>()
    return clusterTrends.filter { trend in
      let key = trend.resolvedFeedURIString
      guard boundedLinkSet.contains(key), seenLinks.insert(key).inserted else { return false }
      let cacheKey = labelers + "|" + key
      let hasFresh =
        trendingTopicMediaStore.labelDefinitions(for: labelers) != nil
        && trendingTopicMediaStore.hasFreshEntry(for: cacheKey)
      return !hasFresh
        && !trend.resolvedSamplePostURIs.isEmpty
        && !trendingTopicMediaStore.hasInFlightPreviewBatch(for: cacheKey)
    }
  }

  /// Hydrates every trend's sample posts in Wave 1 and deduplicated quoted posts in Wave 2,
  /// caching and releasing quote-free trends immediately after Wave 1.
  @MainActor
  private func hydrateClusterTrendBatch(_ trends: [ClusterTrendItem], scope: TopicPreviewBatchScope) async {
    guard topicPreviewScopeIsCurrent(scope) else { return }
    await loadTopicPreviewLabelDefinitions(client: scope.client)
    guard topicPreviewScopeIsCurrent(scope) else { return }

    let perTrendSampleCap = min(8, max(4, 25 / max(1, trends.count)))
    let batchInputs = trends.map { trend in
      TopicPreviewBatchHydration.BatchTrendInput(
        cacheKey: scope.labelers + "|" + trend.resolvedFeedURIString,
        orderedPostURIs: trend.resolvedSamplePostURIs.prefix(perTrendSampleCap).map { $0.uriString() }
      )
    }
    let context = makeTopicPreviewBatchContext(scope: scope)
    await withTopicPreviewAccountOperation {
      do {
        try await TopicPreviewBatchHydration.hydrateTwoWaveBatch(trends: batchInputs, context: context)
      } catch is CancellationError {
        // Cancellation never poisons the preview cache.
      } catch {
        self.cacheEmptyClusterFallbackEntries(for: batchInputs, scope: scope)
      }
    }
  }

  @MainActor
  private func cacheEmptyClusterFallbackEntries(
    for batchInputs: [TopicPreviewBatchHydration.BatchTrendInput],
    scope: TopicPreviewBatchScope
  ) {
    for trend in batchInputs {
      guard trendingTopicMediaStore.isActive, !Task.isCancelled,
        trendingTopicMediaStore.revision == scope.revision
      else { return }
      trendingTopicMediaStore.storePrehydratedEntry(
        key: trend.cacheKey,
        posts: [],
        quotedPosts: [],
        expectedRevision: scope.revision,
        lifetime: 60
      )
      trendingTopicMediaStore.releasePreviewBatchKey(trend.cacheKey, batchID: scope.batchID)
    }
  }

  /// Asks Nest once for moderated preview candidates for every visible trend that has no fresh,
  /// in-flight or sample-backed preview. Trends Nest marks unavailable are released immediately
  /// after Nest responds so `loadTopicPreview` starts their per-trend fallback in parallel.
  @MainActor
  func startServerTopicPreviewBatch(links: [String], client: ATProtoClient, revision: Int) {
    let labelers = topicPreviewLabelers
    let requests = serverTopicPreviewRequests(links: links, labelers: labelers)
    guard !requests.isEmpty else { return }
    let scope = TopicPreviewBatchScope(
      batchID: UUID(),
      client: client,
      viewerDID: userDID,
      labelers: labelers,
      revision: revision
    )
    let batchKeys = requests.map { labelers + "|" + $0.link }
    let batchTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { self.trendingTopicMediaStore.finishPreviewBatch(id: scope.batchID) }
      await self.hydrateServerTopicPreviewBatch(requests, scope: scope)
    }
    trendingTopicMediaStore.registerPreviewBatch(id: scope.batchID, task: batchTask, for: batchKeys)
  }

  /// Bounded, de-duplicated trend links Nest serves and this account has no fresh or in-flight preview for.
  @MainActor
  private func serverTopicPreviewRequests(links: [String], labelers: String) -> [TrendTopicPreviewCandidates.Request] {
    var requests: [TrendTopicPreviewCandidates.Request] = []
    var seenFeeds = Set<String>()
    for link in links {
      guard let feed = TrendTopicPreviewCandidates.requestFeedURI(for: link), seenFeeds.insert(feed).inserted else {
        continue
      }
      let cacheKey = labelers + "|" + link
      guard !trendingTopicMediaStore.hasFreshEntry(for: cacheKey),
        !trendingTopicMediaStore.hasInFlightPreviewBatch(for: cacheKey)
      else { continue }
      // Localized trends with known sample posts hydrate those samples directly.
      if ClusterTrendItem.parseTrendFeedURI(link) != nil, !trendingTopicMediaStore.sampleURIs(for: link).isEmpty {
        continue
      }
      requests.append(TrendTopicPreviewCandidates.Request(link: link, feed: feed))
      if requests.count == TrendTopicPreviewCandidates.maxFeedsPerRequest { break }
    }
    return requests
  }

  /// Overlaps any missing labeler definition lookup with Nest's candidate fetch, immediately
  /// releases `.unavailable` trends for per-trend fallback, and hydrates served trends in at most
  /// two concurrent `getPosts` waves under the viewer's session.
  @MainActor
  private func hydrateServerTopicPreviewBatch(
    _ requests: [TrendTopicPreviewCandidates.Request],
    scope: TopicPreviewBatchScope
  ) async {
    guard topicPreviewScopeIsCurrent(scope) else { return }

    let context = makeTopicPreviewBatchContext(scope: scope)
    let dependencies = TopicPreviewBatchHydration.ServerBatchDependencies(
      labelers: scope.labelers,
      loadLabelDefinitions: { [weak self] in
        await self?.loadTopicPreviewLabelDefinitions(client: scope.client)
      },
      fetchCandidates: { feeds in
        try await TrendTopicPreviewCandidates.fetch(feeds: feeds, client: scope.client)
      }
    )

    await withTopicPreviewAccountOperation {
      await TopicPreviewBatchHydration.hydrateServerBatch(
        requests: requests,
        context: context,
        dependencies: dependencies
      )
    }
  }
}
