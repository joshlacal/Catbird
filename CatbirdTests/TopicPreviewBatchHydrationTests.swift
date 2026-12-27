import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Topic preview two-wave batch hydration", .serialized)
@MainActor
struct TopicPreviewBatchHydrationTests {
  private enum TestError: Error {
    case timeout
    case networkFailure
  }

  private let timestamp = "2026-01-01T00:00:00Z"
  private let fixtureCID = "bafyreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku"

  // MARK: - Concurrent bounded chunk hydration

  @Test("fetchHydratedPostsByURI deduplicates URIs and hydrates 25-URI chunks concurrently within cap")
  func concurrentBoundedChunkHydration() async throws {
    let uniquePosts = try (0..<70).map { index in
      try postView("post-\(index)", author: (index % 5) + 1)
    }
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
          return try await withCheckedThrowingContinuation { continuation in
            continuations.append(continuation)
          }
        }
      )
    }

    try await waitUntil { continuations.count == 2 }
    #expect(maxConcurrentChunks == 2)
    #expect(receivedChunks.count == 2)
    #expect(receivedChunks[0].count == 25)
    #expect(receivedChunks[1].count == 25)

    // Completing chunk 0 should admit chunk 2 (remaining 20 URIs).
    let firstChunkPosts = receivedChunks[0].compactMap { postByURI[$0.uriString()] }
    continuations[0].resume(returning: firstChunkPosts)

    try await waitUntil { continuations.count == 3 }
    #expect(maxConcurrentChunks == 2)
    #expect(receivedChunks[2].count == 20)

    let secondChunkPosts = receivedChunks[1].compactMap { postByURI[$0.uriString()] }
    let thirdChunkPosts = receivedChunks[2].compactMap { postByURI[$0.uriString()] }
    continuations[1].resume(returning: secondChunkPosts)
    continuations[2].resume(returning: thirdChunkPosts)

    let merged = try await fetchTask.value
    #expect(merged.count == 70)
    for post in uniquePosts {
      #expect(merged[post.uri.uriString()]?.uri == post.uri)
    }
  }

  @Test("fetchHydratedPostsByURI aborts with CancellationError when scope becomes stale mid-flight")
  func chunkHydrationAbortsOnScopeChange() async throws {
    let posts = try (0..<30).map { try postView("scope-\($0)", author: 1) }
    var scopeCurrent = true
    var continuations: [CheckedContinuation<[AppBskyFeedDefs.PostView], any Error>] = []

    let fetchTask = Task { @MainActor in
      try await TopicPreviewBatchHydration.fetchHydratedPostsByURI(
        uris: posts.map(\.uri),
        chunkSize: 25,
        maxConcurrentChunks: 2,
        scopeIsCurrent: { scopeCurrent },
        fetchChunk: { _ in
          try await withCheckedThrowingContinuation { continuation in
            continuations.append(continuation)
          }
        }
      )
    }

    try await waitUntil { continuations.count == 2 }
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
    let revision = store.revision
    let batchID = UUID()

    let sharedQuote = try postView("shared-quote", author: 10, embed: images("shared-quote"))
    let quoteB = try postView("quote-b", author: 11, embed: images("quote-b"))
    let quoteC = try postView("quote-c", author: 12, embed: images("quote-c"))

    let plainPostA = try postView("plain-a", author: 1, embed: images("plain-a"))
    let quotePostB1 = try postView("wrapper-b1", author: 2, embed: quotedRecord(for: sharedQuote))
    let quotePostB2 = try postView("wrapper-b2", author: 3, embed: quotedRecord(for: quoteB))
    let quotePostC1 = try postView("wrapper-c1", author: 4, embed: quotedRecord(for: sharedQuote))
    let quotePostC2 = try postView("wrapper-c2", author: 5, embed: quotedRecord(for: quoteC))

    let allPostsByURI = Dictionary(
      uniqueKeysWithValues: [
        sharedQuote, quoteB, quoteC, plainPostA, quotePostB1, quotePostB2, quotePostC1, quotePostC2
      ].map { ($0.uri.uriString(), $0) }
    )

    let keyA = "|trend-a"
    let keyB = "|trend-b"
    let keyC = "|trend-c"
    let inputs = [
      TopicPreviewBatchHydration.BatchTrendInput(cacheKey: keyA, orderedPostURIs: [plainPostA.uri.uriString()]),
      TopicPreviewBatchHydration.BatchTrendInput(
        cacheKey: keyB,
        orderedPostURIs: [quotePostB1.uri.uriString(), quotePostB2.uri.uriString()]
      ),
      TopicPreviewBatchHydration.BatchTrendInput(
        cacheKey: keyC,
        orderedPostURIs: [quotePostC1.uri.uriString(), quotePostC2.uri.uriString()]
      )
    ]

    var waveRequests: [[String]] = []
    var wave2Continuation: CheckedContinuation<[String: AppBskyFeedDefs.PostView], any Error>?

    let batchTask = Task { @MainActor in
      defer { store.finishPreviewBatch(id: batchID) }
      try? await TopicPreviewBatchHydration.hydrateTwoWaveBatch(
        trends: inputs,
        batchID: batchID,
        revision: revision,
        store: store,
        scopeIsCurrent: { store.isActive && store.revision == revision },
        hydratePosts: { uris in
          let rawURIs = uris.map { $0.uriString() }
          waveRequests.append(rawURIs)
          if waveRequests.count == 1 {
            return Dictionary(uniqueKeysWithValues: rawURIs.compactMap { raw in
              allPostsByURI[raw].map { (raw, $0) }
            })
          }
          return try await withCheckedThrowingContinuation { continuation in
            wave2Continuation = continuation
          }
        }
      )
    }
    store.registerPreviewBatch(id: batchID, task: batchTask, for: [keyA, keyB, keyC])

    var unblocked = Set<String>()
    let waiterA = Task { @MainActor in
      await store.waitForPreviewBatch(for: keyA)
      unblocked.insert(keyA)
    }
    let waiterB = Task { @MainActor in
      await store.waitForPreviewBatch(for: keyB)
      unblocked.insert(keyB)
    }
    let waiterC = Task { @MainActor in
      await store.waitForPreviewBatch(for: keyC)
      unblocked.insert(keyC)
    }

    // Wait until Wave 2 has started and is paused.
    try await waitUntil { wave2Continuation != nil }
    try await waitUntil { unblocked.contains(keyA) }

    // Quote-free Trend A is already unblocked and cached before Wave 2 finishes.
    #expect(unblocked == [keyA])
    #expect(store.hasFreshEntry(for: keyA))
    #expect(store.preview(key: keyA, context: .init()).media.count == 1)
    #expect(!store.hasFreshEntry(for: keyB))
    #expect(!store.hasFreshEntry(for: keyC))

    // Wave 2 deduplicated sharedQuote across Trend B and Trend C.
    #expect(waveRequests.count == 2)
    #expect(
      waveRequests[1] == [sharedQuote.uri.uriString(), quoteB.uri.uriString(), quoteC.uri.uriString()]
    )

    let wave2Result = Dictionary(
      uniqueKeysWithValues: [sharedQuote, quoteB, quoteC].map { ($0.uri.uriString(), $0) }
    )
    wave2Continuation?.resume(returning: wave2Result)

    await batchTask.value
    await waiterA.value
    await waiterB.value
    await waiterC.value

    #expect(unblocked == [keyA, keyB, keyC])
    #expect(store.hasFreshEntry(for: keyB))
    #expect(store.hasFreshEntry(for: keyC))
    #expect(store.preview(key: keyB, context: .init()).media.count == 2)
    #expect(store.preview(key: keyC, context: .init()).media.count == 2)
  }

  @Test("Two-wave batch issues zero quote requests when no trend contains quoted posts")
  func twoWaveBatchSkipsWaveTwoWhenNoQuotes() async throws {
    let store = TrendingTopicMediaStore()
    let revision = store.revision
    let batchID = UUID()

    let post1 = try postView("noquote-1", author: 1, embed: images("noquote-1"))
    let post2 = try postView("noquote-2", author: 2, embed: images("noquote-2"))
    let postsByURI = [post1.uri.uriString(): post1, post2.uri.uriString(): post2]

    var waveCount = 0
    let inputs = [
      TopicPreviewBatchHydration.BatchTrendInput(cacheKey: "|t1", orderedPostURIs: [post1.uri.uriString()]),
      TopicPreviewBatchHydration.BatchTrendInput(cacheKey: "|t2", orderedPostURIs: [post2.uri.uriString()])
    ]

    let batchTask = Task { @MainActor in
      defer { store.finishPreviewBatch(id: batchID) }
      try? await TopicPreviewBatchHydration.hydrateTwoWaveBatch(
        trends: inputs,
        batchID: batchID,
        revision: revision,
        store: store,
        scopeIsCurrent: { store.isActive && store.revision == revision },
        hydratePosts: { _ in
          waveCount += 1
          return postsByURI
        }
      )
    }
    store.registerPreviewBatch(id: batchID, task: batchTask, for: ["|t1", "|t2"])
    await batchTask.value

    #expect(waveCount == 1)
    #expect(store.hasFreshEntry(for: "|t1"))
    #expect(store.hasFreshEntry(for: "|t2"))
    #expect(!store.hasInFlightPreviewBatch(for: "|t1"))
    #expect(!store.hasInFlightPreviewBatch(for: "|t2"))
  }

  @Test("Wave 2 non-cancellation failure still caches primary posts, while cancellation does not")
  func twoWaveBatchWaveTwoFailureAndCancellation() async throws {
    let store = TrendingTopicMediaStore()
    let revision = store.revision
    let quote = try postView("q-fail", author: 9, embed: images("q-fail"))
    let wrapper = try postView("w-fail", author: 2, embed: quotedRecord(for: quote))
    let plain = try postView("p-fail", author: 1, embed: images("p-fail"))
    let primaryByURI = [wrapper.uri.uriString(): wrapper, plain.uri.uriString(): plain]

    // Non-cancellation error in Wave 2 preserves primary posts with empty quotes.
    let failBatchID = UUID()
    var callIndex = 0
    let failTask = Task { @MainActor in
      defer { store.finishPreviewBatch(id: failBatchID) }
      try? await TopicPreviewBatchHydration.hydrateTwoWaveBatch(
        trends: [
          .init(cacheKey: "|trend-wave2-err", orderedPostURIs: [wrapper.uri.uriString(), plain.uri.uriString()])
        ],
        batchID: failBatchID,
        revision: revision,
        store: store,
        scopeIsCurrent: { store.isActive && store.revision == revision },
        hydratePosts: { _ in
          callIndex += 1
          if callIndex == 1 { return primaryByURI }
          throw TestError.networkFailure
        }
      )
    }
    store.registerPreviewBatch(id: failBatchID, task: failTask, for: ["|trend-wave2-err"])
    await failTask.value
    #expect(store.hasFreshEntry(for: "|trend-wave2-err"))
    #expect(store.preview(key: "|trend-wave2-err", context: .init()).media.count == 1)

    // CancellationError in Wave 2 does not cache the trend.
    let cancelBatchID = UUID()
    callIndex = 0
    let cancelTask = Task { @MainActor in
      defer { store.finishPreviewBatch(id: cancelBatchID) }
      try? await TopicPreviewBatchHydration.hydrateTwoWaveBatch(
        trends: [.init(cacheKey: "|trend-wave2-cancel", orderedPostURIs: [wrapper.uri.uriString()])],
        batchID: cancelBatchID,
        revision: revision,
        store: store,
        scopeIsCurrent: { store.isActive && store.revision == revision },
        hydratePosts: { _ in
          callIndex += 1
          if callIndex == 1 { return primaryByURI }
          throw CancellationError()
        }
      )
    }
    store.registerPreviewBatch(id: cancelBatchID, task: cancelTask, for: ["|trend-wave2-cancel"])
    await cancelTask.value
    #expect(!store.hasFreshEntry(for: "|trend-wave2-cancel"))
    #expect(!store.hasInFlightPreviewBatch(for: "|trend-wave2-cancel"))
  }

  // MARK: - Server batch overlap & unavailable release

  @Test("Server batch overlaps label definitions with Nest fetch and releases unavailable trends immediately")
  func serverBatchOverlapsLabelDefinitionsAndReleasesUnavailableImmediately() async throws {
    let store = TrendingTopicMediaStore()
    let revision = store.revision
    let batchID = UUID()
    let labelers = "did:plc:customlabeler"

    let servedPost = try postView("served-1", author: 1, embed: images("served-1"))
    let servedFeed = "at://did:plc:qrz3lhbyuxbeilrc6nekdqme/app.bsky.feed.generator/1"
    let unavailableFeed = "at://did:plc:qrz3lhbyuxbeilrc6nekdqme/app.bsky.feed.generator/2"
    let requests = [
      TrendTopicPreviewCandidates.Request(link: "/profile/trending.bsky.app/feed/1", feed: servedFeed),
      TrendTopicPreviewCandidates.Request(link: "/profile/trending.bsky.app/feed/2", feed: unavailableFeed)
    ]
    let servedKey = labelers + "|" + requests[0].link
    let unavailableKey = labelers + "|" + requests[1].link

    var labelDefsContinuation: CheckedContinuation<Void, Never>?
    var candidatesContinuation: CheckedContinuation<[String: TrendTopicPreviewCandidates.Outcome], any Error>?
    var hydrateContinuation: CheckedContinuation<[String: AppBskyFeedDefs.PostView], any Error>?

    let batchTask = Task { @MainActor in
      defer { store.finishPreviewBatch(id: batchID) }
      await TopicPreviewBatchHydration.hydrateServerBatch(
        requests: requests,
        labelers: labelers,
        batchID: batchID,
        revision: revision,
        store: store,
        scopeIsCurrent: { store.isActive && store.revision == revision },
        loadLabelDefinitions: {
          await withCheckedContinuation { continuation in
            labelDefsContinuation = continuation
          }
          store.setLabelDefinitions([:], for: labelers)
        },
        fetchCandidates: { _ in
          try await withCheckedThrowingContinuation { continuation in
            candidatesContinuation = continuation
          }
        },
        hydratePosts: { _ in
          try await withCheckedThrowingContinuation { continuation in
            hydrateContinuation = continuation
          }
        }
      )
    }
    store.registerPreviewBatch(id: batchID, task: batchTask, for: [servedKey, unavailableKey])

    var unblocked = Set<String>()
    let servedWaiter = Task { @MainActor in
      await store.waitForPreviewBatch(for: servedKey)
      unblocked.insert(servedKey)
    }
    let unavailableWaiter = Task { @MainActor in
      await store.waitForPreviewBatch(for: unavailableKey)
      unblocked.insert(unavailableKey)
    }

    // Both label definitions and Nest candidate lookup must start concurrently.
    try await waitUntil { labelDefsContinuation != nil && candidatesContinuation != nil }

    // Return Nest response with one served and one unavailable trend.
    candidatesContinuation?.resume(
      returning: [
        servedFeed: .candidates([servedPost.uri.uriString()]),
        unavailableFeed: .unavailable
      ]
    )

    // Unavailable trend unblocks immediately while Wave 1 hydration and label definitions are still in flight.
    try await waitUntil { unblocked.contains(unavailableKey) && hydrateContinuation != nil }
    #expect(unblocked == [unavailableKey])
    #expect(!store.hasFreshEntry(for: unavailableKey))
    #expect(store.hasInFlightPreviewBatch(for: servedKey))

    // Finish Wave 1 hydration and label definitions; served trend now caches and unblocks.
    hydrateContinuation?.resume(returning: [servedPost.uri.uriString(): servedPost])
    labelDefsContinuation?.resume()

    await batchTask.value
    await servedWaiter.value
    await unavailableWaiter.value

    #expect(unblocked == [unavailableKey, servedKey])
    #expect(store.hasFreshEntry(for: servedKey))
    #expect(store.labelDefinitions(for: labelers) != nil)
    #expect(!store.hasFreshEntry(for: unavailableKey))
  }

  @Test("Server batch skips label definition lookup when already cached for labeler set")
  func serverBatchSkipsLabelDefinitionsWhenCached() async throws {
    let store = TrendingTopicMediaStore()
    let revision = store.revision
    let batchID = UUID()
    let labelers = "did:plc:cachedlabeler"
    store.setLabelDefinitions([:], for: labelers)

    let feed = "at://did:plc:qrz3lhbyuxbeilrc6nekdqme/app.bsky.feed.generator/10"
    let request = TrendTopicPreviewCandidates.Request(link: "/profile/trending.bsky.app/feed/10", feed: feed)
    var labelLoadCount = 0

    let batchTask = Task { @MainActor in
      defer { store.finishPreviewBatch(id: batchID) }
      await TopicPreviewBatchHydration.hydrateServerBatch(
        requests: [request],
        labelers: labelers,
        batchID: batchID,
        revision: revision,
        store: store,
        scopeIsCurrent: { store.isActive && store.revision == revision },
        loadLabelDefinitions: { labelLoadCount += 1 },
        fetchCandidates: { _ in [feed: .unavailable] },
        hydratePosts: { _ in [:] }
      )
    }
    store.registerPreviewBatch(id: batchID, task: batchTask, for: [labelers + "|" + request.link])
    await batchTask.value

    #expect(labelLoadCount == 0)
  }

  // MARK: - Readiness waiter cancellation & invalidation hygiene

  @Test("Cancelling an individual waiter or invalidating the store cleans up without leaking or poisoning cache")
  func readinessWaiterCancellationAndInvalidationHygiene() async throws {
    let store = TrendingTopicMediaStore()
    let batchID = UUID()
    var owningTaskCancelled = false

    let owningTask = Task { @MainActor in
      defer { store.finishPreviewBatch(id: batchID) }
      do {
        try await Task.sleep(for: .seconds(60))
      } catch {
        owningTaskCancelled = Task.isCancelled
      }
    }
    store.registerPreviewBatch(id: batchID, task: owningTask, for: ["k1", "k2"])

    var completedWaiters = Set<String>()
    let cancelledWaiter = Task { @MainActor in
      await store.waitForPreviewBatch(for: "k1")
      completedWaiters.insert("k1-cancelled")
    }
    let remainingWaiter1 = Task { @MainActor in
      await store.waitForPreviewBatch(for: "k1")
      completedWaiters.insert("k1-other")
    }
    let remainingWaiter2 = Task { @MainActor in
      await store.waitForPreviewBatch(for: "k2")
      completedWaiters.insert("k2")
    }

    for _ in 0..<10 { await Task.yield() }

    // Cancelling one waiter resumes only that waiter; others stay pending.
    cancelledWaiter.cancel()
    await cancelledWaiter.value
    #expect(completedWaiters == ["k1-cancelled"])
    #expect(store.hasInFlightPreviewBatch(for: "k1"))
    #expect(store.hasInFlightPreviewBatch(for: "k2"))

    // Graph invalidation cancels the owning batch task and resumes all remaining waiters.
    store.invalidateForGraphChange()
    await remainingWaiter1.value
    await remainingWaiter2.value
    await owningTask.value

    #expect(owningTaskCancelled)
    #expect(completedWaiters == ["k1-cancelled", "k1-other", "k2"])
    #expect(!store.hasInFlightPreviewBatch(for: "k1"))
    #expect(!store.hasInFlightPreviewBatch(for: "k2"))
    #expect(!store.hasFreshEntry(for: "k1"))
    #expect(!store.hasFreshEntry(for: "k2"))
  }

  @Test("Suspension, labeler invalidation, and inactive state cancel batches and resume waiters cleanly")
  func invalidationPathsResumeAllWaiters() async throws {
    let actions: [@MainActor (TrendingTopicMediaStore) -> Void] = [
      { $0.invalidateForSuspension() },
      { $0.invalidate(labelers: "did:plc:newlabeler") },
      { $0.setActive(false) }
    ]

    for action in actions {
      let store = TrendingTopicMediaStore()
      let batchID = UUID()
      let owningTask = Task { @MainActor in
        defer { store.finishPreviewBatch(id: batchID) }
        try? await Task.sleep(for: .seconds(60))
      }
      store.registerPreviewBatch(id: batchID, task: owningTask, for: ["key"])

      var waiterResumed = false
      let waiter = Task { @MainActor in
        await store.waitForPreviewBatch(for: "key")
        waiterResumed = true
      }
      for _ in 0..<10 { await Task.yield() }

      action(store)
      await waiter.value
      await owningTask.value

      #expect(waiterResumed)
      #expect(!store.hasInFlightPreviewBatch(for: "key"))
    }
  }

  @Test("A stale batch ID cannot release a newer batch's readiness key")
  func staleBatchCannotReleaseNewerKey() async throws {
    let store = TrendingTopicMediaStore()
    let oldBatchID = UUID()
    let newBatchID = UUID()
    let dummyTask = Task<Void, Never> {}

    store.registerPreviewBatch(id: oldBatchID, task: dummyTask, for: ["shared"])
    store.registerPreviewBatch(id: newBatchID, task: dummyTask, for: ["shared"])

    store.releasePreviewBatchKey("shared", batchID: oldBatchID)
    store.finishPreviewBatch(id: oldBatchID)
    #expect(store.hasInFlightPreviewBatch(for: "shared"))

    store.releasePreviewBatchKey("shared", batchID: newBatchID)
    #expect(!store.hasInFlightPreviewBatch(for: "shared"))
  }

  // MARK: - Helpers

  private func waitUntil(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while !condition() {
      guard ContinuousClock.now < deadline else { throw TestError.timeout }
      await Task.yield()
    }
  }

  private func did(_ index: Int) -> String { "did:plc:batchauthor\(index)" }

  private func uri(_ key: String, author: Int = 1) -> String {
    "at://\(did(author))/app.bsky.feed.post/\(key)"
  }

  private func postView(
    _ key: String,
    author: Int = 1,
    embed: [String: Any]? = nil
  ) throws -> AppBskyFeedDefs.PostView {
    let record: [String: Any] = [
      "$type": "app.bsky.feed.post",
      "text": "Post \(key)",
      "createdAt": timestamp
    ]
    let profile: [String: Any] = [
      "did": did(author),
      "handle": "author\(author).test",
      "avatar": "https://cdn.example.test/avatar-\(author).jpg",
      "labels": []
    ]
    var post: [String: Any] = [
      "$type": "app.bsky.feed.defs#postView",
      "uri": uri(key, author: author),
      "cid": fixtureCID,
      "author": profile,
      "record": record,
      "indexedAt": timestamp,
      "likeCount": 2,
      "labels": []
    ]
    if let embed { post["embed"] = embed }
    let data = try JSONSerialization.data(withJSONObject: post)
    return try JSONDecoder().decode(AppBskyFeedDefs.PostView.self, from: data)
  }

  private func images(_ key: String) -> [String: Any] {
    [
      "$type": "app.bsky.embed.images#view",
      "images": [
        [
          "thumb": "https://cdn.example.test/\(key)-thumb.jpg",
          "fullsize": "https://cdn.example.test/\(key)-full.jpg",
          "alt": "Image \(key)"
        ]
      ]
    ]
  }

  private func quotedRecord(for post: AppBskyFeedDefs.PostView) throws -> [String: Any] {
    let encoded = try #require(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(post)) as? [String: Any]
    )
    var record: [String: Any] = [
      "$type": "app.bsky.embed.record#viewRecord",
      "uri": post.uri.uriString(),
      "cid": fixtureCID,
      "author": try #require(encoded["author"]),
      "value": try #require(encoded["record"]),
      "indexedAt": timestamp
    ]
    if let labels = encoded["labels"] { record["labels"] = labels }
    if let embed = encoded["embed"] { record["embeds"] = [embed] }
    return ["$type": "app.bsky.embed.record#view", "record": record]
  }
}
