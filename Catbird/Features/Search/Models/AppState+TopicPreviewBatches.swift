import Foundation
import Petrel

// MARK: - Batched Topic Preview Hydration

/// Batched preview hydration for visible trends: localized trends with sample posts hydrate those
/// samples together, and every other trend Nest serves hydrates Nest's moderated candidates together.
/// A trend neither batch caches keeps the per-trend feed read in `loadTopicPreview(for:sampleURIs:)`.
extension AppState {
  /// True while a topic-preview operation started for this account, labeler set and store revision may still write.
  @MainActor
  private func topicPreviewScopeIsCurrent(viewerDID: String, labelers: String, revision: Int) -> Bool {
    trendingTopicMediaStore.isActive && !Task.isCancelled && !isAccountSwitchSuspended
      && userDID == viewerDID && topicPreviewLabelers == labelers
      && topicPreviewLabelerScopeIsCurrent && trendingTopicMediaStore.revision == revision
  }

  /// Hydrates the sample posts of every visible localized trend in a two-wave concurrent batch.
  @MainActor
  func startClusterTopicPreviewBatch(
    _ clusterTrends: [ClusterTrendItem],
    links: [String],
    client: ATProtoClient,
    revision: Int
  ) {
    let viewerDID = userDID
    let labelers = topicPreviewLabelers
    let uncachedWithSamples = uncachedClusterTrendsWithSamples(clusterTrends, links: links, labelers: labelers)
    guard !uncachedWithSamples.isEmpty else { return }
    let batchID = UUID()
    let batchKeys = uncachedWithSamples.map { labelers + "|" + $0.resolvedFeedURIString }
    let batchTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { self.trendingTopicMediaStore.finishPreviewBatch(id: batchID) }
      await self.hydrateClusterTrendBatch(
        uncachedWithSamples,
        batchID: batchID,
        client: client,
        viewerDID: viewerDID,
        labelers: labelers,
        revision: revision
      )
    }
    trendingTopicMediaStore.registerPreviewBatch(id: batchID, task: batchTask, for: batchKeys)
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
  private func hydrateClusterTrendBatch(
    _ trends: [ClusterTrendItem],
    batchID: UUID,
    client: ATProtoClient,
    viewerDID: String,
    labelers: String,
    revision: Int
  ) async {
    guard topicPreviewScopeIsCurrent(viewerDID: viewerDID, labelers: labelers, revision: revision) else { return }
    await loadTopicPreviewLabelDefinitions(client: client)
    guard topicPreviewScopeIsCurrent(viewerDID: viewerDID, labelers: labelers, revision: revision) else { return }

    let perTrendSampleCap = min(8, max(4, 25 / max(1, trends.count)))
    let batchInputs = trends.map { trend in
      TopicPreviewBatchHydration.BatchTrendInput(
        cacheKey: labelers + "|" + trend.resolvedFeedURIString,
        orderedPostURIs: trend.resolvedSamplePostURIs.prefix(perTrendSampleCap).map { $0.uriString() }
      )
    }
    await withTopicPreviewAccountOperation {
      do {
        try await TopicPreviewBatchHydration.hydrateTwoWaveBatch(
          trends: batchInputs,
          batchID: batchID,
          revision: revision,
          store: self.trendingTopicMediaStore,
          scopeIsCurrent: { [weak self] in
            self?.topicPreviewScopeIsCurrent(viewerDID: viewerDID, labelers: labelers, revision: revision) ?? false
          },
          hydratePosts: { [weak self] uris in
            guard let self else { throw CancellationError() }
            return try await self.fetchHydratedPostsByURI(
              uris: uris,
              client: client,
              viewerDID: viewerDID,
              labelers: labelers
            )
          }
        )
      } catch is CancellationError {
        // Cancellation never poisons the preview cache.
      } catch {
        for trend in batchInputs {
          guard self.trendingTopicMediaStore.isActive, !Task.isCancelled,
            self.trendingTopicMediaStore.revision == revision
          else { return }
          self.trendingTopicMediaStore.storePrehydratedEntry(
            key: trend.cacheKey,
            posts: [],
            quotedPosts: [],
            expectedRevision: revision,
            lifetime: 60
          )
          self.trendingTopicMediaStore.releasePreviewBatchKey(trend.cacheKey, batchID: batchID)
        }
      }
    }
  }

  /// Asks Nest once for moderated preview candidates for every visible trend that has no fresh,
  /// in-flight or sample-backed preview. Trends Nest marks unavailable are released immediately
  /// after Nest responds so `loadTopicPreview` starts their per-trend fallback in parallel.
  @MainActor
  func startServerTopicPreviewBatch(links: [String], client: ATProtoClient, revision: Int) {
    let viewerDID = userDID
    let labelers = topicPreviewLabelers
    let requests = serverTopicPreviewRequests(links: links, labelers: labelers)
    guard !requests.isEmpty else { return }
    let batchID = UUID()
    let batchKeys = requests.map { labelers + "|" + $0.link }
    let batchTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { self.trendingTopicMediaStore.finishPreviewBatch(id: batchID) }
      await self.hydrateServerTopicPreviewBatch(
        requests,
        batchID: batchID,
        client: client,
        viewerDID: viewerDID,
        labelers: labelers,
        revision: revision
      )
    }
    trendingTopicMediaStore.registerPreviewBatch(id: batchID, task: batchTask, for: batchKeys)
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
    batchID: UUID,
    client: ATProtoClient,
    viewerDID: String,
    labelers: String,
    revision: Int
  ) async {
    guard topicPreviewScopeIsCurrent(viewerDID: viewerDID, labelers: labelers, revision: revision) else { return }

    await withTopicPreviewAccountOperation {
      await TopicPreviewBatchHydration.hydrateServerBatch(
        requests: requests,
        labelers: labelers,
        batchID: batchID,
        revision: revision,
        store: self.trendingTopicMediaStore,
        scopeIsCurrent: { [weak self] in
          self?.topicPreviewScopeIsCurrent(viewerDID: viewerDID, labelers: labelers, revision: revision) ?? false
        },
        loadLabelDefinitions: { [weak self] in
          await self?.loadTopicPreviewLabelDefinitions(client: client)
        },
        fetchCandidates: { feeds in
          try await TrendTopicPreviewCandidates.fetch(feeds: feeds, client: client)
        },
        hydratePosts: { [weak self] uris in
          guard let self else { throw CancellationError() }
          return try await self.fetchHydratedPostsByURI(
            uris: uris,
            client: client,
            viewerDID: viewerDID,
            labelers: labelers
          )
        }
      )
    }
  }
}
