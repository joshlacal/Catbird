import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Topic preview server batch and readiness signaling", .serialized)
@MainActor
struct TopicPreviewServerBatchAndReadinessTests {
  // MARK: - Server batch overlap & unavailable release

  @Test("Server batch overlaps label definitions with Nest fetch and releases unavailable trends immediately")
  func serverBatchOverlapsLabelDefinitionsAndReleasesUnavailableImmediately() async throws {
    let store = TrendingTopicMediaStore()
    let labelers = "did:plc:customlabeler"
    let servedPost = try TopicPreviewBatchTestFixture.imagePost("served-1", author: 1)
    let requests = [serverRequest(1), serverRequest(2)]
    let (servedKey, unavailableKey) = (labelers + "|" + requests[0].link, labelers + "|" + requests[1].link)

    var labelDefsCont: CheckedContinuation<Void, Never>?
    var candidatesCont: CheckedContinuation<[String: TrendTopicPreviewCandidates.Outcome], any Error>?
    var hydrateCont: CheckedContinuation<[String: AppBskyFeedDefs.PostView], any Error>?

    let batchTask = startServerBatch(
      requests: requests,
      batchID: UUID(),
      store: store,
      dependencies: .init(
        labelers: labelers,
        loadLabelDefinitions: {
          await withCheckedContinuation { labelDefsCont = $0 }
          store.setLabelDefinitions([:], for: labelers)
        },
        fetchCandidates: { _ in try await withCheckedThrowingContinuation { candidatesCont = $0 } }
      ),
      hydratePosts: { _ in try await withCheckedThrowingContinuation { hydrateCont = $0 } }
    )

    var unblocked = Set<String>()
    let waiters = [servedKey, unavailableKey].map { key in
      Task { @MainActor in
        await store.waitForPreviewBatch(for: key)
        unblocked.insert(key)
      }
    }

    try await TopicPreviewBatchTestFixture.waitUntil { labelDefsCont != nil && candidatesCont != nil }
    candidatesCont?.resume(
      returning: [requests[0].feed: .candidates([servedPost.uri.uriString()]), requests[1].feed: .unavailable]
    )
    try await TopicPreviewBatchTestFixture.waitUntil { unblocked.contains(unavailableKey) && hydrateCont != nil }
    #expect(unblocked == [unavailableKey] && !store.hasFreshEntry(for: unavailableKey))
    #expect(store.hasInFlightPreviewBatch(for: servedKey))

    hydrateCont?.resume(returning: [servedPost.uri.uriString(): servedPost])
    labelDefsCont?.resume()
    await batchTask.value
    for waiter in waiters { await waiter.value }

    #expect(unblocked == [unavailableKey, servedKey] && !store.hasFreshEntry(for: unavailableKey))
    #expect(store.hasFreshEntry(for: servedKey) && store.labelDefinitions(for: labelers) != nil)
  }

  @Test("Server batch skips label definition lookup when already cached for labeler set")
  func serverBatchSkipsLabelDefinitionsWhenCached() async throws {
    let store = TrendingTopicMediaStore()
    let batchID = UUID()
    let labelers = "did:plc:cachedlabeler"
    store.setLabelDefinitions([:], for: labelers)

    let feed = "at://did:plc:qrz3lhbyuxbeilrc6nekdqme/app.bsky.feed.generator/10"
    let request = TrendTopicPreviewCandidates.Request(link: "/profile/trending.bsky.app/feed/10", feed: feed)
    var labelLoadCount = 0

    let batchTask = startServerBatch(
      requests: [request],
      batchID: batchID,
      store: store,
      dependencies: .init(
        labelers: labelers,
        loadLabelDefinitions: { labelLoadCount += 1 },
        fetchCandidates: { _ in [feed: .unavailable] }
      ),
      hydratePosts: { _ in [:] }
    )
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

    cancelledWaiter.cancel()
    await cancelledWaiter.value
    #expect(completedWaiters == ["k1-cancelled"])
    #expect(store.hasInFlightPreviewBatch(for: "k1") && store.hasInFlightPreviewBatch(for: "k2"))

    store.invalidateForGraphChange()
    await remainingWaiter1.value
    await remainingWaiter2.value
    await owningTask.value

    #expect(owningTaskCancelled)
    #expect(completedWaiters == ["k1-cancelled", "k1-other", "k2"])
    #expect(!store.hasInFlightPreviewBatch(for: "k1") && !store.hasInFlightPreviewBatch(for: "k2"))
    #expect(!store.hasFreshEntry(for: "k1") && !store.hasFreshEntry(for: "k2"))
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

  private func serverRequest(_ id: Int) -> TrendTopicPreviewCandidates.Request {
    TrendTopicPreviewCandidates.Request(
      link: "/profile/trending.bsky.app/feed/\(id)",
      feed: "at://did:plc:qrz3lhbyuxbeilrc6nekdqme/app.bsky.feed.generator/\(id)"
    )
  }

  private func startServerBatch(
    requests: [TrendTopicPreviewCandidates.Request],
    batchID: UUID,
    store: TrendingTopicMediaStore,
    dependencies: TopicPreviewBatchHydration.ServerBatchDependencies,
    hydratePosts: @escaping @MainActor ([ATProtocolURI]) async throws -> [String: AppBskyFeedDefs.PostView]
  ) -> Task<Void, Never> {
    let context = TopicPreviewBatchTestFixture.makeContext(
      batchID: batchID,
      store: store,
      hydratePosts: hydratePosts
    )
    let task = Task { @MainActor in
      defer { store.finishPreviewBatch(id: batchID) }
      await TopicPreviewBatchHydration.hydrateServerBatch(
        requests: requests,
        context: context,
        dependencies: dependencies
      )
    }
    store.registerPreviewBatch(
      id: batchID,
      task: task,
      for: requests.map { dependencies.labelers + "|" + $0.link }
    )
    return task
  }
}
