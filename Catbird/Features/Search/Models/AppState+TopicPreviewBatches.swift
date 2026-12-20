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

  /// Hydrates the sample posts of every visible localized trend in one batched `getPosts` call.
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
    let batchKeys = uncachedWithSamples.map { labelers + "|" + $0.resolvedFeedURIString }
    let batchTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { self.trendingTopicMediaStore.clearPreviewBatchTask(for: batchKeys) }
      await self.hydrateClusterTrendBatch(
        uncachedWithSamples,
        client: client,
        viewerDID: viewerDID,
        labelers: labelers,
        revision: revision
      )
    }
    trendingTopicMediaStore.setPreviewBatchTask(batchTask, for: batchKeys)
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
        && trendingTopicMediaStore.previewBatchTask(for: cacheKey) == nil
    }
  }

  /// Hydrates every trend's sample posts in one batched request and caches each trend's ordered preview.
  @MainActor
  private func hydrateClusterTrendBatch(
    _ trends: [ClusterTrendItem],
    client: ATProtoClient,
    viewerDID: String,
    labelers: String,
    revision: Int
  ) async {
    guard topicPreviewScopeIsCurrent(viewerDID: viewerDID, labelers: labelers, revision: revision) else { return }
    await loadTopicPreviewLabelDefinitions(client: client)
    guard topicPreviewScopeIsCurrent(viewerDID: viewerDID, labelers: labelers, revision: revision) else { return }

    let perTrendSampleCap = min(8, max(4, 25 / max(1, trends.count)))
    let allSampleURIs = trends.flatMap { $0.resolvedSamplePostURIs.prefix(perTrendSampleCap) }
    await withTopicPreviewAccountOperation {
      do {
        let postsByURI = try await self.fetchHydratedPostsByURI(
          uris: allSampleURIs,
          client: client,
          viewerDID: viewerDID,
          labelers: labelers
        )
        for trend in trends {
          guard self.topicPreviewScopeIsCurrent(viewerDID: viewerDID, labelers: labelers, revision: revision) else {
            return
          }
          let cacheKey = labelers + "|" + trend.resolvedFeedURIString
          guard !self.trendingTopicMediaStore.hasFreshEntry(for: cacheKey) else { continue }
          let ordered = trend.resolvedSamplePostURIs.prefix(perTrendSampleCap).map { $0.uriString() }
          let assembled = LiveCatbirdIntelligenceService.assembleOrderedFeedViewPosts(
            orderedURIs: ordered,
            hydratedPostsByURI: postsByURI
          )
          await self.trendingTopicMediaStore.load(
            key: cacheKey,
            hydrate: { posts in
              await self.hydrateQuotedPreviewPosts(in: posts, client: client, viewerDID: viewerDID, labelers: labelers)
            },
            fetch: { assembled }
          )
        }
      } catch is CancellationError {
        // Cancellation never poisons the preview cache.
      } catch {
        for trend in trends {
          guard self.trendingTopicMediaStore.isActive, !Task.isCancelled,
            self.trendingTopicMediaStore.revision == revision
          else { return }
          let cacheKey = labelers + "|" + trend.resolvedFeedURIString
          await self.trendingTopicMediaStore.load(key: cacheKey) {
            throw error
          }
        }
      }
    }
  }

  /// Asks Nest once for moderated preview candidates for every visible trend that has no fresh,
  /// in-flight or sample-backed preview. A trend Nest cannot serve keeps its own per-trend path,
  /// because `loadTopicPreview` waits for this batch and then finds no cached entry.
  @MainActor
  func startServerTopicPreviewBatch(links: [String], client: ATProtoClient, revision: Int) {
    let viewerDID = userDID
    let labelers = topicPreviewLabelers
    let requests = serverTopicPreviewRequests(links: links, labelers: labelers)
    guard !requests.isEmpty else { return }
    let batchKeys = requests.map { labelers + "|" + $0.link }
    let batchTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { self.trendingTopicMediaStore.clearPreviewBatchTask(for: batchKeys) }
      await self.hydrateServerTopicPreviewBatch(
        requests,
        client: client,
        viewerDID: viewerDID,
        labelers: labelers,
        revision: revision
      )
    }
    trendingTopicMediaStore.setPreviewBatchTask(batchTask, for: batchKeys)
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
        trendingTopicMediaStore.previewBatchTask(for: cacheKey) == nil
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

  /// Fetches Nest's candidates, hydrates all of them under the viewer's session in batched
  /// `getPosts` calls, and caches each served trend's ordered preview. Nothing is cached for a
  /// trend Nest marks unavailable, or when Nest or hydration fails, so those trends fall back.
  @MainActor
  private func hydrateServerTopicPreviewBatch(
    _ requests: [TrendTopicPreviewCandidates.Request],
    client: ATProtoClient,
    viewerDID: String,
    labelers: String,
    revision: Int
  ) async {
    guard topicPreviewScopeIsCurrent(viewerDID: viewerDID, labelers: labelers, revision: revision) else { return }
    await loadTopicPreviewLabelDefinitions(client: client)
    guard topicPreviewScopeIsCurrent(viewerDID: viewerDID, labelers: labelers, revision: revision) else { return }

    await withTopicPreviewAccountOperation {
      guard
        let outcomes = try? await TrendTopicPreviewCandidates.fetch(feeds: requests.map(\.feed), client: client),
        self.topicPreviewScopeIsCurrent(viewerDID: viewerDID, labelers: labelers, revision: revision)
      else { return }
      let served = TrendTopicPreviewCandidates.servedLinks(requests, outcomes: outcomes)
      guard !served.isEmpty else { return }
      let candidateURIs = served.flatMap(\.uris).compactMap { try? ATProtocolURI(uriString: $0) }
      guard
        let postsByURI = try? await self.fetchHydratedPostsByURI(
          uris: candidateURIs,
          client: client,
          viewerDID: viewerDID,
          labelers: labelers
        )
      else { return }
      for entry in served {
        guard self.topicPreviewScopeIsCurrent(viewerDID: viewerDID, labelers: labelers, revision: revision) else {
          return
        }
        let cacheKey = labelers + "|" + entry.link
        guard !self.trendingTopicMediaStore.hasFreshEntry(for: cacheKey) else { continue }
        let assembled = LiveCatbirdIntelligenceService.assembleOrderedFeedViewPosts(
          orderedURIs: entry.uris,
          hydratedPostsByURI: postsByURI
        )
        await self.trendingTopicMediaStore.load(
          key: cacheKey,
          hydrate: { posts in
            await self.hydrateQuotedPreviewPosts(in: posts, client: client, viewerDID: viewerDID, labelers: labelers)
          },
          fetch: { assembled }
        )
      }
    }
  }
}
