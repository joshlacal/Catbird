import Foundation
import Petrel

/// Concurrent two-wave post hydration for trending topic preview batches.
///
/// Wave 1 hydrates all primary candidate/sample post URIs across the batch in bounded concurrent
/// 25-URI `getPosts` chunks. Quote-free trends are cached and unblocked immediately after Wave 1.
/// Wave 2 collects and deduplicates quoted post URIs across all remaining quote-bearing trends and
/// hydrates them in one concurrent batch before caching and unblocking those trends.
enum TopicPreviewBatchHydration {
  /// ATProto `app.bsky.feed.getPosts` accepts at most 25 URIs per request.
  static let postChunkSize = 25
  /// Caps concurrent `getPosts` chunk requests to avoid rate-limit bursts.
  static let maxConcurrentPostChunks = 4

  /// One trend participating in a two-wave batch hydration pass.
  struct BatchTrendInput: Sendable {
    let cacheKey: String
    let orderedPostURIs: [String]
  }

  /// Shared scope, store, and post hydration dependency for a batch hydration run.
  struct BatchContext {
    let batchID: UUID
    let revision: Int
    let store: TrendingTopicMediaStore
    let scopeIsCurrent: @MainActor @Sendable () -> Bool
    let hydratePosts: @MainActor ([ATProtocolURI]) async throws -> [String: AppBskyFeedDefs.PostView]
  }

  /// Dependencies specific to a Nest-backed server topic preview batch.
  struct ServerBatchDependencies {
    let labelers: String
    let loadLabelDefinitions: @MainActor @Sendable () async -> Void
    let fetchCandidates: @MainActor ([String]) async throws -> [String: TrendTopicPreviewCandidates.Outcome]
  }

  /// Hydrates `uris` in deduplicated, bounded-concurrency `getPosts` chunks while enforcing
  /// cancellation and viewer/labeler scope checks before and after every chunk.
  @MainActor
  static func fetchHydratedPostsByURI(
    uris: [ATProtocolURI],
    chunkSize: Int = postChunkSize,
    maxConcurrentChunks: Int = maxConcurrentPostChunks,
    scopeIsCurrent: @escaping @MainActor @Sendable () -> Bool,
    fetchChunk: @escaping @MainActor @Sendable ([ATProtocolURI]) async throws -> [AppBskyFeedDefs.PostView]
  ) async throws -> [String: AppBskyFeedDefs.PostView] {
    let chunks = deduplicatedChunks(from: uris, chunkSize: chunkSize)
    guard !chunks.isEmpty else { return [:] }

    try Task.checkCancellation()
    guard scopeIsCurrent() else { throw CancellationError() }

    if chunks.count == 1 {
      let posts = try await fetchCheckedChunk(chunks[0], scopeIsCurrent: scopeIsCurrent, fetchChunk: fetchChunk)
      return indexPostsByURI(posts)
    }

    return try await fetchChunksConcurrently(
      chunks,
      maxConcurrentChunks: maxConcurrentChunks,
      scopeIsCurrent: scopeIsCurrent,
      fetchChunk: fetchChunk
    )
  }

  /// Hydrates all `trends` in at most two concurrent waves:
  /// - Wave 1 hydrates primary posts and immediately caches + releases quote-free trends.
  /// - Wave 2 hydrates all deduplicated quoted post URIs across quote-bearing trends in one pass,
  ///   then caches + releases those trends.
  @MainActor
  static func hydrateTwoWaveBatch(
    trends: [BatchTrendInput],
    context: BatchContext,
    awaitPrerequisitesBeforeCaching: @escaping @MainActor () async -> Void = {}
  ) async throws {
    guard !trends.isEmpty, context.scopeIsCurrent() else { return }

    let primaryURIs = trends.flatMap(\.orderedPostURIs).compactMap { try? ATProtocolURI(uriString: $0) }
    let postsByURI: [String: AppBskyFeedDefs.PostView]
    if primaryURIs.isEmpty {
      postsByURI = [:]
    } else {
      postsByURI = try await context.hydratePosts(primaryURIs)
    }

    await awaitPrerequisitesBeforeCaching()
    guard context.scopeIsCurrent() else { return }

    let pendingQuotes = partitionAndCacheQuoteFreeTrends(
      trends: trends,
      postsByURI: postsByURI,
      context: context
    )
    guard !pendingQuotes.trends.isEmpty else { return }

    await hydrateAndCacheQuotedTrends(
      pendingQuotes.trends,
      quotedURIs: pendingQuotes.quotedURIs,
      context: context
    )
  }

  /// Overlaps labeler definition lookup with Nest candidate lookup, immediately releases
  /// `.unavailable` trend keys so their per-trend fallbacks start without waiting, and runs
  /// two-wave hydration for served trends.
  @MainActor
  static func hydrateServerBatch(
    requests: [TrendTopicPreviewCandidates.Request],
    context: BatchContext,
    dependencies: ServerBatchDependencies
  ) async {
    guard !requests.isEmpty, context.scopeIsCurrent() else { return }

    let loadLabelDefinitions = dependencies.loadLabelDefinitions
    let labelDefinitionsTask: Task<Void, Never>? =
      context.store.labelDefinitions(for: dependencies.labelers) == nil
      ? Task { @MainActor in
        await loadLabelDefinitions()
      }
      : nil
    defer { labelDefinitionsTask?.cancel() }

    let outcomes = try? await dependencies.fetchCandidates(requests.map(\.feed))
    guard let outcomes, context.scopeIsCurrent() else {
      context.store.releasePreviewBatchKeys(
        requests.map { dependencies.labelers + "|" + $0.link },
        batchID: context.batchID
      )
      return
    }

    let served = TrendTopicPreviewCandidates.servedLinks(requests, outcomes: outcomes)
    let servedLinks = Set(served.map(\.link))
    let unavailableKeys =
      requests
      .filter { !servedLinks.contains($0.link) }
      .map { dependencies.labelers + "|" + $0.link }
    if !unavailableKeys.isEmpty {
      context.store.releasePreviewBatchKeys(unavailableKeys, batchID: context.batchID)
    }

    guard !served.isEmpty else {
      await labelDefinitionsTask?.value
      return
    }

    let servedInputs = served.map {
      BatchTrendInput(cacheKey: dependencies.labelers + "|" + $0.link, orderedPostURIs: $0.uris)
    }
    do {
      try await hydrateTwoWaveBatch(
        trends: servedInputs,
        context: context,
        awaitPrerequisitesBeforeCaching: { await labelDefinitionsTask?.value }
      )
    } catch {
      // Nothing is cached when hydration fails or is cancelled, so served trends fall back.
      context.store.releasePreviewBatchKeys(servedInputs.map(\.cacheKey), batchID: context.batchID)
    }
  }
}

private struct PendingQuotedTrend {
  let cacheKey: String
  let posts: [AppBskyFeedDefs.FeedViewPost]
  let quotedURIs: [ATProtocolURI]
}

private struct PartitionedQuotedTrends {
  let trends: [PendingQuotedTrend]
  let quotedURIs: [ATProtocolURI]
}

extension TopicPreviewBatchHydration {
  fileprivate static func deduplicatedChunks(from uris: [ATProtocolURI], chunkSize: Int) -> [[ATProtocolURI]] {
    var deduplicated: [ATProtocolURI] = []
    var seen = Set<String>()
    deduplicated.reserveCapacity(uris.count)
    for uri in uris where seen.insert(uri.uriString()).inserted {
      deduplicated.append(uri)
    }
    guard !deduplicated.isEmpty else { return [] }

    let boundedChunkSize = max(1, min(postChunkSize, chunkSize))
    var chunks: [[ATProtocolURI]] = []
    chunks.reserveCapacity((deduplicated.count + boundedChunkSize - 1) / boundedChunkSize)
    for start in stride(from: 0, to: deduplicated.count, by: boundedChunkSize) {
      let end = min(start + boundedChunkSize, deduplicated.count)
      chunks.append(Array(deduplicated[start..<end]))
    }
    return chunks
  }

  fileprivate static func indexPostsByURI(_ posts: [AppBskyFeedDefs.PostView]) -> [String: AppBskyFeedDefs.PostView] {
    var hydratedByURI: [String: AppBskyFeedDefs.PostView] = [:]
    hydratedByURI.reserveCapacity(posts.count)
    for post in posts {
      hydratedByURI[post.uri.uriString()] = post
    }
    return hydratedByURI
  }

  @MainActor
  fileprivate static func fetchCheckedChunk(
    _ chunk: [ATProtocolURI],
    scopeIsCurrent: @escaping @MainActor @Sendable () -> Bool,
    fetchChunk: @escaping @MainActor @Sendable ([ATProtocolURI]) async throws -> [AppBskyFeedDefs.PostView]
  ) async throws -> [AppBskyFeedDefs.PostView] {
    try Task.checkCancellation()
    guard scopeIsCurrent() else { throw CancellationError() }
    let posts = try await fetchChunk(chunk)
    try Task.checkCancellation()
    guard scopeIsCurrent() else { throw CancellationError() }
    return posts
  }

  @MainActor
  fileprivate static func fetchChunksConcurrently(
    _ chunks: [[ATProtocolURI]],
    maxConcurrentChunks: Int,
    scopeIsCurrent: @escaping @MainActor @Sendable () -> Bool,
    fetchChunk: @escaping @MainActor @Sendable ([ATProtocolURI]) async throws -> [AppBskyFeedDefs.PostView]
  ) async throws -> [String: AppBskyFeedDefs.PostView] {
    let concurrencyCap = max(1, min(maxConcurrentChunks, chunks.count))
    let estimatedTotal = chunks.reduce(0) { $0 + $1.count }

    return try await withThrowingTaskGroup(of: [AppBskyFeedDefs.PostView].self) { group in
      var nextChunkIndex = 0

      for _ in 0..<concurrencyCap {
        try Task.checkCancellation()
        guard scopeIsCurrent() else { throw CancellationError() }
        let chunk = chunks[nextChunkIndex]
        nextChunkIndex += 1
        group.addTask { @MainActor in
          try await fetchCheckedChunk(chunk, scopeIsCurrent: scopeIsCurrent, fetchChunk: fetchChunk)
        }
      }

      var hydratedByURI: [String: AppBskyFeedDefs.PostView] = [:]
      hydratedByURI.reserveCapacity(estimatedTotal)

      while let posts = try await group.next() {
        try Task.checkCancellation()
        guard scopeIsCurrent() else {
          group.cancelAll()
          throw CancellationError()
        }
        for post in posts {
          hydratedByURI[post.uri.uriString()] = post
        }
        if nextChunkIndex < chunks.count {
          let chunk = chunks[nextChunkIndex]
          nextChunkIndex += 1
          group.addTask { @MainActor in
            try await fetchCheckedChunk(chunk, scopeIsCurrent: scopeIsCurrent, fetchChunk: fetchChunk)
          }
        }
      }

      return hydratedByURI
    }
  }

  @MainActor
  fileprivate static func partitionAndCacheQuoteFreeTrends(
    trends: [BatchTrendInput],
    postsByURI: [String: AppBskyFeedDefs.PostView],
    context: BatchContext
  ) -> PartitionedQuotedTrends {
    var quoteBearingTrends: [PendingQuotedTrend] = []
    var allQuotedURIs: [ATProtocolURI] = []
    var seenQuotedURIs = Set<String>()

    for trend in trends {
      guard context.scopeIsCurrent() else { return PartitionedQuotedTrends(trends: [], quotedURIs: []) }
      if context.store.hasFreshEntry(for: trend.cacheKey) {
        context.store.releasePreviewBatchKey(trend.cacheKey, batchID: context.batchID)
        continue
      }
      let assembled = LiveCatbirdIntelligenceService.assembleOrderedFeedViewPosts(
        orderedURIs: trend.orderedPostURIs,
        hydratedPostsByURI: postsByURI
      )
      let quotedURIs = TrendingTopicPreviewPolicy.quotedPostURIs(in: assembled)
      if quotedURIs.isEmpty {
        context.store.storePrehydratedEntry(
          key: trend.cacheKey,
          posts: assembled,
          quotedPosts: [],
          expectedRevision: context.revision
        )
        context.store.releasePreviewBatchKey(trend.cacheKey, batchID: context.batchID)
      } else {
        quoteBearingTrends.append(
          PendingQuotedTrend(cacheKey: trend.cacheKey, posts: assembled, quotedURIs: quotedURIs)
        )
        for quotedURI in quotedURIs where seenQuotedURIs.insert(quotedURI.uriString()).inserted {
          allQuotedURIs.append(quotedURI)
        }
      }
    }

    return PartitionedQuotedTrends(trends: quoteBearingTrends, quotedURIs: allQuotedURIs)
  }

  @MainActor
  fileprivate static func hydrateAndCacheQuotedTrends(
    _ quoteBearingTrends: [PendingQuotedTrend],
    quotedURIs: [ATProtocolURI],
    context: BatchContext
  ) async {
    let quotedPostsByURI: [String: AppBskyFeedDefs.PostView]
    do {
      quotedPostsByURI = try await context.hydratePosts(quotedURIs)
    } catch is CancellationError {
      return
    } catch {
      guard context.scopeIsCurrent() else { return }
      quotedPostsByURI = [:]
    }

    for trend in quoteBearingTrends {
      guard context.scopeIsCurrent() else { return }
      if !context.store.hasFreshEntry(for: trend.cacheKey) {
        let quotedPosts = trend.quotedURIs.compactMap { quotedPostsByURI[$0.uriString()] }
        context.store.storePrehydratedEntry(
          key: trend.cacheKey,
          posts: trend.posts,
          quotedPosts: quotedPosts,
          expectedRevision: context.revision
        )
      }
      context.store.releasePreviewBatchKey(trend.cacheKey, batchID: context.batchID)
    }
  }
}
