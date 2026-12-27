import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Topic preview two-wave batch hydration", .serialized)
@MainActor
struct TopicPreviewBatchHydrationTests {
  // MARK: - Concurrent bounded chunk hydration

  @Test("fetchHydratedPostsByURI deduplicates URIs and hydrates 25-URI chunks concurrently within cap")
  func concurrentBoundedChunkHydration() async throws {
    let uniquePosts = try (0..<70).map { try TopicPreviewBatchTestFixture.postView("post-\($0)", author: ($0 % 5) + 1) }
    let postByURI = Dictionary(uniqueKeysWithValues: uniquePosts.map { ($0.uri.uriString(), $0) })
    let inputURIs = uniquePosts.map(\.uri) + uniquePosts.prefix(5).map(\.uri)

    var receivedChunks: [[ATProtocolURI]] = []
    var activeChunks = 0
    var maxConcurrentChunks = 0
    var continuations: [CheckedContinuation<[AppBskyFeedDefs.PostView], any Error>] = []

    let fetchTask = Task { @MainActor in
      try await TopicPreviewBatchHydration.fetchHydratedPostsByURI(
        uris: inputURIs,
        chunkSize: 25,
        maxConcurrentChunks: 2,
        scopeIsCurrent: { true },
        fetchChunk: { chunk in
          receivedChunks.append(chunk)
          activeChunks += 1
          maxConcurrentChunks = max(maxConcurrentChunks, activeChunks)
          defer { activeChunks -= 1 }
          return try await withCheckedThrowingContinuation { continuations.append($0) }
        }
      )
    }

    try await TopicPreviewBatchTestFixture.waitUntil { continuations.count == 2 }
    #expect(maxConcurrentChunks == 2)
    #expect(receivedChunks.map(\.count) == [25, 25])

    continuations[0].resume(returning: receivedChunks[0].compactMap { postByURI[$0.uriString()] })
    try await TopicPreviewBatchTestFixture.waitUntil { continuations.count == 3 }
    #expect(maxConcurrentChunks == 2)
    #expect(receivedChunks[2].count == 20)

    continuations[1].resume(returning: receivedChunks[1].compactMap { postByURI[$0.uriString()] })
    continuations[2].resume(returning: receivedChunks[2].compactMap { postByURI[$0.uriString()] })

    let merged = try await fetchTask.value
    #expect(merged.count == 70)
    #expect(uniquePosts.allSatisfy { merged[$0.uri.uriString()]?.uri == $0.uri })
  }

  @Test("fetchHydratedPostsByURI aborts with CancellationError when scope becomes stale mid-flight")
  func chunkHydrationAbortsOnScopeChange() async throws {
    let posts = try (0..<30).map { try TopicPreviewBatchTestFixture.postView("scope-\($0)", author: 1) }
    var scopeCurrent = true
    var continuations: [CheckedContinuation<[AppBskyFeedDefs.PostView], any Error>] = []

    let fetchTask = Task { @MainActor in
      try await TopicPreviewBatchHydration.fetchHydratedPostsByURI(
        uris: posts.map(\.uri),
        chunkSize: 25,
        maxConcurrentChunks: 2,
        scopeIsCurrent: { scopeCurrent },
        fetchChunk: { _ in
          try await withCheckedThrowingContinuation { continuations.append($0) }
        }
      )
    }

    try await TopicPreviewBatchTestFixture.waitUntil { continuations.count == 2 }
    scopeCurrent = false
    continuations[0].resume(returning: Array(posts.prefix(25)))
    continuations[1].resume(returning: Array(posts.suffix(5)))

    await #expect(throws: CancellationError.self) {
      _ = try await fetchTask.value
    }
  }

  // MARK: - Two-wave batch hydration

  @Test("Quote-free trends cache and unblock after Wave 1 while quote-bearing trends deduplicate into Wave 2")
  func twoWaveBatchCachesQuoteFreeImmediatelyAndDeduplicatesQuotes() async throws {
    let store = TrendingTopicMediaStore()
    let batchID = UUID()
    let fixture = try TopicPreviewBatchTestFixture.makeTwoWaveQuoteFixture()
    let keys = fixture.inputs.map(\.cacheKey)

    var waveRequests: [[String]] = []
    var wave2Continuation: CheckedContinuation<[String: AppBskyFeedDefs.PostView], any Error>?
    let context = TopicPreviewBatchTestFixture.makeContext(batchID: batchID, store: store) {
      let rawURIs = $0.map { $0.uriString() }
      waveRequests.append(rawURIs)
      if waveRequests.count == 1 {
        let matched = rawURIs.compactMap { raw in fixture.allPostsByURI[raw].map { (raw, $0) } }
        return Dictionary(uniqueKeysWithValues: matched)
      }
      return try await withCheckedThrowingContinuation { wave2Continuation = $0 }
    }
    let batchTask = Task { @MainActor in
      defer { store.finishPreviewBatch(id: batchID) }
      try? await TopicPreviewBatchHydration.hydrateTwoWaveBatch(trends: fixture.inputs, context: context)
    }
    store.registerPreviewBatch(id: batchID, task: batchTask, for: keys)

    var unblocked = Set<String>()
    let waiters = keys.map { key in
      Task { @MainActor in
        await store.waitForPreviewBatch(for: key)
        unblocked.insert(key)
      }
    }

    try await TopicPreviewBatchTestFixture.waitUntil { wave2Continuation != nil && unblocked.contains(keys[0]) }
    #expect(unblocked == [keys[0]] && store.hasFreshEntry(for: keys[0]))
    #expect(!store.hasFreshEntry(for: keys[1]) && !store.hasFreshEntry(for: keys[2]))
    #expect(store.preview(key: keys[0], context: .init()).media.count == 1)
    let expectedQuotes = [fixture.sharedQuote, fixture.quoteB, fixture.quoteC]
    #expect(waveRequests.count == 2 && waveRequests[1] == expectedQuotes.map { $0.uri.uriString() })

    let wave2Posts = Dictionary(uniqueKeysWithValues: expectedQuotes.map { ($0.uri.uriString(), $0) })
    wave2Continuation?.resume(returning: wave2Posts)
    await batchTask.value
    for waiter in waiters { await waiter.value }

    #expect(unblocked == Set(keys))
    #expect(store.preview(key: keys[1], context: .init()).media.count == 2)
    #expect(store.preview(key: keys[2], context: .init()).media.count == 2)
  }

  @Test("Two-wave batch issues zero quote requests when no trend contains quoted posts")
  func twoWaveBatchSkipsWaveTwoWhenNoQuotes() async throws {
    let store = TrendingTopicMediaStore()
    let batchID = UUID()
    let post1 = try TopicPreviewBatchTestFixture.imagePost("noquote-1", author: 1)
    let post2 = try TopicPreviewBatchTestFixture.imagePost("noquote-2", author: 2)
    let postsByURI = [post1.uri.uriString(): post1, post2.uri.uriString(): post2]
    let inputs = [
      TopicPreviewBatchHydration.BatchTrendInput(cacheKey: "|t1", orderedPostURIs: [post1.uri.uriString()]),
      TopicPreviewBatchHydration.BatchTrendInput(cacheKey: "|t2", orderedPostURIs: [post2.uri.uriString()])
    ]

    var waveCount = 0
    let context = TopicPreviewBatchTestFixture.makeContext(batchID: batchID, store: store) { _ in
      waveCount += 1
      return postsByURI
    }
    let batchTask = Task { @MainActor in
      defer { store.finishPreviewBatch(id: batchID) }
      try? await TopicPreviewBatchHydration.hydrateTwoWaveBatch(trends: inputs, context: context)
    }
    store.registerPreviewBatch(id: batchID, task: batchTask, for: ["|t1", "|t2"])
    await batchTask.value

    #expect(waveCount == 1)
    #expect(store.hasFreshEntry(for: "|t1") && store.hasFreshEntry(for: "|t2"))
    #expect(!store.hasInFlightPreviewBatch(for: "|t1") && !store.hasInFlightPreviewBatch(for: "|t2"))
  }

  @Test("Wave 2 non-cancellation failure still caches primary posts")
  func twoWaveBatchWaveTwoFailureCachesPrimaryPosts() async throws {
    let store = TrendingTopicMediaStore()
    let batchID = UUID()
    let quote = try TopicPreviewBatchTestFixture.imagePost("q-fail", author: 9)
    let wrapper = try TopicPreviewBatchTestFixture.quotePost("w-fail", author: 2, quoting: quote)
    let plain = try TopicPreviewBatchTestFixture.imagePost("p-fail", author: 1)
    let primaryByURI = [wrapper.uri.uriString(): wrapper, plain.uri.uriString(): plain]

    var callIndex = 0
    let context = TopicPreviewBatchTestFixture.makeContext(batchID: batchID, store: store) { _ in
      callIndex += 1
      if callIndex == 1 { return primaryByURI }
      throw TopicPreviewBatchTestFixture.TestError.networkFailure
    }
    let trend = TopicPreviewBatchHydration.BatchTrendInput(
      cacheKey: "|trend-wave2-err",
      orderedPostURIs: [wrapper.uri.uriString(), plain.uri.uriString()]
    )
    let batchTask = Task { @MainActor in
      defer { store.finishPreviewBatch(id: batchID) }
      try? await TopicPreviewBatchHydration.hydrateTwoWaveBatch(trends: [trend], context: context)
    }
    store.registerPreviewBatch(id: batchID, task: batchTask, for: [trend.cacheKey])
    await batchTask.value

    #expect(store.hasFreshEntry(for: trend.cacheKey))
    #expect(store.preview(key: trend.cacheKey, context: .init()).media.count == 1)
  }

  @Test("Wave 2 cancellation does not cache the trend")
  func twoWaveBatchWaveTwoCancellationDoesNotCache() async throws {
    let store = TrendingTopicMediaStore()
    let batchID = UUID()
    let quote = try TopicPreviewBatchTestFixture.imagePost("q-cancel", author: 9)
    let wrapper = try TopicPreviewBatchTestFixture.quotePost("w-cancel", author: 2, quoting: quote)
    let primaryByURI = [wrapper.uri.uriString(): wrapper]

    var callIndex = 0
    let context = TopicPreviewBatchTestFixture.makeContext(batchID: batchID, store: store) { _ in
      callIndex += 1
      if callIndex == 1 { return primaryByURI }
      throw CancellationError()
    }
    let trend = TopicPreviewBatchHydration.BatchTrendInput(
      cacheKey: "|trend-wave2-cancel",
      orderedPostURIs: [wrapper.uri.uriString()]
    )
    let batchTask = Task { @MainActor in
      defer { store.finishPreviewBatch(id: batchID) }
      try? await TopicPreviewBatchHydration.hydrateTwoWaveBatch(trends: [trend], context: context)
    }
    store.registerPreviewBatch(id: batchID, task: batchTask, for: [trend.cacheKey])
    await batchTask.value

    #expect(!store.hasFreshEntry(for: trend.cacheKey))
    #expect(!store.hasInFlightPreviewBatch(for: trend.cacheKey))
  }
}
