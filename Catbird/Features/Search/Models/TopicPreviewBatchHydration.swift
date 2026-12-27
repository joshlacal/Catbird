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
    var deduplicated: [ATProtocolURI] = []
    var seen = Set<String>()
    deduplicated.reserveCapacity(uris.count)
    for uri in uris {
      let raw = uri.uriString()
      if seen.insert(raw).inserted {
        deduplicated.append(uri)
      }
    }
    guard !deduplicated.isEmpty else { return [:] }

    let boundedChunkSize = max(1, min(postChunkSize, chunkSize))
    var chunks: [[ATProtocolURI]] = []
    chunks.reserveCapacity((deduplicated.count + boundedChunkSize - 1) / boundedChunkSize)
    for start in stride(from: 0, to: deduplicated.count, by: boundedChunkSize) {
      let end = min(start + boundedChunkSize, deduplicated.count)
      chunks.append(Array(deduplicated[start..<end]))
    }

    try Task.checkCancellation()
    guard scopeIsCurrent() else { throw CancellationError() }

    if chunks.count == 1 {
      let posts = try await fetchChunk(chunks[0])
      try Task.checkCancellation()
      guard scopeIsCurrent() else { throw CancellationError() }
      var hydratedByURI: [String: AppBskyFeedDefs.PostView] = [:]
      hydratedByURI.reserveCapacity(posts.count)
      for post in posts {
        hydratedByURI[post.uri.uriString()] = post
      }
      return hydratedByURI
    }

    let concurrencyCap = max(1, min(maxConcurrentChunks, chunks.count))
    return try await withThrowingTaskGroup(of: [AppBskyFeedDefs.PostView].self) { group in
      var nextChunkIndex = 0

      for _ in 0..<concurrencyCap {
        try Task.checkCancellation()
        guard scopeIsCurrent() else { throw CancellationError() }
        let chunk = chunks[nextChunkIndex]
        nextChunkIndex += 1
        group.addTask { @MainActor in
          try Task.checkCancellation()
          guard scopeIsCurrent() else { throw CancellationError() }
          let posts = try await fetchChunk(chunk)
          try Task.checkCancellation()
          guard scopeIsCurrent() else { throw CancellationError() }
          return posts
        }
      }

      var hydratedByURI: [String: AppBskyFeedDefs.PostView] = [:]
      hydratedByURI.reserveCapacity(deduplicated.count)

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
            try Task.checkCancellation()
            guard scopeIsCurrent() else { throw CancellationError() }
            let chunkPosts = try await fetchChunk(chunk)
            try Task.checkCancellation()
            guard scopeIsCurrent() else { throw CancellationError() }
            return chunkPosts
          }
        }
      }

      return hydratedByURI
    }
  }

  /// Hydrates all `trends` in at most two concurrent waves:
  /// - Wave 1 hydrates primary posts and immediately caches + releases quote-free trends.
  /// - Wave 2 hydrates all deduplicated quoted post URIs across quote-bearing trends in one pass,
  ///   then caches + releases those trends.
  @MainActor
  static func hydrateTwoWaveBatch(
    trends: [BatchTrendInput],
    batchID: UUID,
    revision: Int,
    store: TrendingTopicMediaStore,
    scopeIsCurrent: @escaping @MainActor @Sendable () -> Bool,
    awaitPrerequisitesBeforeCaching: @escaping @MainActor () async -> Void = {},
    hydratePosts: @escaping @MainActor ([ATProtocolURI]) async throws -> [String: AppBskyFeedDefs.PostView]
  ) async throws {
    guard !trends.isEmpty, scopeIsCurrent() else { return }

    let primaryURIs = trends.flatMap(\.orderedPostURIs).compactMap { try? ATProtocolURI(uriString: $0) }
    let postsByURI: [String: AppBskyFeedDefs.PostView]
    if primaryURIs.isEmpty {
      postsByURI = [:]
    } else {
      postsByURI = try await hydratePosts(primaryURIs)
    }

    await awaitPrerequisitesBeforeCaching()
    guard scopeIsCurrent() else { return }

    struct PendingQuotedTrend {
      let cacheKey: String
      let posts: [AppBskyFeedDefs.FeedViewPost]
      let quotedURIs: [ATProtocolURI]
    }

    var quoteBearingTrends: [PendingQuotedTrend] = []
    var allQuotedURIs: [ATProtocolURI] = []
    var seenQuotedURIs = Set<String>()

    for trend in trends {
      guard scopeIsCurrent() else { return }
      if store.hasFreshEntry(for: trend.cacheKey) {
        store.releasePreviewBatchKey(trend.cacheKey, batchID: batchID)
        continue
      }
      let assembled = LiveCatbirdIntelligenceService.assembleOrderedFeedViewPosts(
        orderedURIs: trend.orderedPostURIs,
        hydratedPostsByURI: postsByURI
      )
      let quotedURIs = TrendingTopicPreviewPolicy.quotedPostURIs(in: assembled)
      if quotedURIs.isEmpty {
        store.storePrehydratedEntry(
          key: trend.cacheKey,
          posts: assembled,
          quotedPosts: [],
          expectedRevision: revision
        )
        store.releasePreviewBatchKey(trend.cacheKey, batchID: batchID)
      } else {
        quoteBearingTrends.append(
          PendingQuotedTrend(cacheKey: trend.cacheKey, posts: assembled, quotedURIs: quotedURIs)
        )
        for quotedURI in quotedURIs {
          if seenQuotedURIs.insert(quotedURI.uriString()).inserted {
            allQuotedURIs.append(quotedURI)
          }
        }
      }
    }

    guard !quoteBearingTrends.isEmpty else { return }

    let quotedPostsByURI: [String: AppBskyFeedDefs.PostView]
    do {
      quotedPostsByURI = try await hydratePosts(allQuotedURIs)
    } catch is CancellationError {
      return
    } catch {
      guard scopeIsCurrent() else { return }
      quotedPostsByURI = [:]
    }

    for trend in quoteBearingTrends {
      guard scopeIsCurrent() else { return }
      if !store.hasFreshEntry(for: trend.cacheKey) {
        let quotedPosts = trend.quotedURIs.compactMap { quotedPostsByURI[$0.uriString()] }
        store.storePrehydratedEntry(
          key: trend.cacheKey,
          posts: trend.posts,
          quotedPosts: quotedPosts,
          expectedRevision: revision
        )
      }
      store.releasePreviewBatchKey(trend.cacheKey, batchID: batchID)
    }
  }

  /// Overlaps labeler definition lookup with Nest candidate lookup, immediately releases
  /// `.unavailable` trend keys so their per-trend fallbacks start without waiting, and runs
  /// two-wave hydration for served trends.
  @MainActor
  static func hydrateServerBatch(
    requests: [TrendTopicPreviewCandidates.Request],
    labelers: String,
    batchID: UUID,
    revision: Int,
    store: TrendingTopicMediaStore,
    scopeIsCurrent: @escaping @MainActor @Sendable () -> Bool,
    loadLabelDefinitions: @escaping @MainActor @Sendable () async -> Void,
    fetchCandidates: @escaping @MainActor ([String]) async throws -> [String: TrendTopicPreviewCandidates.Outcome],
    hydratePosts: @escaping @MainActor ([ATProtocolURI]) async throws -> [String: AppBskyFeedDefs.PostView]
  ) async {
    guard !requests.isEmpty, scopeIsCurrent() else { return }

    let needsLabelDefinitions = store.labelDefinitions(for: labelers) == nil
    async let labelDefinitionsTask: Void = {
      if needsLabelDefinitions {
        await loadLabelDefinitions()
      }
    }()

    let outcomes = try? await fetchCandidates(requests.map(\.feed))
    guard let outcomes, scopeIsCurrent() else {
      store.releasePreviewBatchKeys(requests.map { labelers + "|" + $0.link }, batchID: batchID)
      return
    }

    let served = TrendTopicPreviewCandidates.servedLinks(requests, outcomes: outcomes)
    let servedLinkSet = Set(served.map(\.link))
    let unavailableKeys = requests.compactMap { request in
      servedLinkSet.contains(request.link) ? nil : (labelers + "|" + request.link)
    }

    if !unavailableKeys.isEmpty {
      store.releasePreviewBatchKeys(unavailableKeys, batchID: batchID)
    }

    guard !served.isEmpty else {
      await labelDefinitionsTask
      return
    }

    let servedInputs = served.map { entry in
      BatchTrendInput(cacheKey: labelers + "|" + entry.link, orderedPostURIs: entry.uris)
    }

    do {
      try await hydrateTwoWaveBatch(
        trends: servedInputs,
        batchID: batchID,
        revision: revision,
        store: store,
        scopeIsCurrent: scopeIsCurrent,
        awaitPrerequisitesBeforeCaching: {
          await labelDefinitionsTask
        },
        hydratePosts: hydratePosts
      )
    } catch {
      // Nothing is cached when hydration fails or is cancelled, so served trends fall back.
      store.releasePreviewBatchKeys(servedInputs.map(\.cacheKey), batchID: batchID)
    }
  }
}
