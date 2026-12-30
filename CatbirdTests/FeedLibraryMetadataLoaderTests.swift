import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Feed library metadata loader")
@MainActor
struct FeedLibraryMetadataLoaderTests {
  private static let creatorDID = "did:plc:creator123"
  private static let sampleCID = "bafyreie5737gdxlw5i64vzichcalba3z2v5n6icifvx5xytvske7mr3hpm"
  private static let sampleDate = Date(timeIntervalSinceReferenceDate: 1_000_000)

  @Test("Warm FeedGeneratorInfoCache entries hydrate synchronously and skip getFeedGenerators")
  func warmCacheSkipsFeedRPC() async throws {
    let cache = FeedGeneratorInfoCache(now: { Self.sampleDate })
    let warmFeed = feedURI("cats")
    cache.store(try makeGeneratorView(uri: warmFeed, displayName: "Cats", handle: "feline.bsky.social"))

    let preparation = FeedLibraryMetadataLoader.prepare(libraryURIs: ["following", warmFeed], cache: cache)
    #expect(preparation.cachedMetadata.names == [warmFeed: "Cats"])
    #expect(preparation.cachedMetadata.creators == [warmFeed: "By @feline.bsky.social"])
    #expect(preparation.uncachedFeedURIs.isEmpty)
    #expect(preparation.listURIs.isEmpty)
    #expect(!preparation.hasPendingFetches)

    var feedBatchCalls = 0
    var listCalls = 0
    let loader = FeedLibraryMetadataLoader(
      cache: cache,
      fetchFeedBatch: { _ in
        feedBatchCalls += 1
        return []
      },
      fetchListDetails: { uri in
        listCalls += 1
        return try self.makeListView(uri: uri, name: "Unused")
      }
    )
    let fetched = await loader.loadRemaining(
      feedURIs: preparation.uncachedFeedURIs,
      listURIs: preparation.listURIs
    )
    #expect(fetched == FeedLibraryMetadata())
    #expect(feedBatchCalls == 0)
    #expect(listCalls == 0)
  }

  @Test("Deduplicates pinned and saved URIs and skips malformed or timeline entries")
  func deduplicatesAndSkipsMalformedURIs() {
    let cache = FeedGeneratorInfoCache(now: { Self.sampleDate })
    let feedOne = feedURI("one")
    let listOne = listURI("friends")
    let preparation = FeedLibraryMetadataLoader.prepare(
      libraryURIs: [
        "following", "home", feedOne, feedOne,
        "not-a-valid-uri/app.bsky.feed.generator/broken",
        listOne, listOne, "not-a-valid-uri/app.bsky.graph.list/broken"
      ],
      cache: cache
    )
    #expect(preparation.uncachedFeedURIs.map { $0.uriString() } == [feedOne])
    #expect(preparation.listURIs == [listOne])
    #expect(preparation.hasPendingFetches)
  }

  @Test("Uncached feeds split into concurrent 25-URI batches alongside cached and uncached lists")
  func concurrentFeedBatchesAndListsPopulateCache() async throws {
    let cache = FeedGeneratorInfoCache(now: { Self.sampleDate })
    let warmFeed = feedURI("warm")
    cache.store(try makeGeneratorView(uri: warmFeed, displayName: "Warm Feed", handle: "warm.bsky.social"))

    let uncachedFeeds = (0..<30).map { index in feedURI("feed-\(index)") }
    let cachedList = listURI("cached-list")
    let uncachedList = listURI("remote-list")
    let preparation = FeedLibraryMetadataLoader.prepare(
      libraryURIs: [warmFeed] + uncachedFeeds + [uncachedFeeds[0], cachedList, uncachedList, cachedList],
      cache: cache
    )
    #expect(preparation.cachedMetadata.names == [warmFeed: "Warm Feed"])
    #expect(preparation.uncachedFeedURIs.count == 30)
    #expect(preparation.listURIs == [cachedList, uncachedList])

    var cachedLists = [cachedList: try makeListView(uri: cachedList, name: "Cached Crew", handle: "cached.bsky.social")]
    var listNetworkCalls = 0
    var batchSizes: [Int] = []
    let gate = MetadataConcurrencyGate(expectedCount: 3)

    let loader = FeedLibraryMetadataLoader(
      cache: cache,
      fetchFeedBatch: { batch in
        batchSizes.append(batch.count)
        await gate.arriveAndWait()
        return try batch.map {
          try self.makeGeneratorView(uri: $0.uriString(), displayName: "Feed", handle: "author.bsky.social")
        }
      },
      fetchListDetails: { uri in
        if let existing = cachedLists[uri] { return existing }
        listNetworkCalls += 1
        await gate.arriveAndWait()
        let fetched = try self.makeListView(uri: uri, name: "Remote List", handle: "lists.bsky.social")
        cachedLists[uri] = fetched
        return fetched
      }
    )

    var incrementalUpdates = 0
    let fetched = await loader.loadRemaining(
      feedURIs: preparation.uncachedFeedURIs, listURIs: preparation.listURIs,
      onUpdate: { _ in incrementalUpdates += 1 }
    )
    #expect(batchSizes.sorted() == [5, 25])
    #expect(listNetworkCalls == 1 && gate.maxConcurrentArrivals == 3 && incrementalUpdates == 4)
    #expect(fetched.names[cachedList] == "Cached Crew" && fetched.creators[cachedList] == "List by @cached.bsky.social")
    #expect(fetched.names[uncachedList] == "Remote List")
    #expect(fetched.creators[uncachedList] == "List by @lists.bsky.social")
    #expect(uncachedFeeds.allSatisfy { fetched.names[$0] == "Feed" && cache.generator(for: $0) != nil })
  }

  @Test("Partial failure in one feed batch or list does not abort sibling fetches")
  func partialFailuresAreIsolated() async throws {
    let cache = FeedGeneratorInfoCache(now: { Self.sampleDate })
    let uncachedFeeds = (0..<26).map { index in feedURI("item-\(index)") }
    let failingList = listURI("missing")
    let succeedingList = listURI("working")
    let preparation = FeedLibraryMetadataLoader.prepare(
      libraryURIs: uncachedFeeds + [failingList, succeedingList],
      cache: cache
    )

    let loader = FeedLibraryMetadataLoader(
      cache: cache,
      fetchFeedBatch: { batch in
        if batch.count == 25 { throw NSError(domain: "TestNetwork", code: 500) }
        return try batch.map { uri in
          try self.makeGeneratorView(uri: uri.uriString(), displayName: "Recovered Feed", handle: "ok.bsky.social")
        }
      },
      fetchListDetails: { uri in
        if uri == failingList { throw ListError.listNotFound }
        return try self.makeListView(uri: uri, name: "Working List", handle: "ok.bsky.social")
      }
    )

    let fetched = await loader.loadRemaining(
      feedURIs: preparation.uncachedFeedURIs,
      listURIs: preparation.listURIs
    )
    #expect(fetched.names[uncachedFeeds[0]] == nil)
    #expect(fetched.names[uncachedFeeds[25]] == "Recovered Feed")
    #expect(fetched.creators[uncachedFeeds[25]] == "By @ok.bsky.social")
    #expect(fetched.names[failingList] == nil)
    #expect(fetched.names[succeedingList] == "Working List")
    #expect(fetched.creators[succeedingList] == "List by @ok.bsky.social")
  }
}

extension FeedLibraryMetadataLoaderTests {
  @Test("Account switch stops updating state and cancels remaining fetches")
  func accountSwitchPreventsStateMutation() async throws {
    let cache = FeedGeneratorInfoCache(now: { Self.sampleDate })
    let feedOne = feedURI("switched-feed")
    let listOne = listURI("switched-list")
    let preparation = FeedLibraryMetadataLoader.prepare(libraryURIs: [feedOne, listOne], cache: cache)

    var activeDID = "did:plc:account-a"
    let expectedDID = activeDID
    let releaseGate = MetadataReleaseGate()
    var startedCount = 0

    let loader = FeedLibraryMetadataLoader(
      cache: cache,
      fetchFeedBatch: { batch in
        startedCount += 1
        await releaseGate.wait()
        return try batch.map { uri in try self.makeGeneratorView(uri: uri.uriString(), displayName: "Stale Feed") }
      },
      fetchListDetails: { _ in
        startedCount += 1
        await releaseGate.wait()
        throw ListError.wrapping(CancellationError())
      }
    )

    var receivedUpdates: [FeedLibraryMetadata] = []
    let task = Task { @MainActor in
      await loader.loadRemaining(
        feedURIs: preparation.uncachedFeedURIs,
        listURIs: preparation.listURIs,
        shouldContinue: { !Task.isCancelled && activeDID == expectedDID },
        onUpdate: { update in receivedUpdates.append(update) }
      )
    }

    while startedCount < 2 { await Task.yield() }
    activeDID = "did:plc:account-b"
    releaseGate.release()

    let result = await task.value
    #expect(receivedUpdates.isEmpty)
    #expect(result == FeedLibraryMetadata())
    #expect(cache.generator(for: feedOne) == nil)
  }

  @Test("Task cancellation stops updates without overwriting state")
  func taskCancellationPreventsStateMutation() async throws {
    let cache = FeedGeneratorInfoCache(now: { Self.sampleDate })
    let feedOne = feedURI("cancelled-feed")
    let listOne = listURI("cancelled-list")
    let preparation = FeedLibraryMetadataLoader.prepare(libraryURIs: [feedOne, listOne], cache: cache)

    let releaseGate = MetadataReleaseGate()
    var startedCount = 0
    let loader = FeedLibraryMetadataLoader(
      cache: cache,
      fetchFeedBatch: { batch in
        startedCount += 1
        await releaseGate.wait()
        return try batch.map { uri in try self.makeGeneratorView(uri: uri.uriString(), displayName: "Cancelled Feed") }
      },
      fetchListDetails: { uri in
        startedCount += 1
        await releaseGate.wait()
        return try self.makeListView(uri: uri, name: "Cancelled List")
      }
    )

    var receivedUpdates: [FeedLibraryMetadata] = []
    let task = Task { @MainActor in
      await loader.loadRemaining(
        feedURIs: preparation.uncachedFeedURIs,
        listURIs: preparation.listURIs,
        onUpdate: { update in receivedUpdates.append(update) }
      )
    }

    while startedCount < 2 { await Task.yield() }
    task.cancel()
    releaseGate.release()

    let result = await task.value
    #expect(receivedUpdates.isEmpty)
    #expect(result == FeedLibraryMetadata())
    #expect(cache.generator(for: feedOne) == nil)
  }

  private func feedURI(_ key: String) -> String {
    "at://\(Self.creatorDID)/app.bsky.feed.generator/\(key)"
  }

  private func listURI(_ key: String) -> String {
    "at://\(Self.creatorDID)/app.bsky.graph.list/\(key)"
  }

  private func makeProfileView(handle: String) throws -> AppBskyActorDefs.ProfileView {
    AppBskyActorDefs.ProfileView(
      did: try DID(didString: Self.creatorDID),
      handle: try Handle(handleString: handle),
      displayName: nil, pronouns: nil, description: nil, avatar: nil, associated: nil,
      indexedAt: nil, createdAt: nil, viewer: nil, labels: nil, verification: nil,
      status: nil, debug: nil
    )
  }

  private func makeGeneratorView(
    uri: String,
    displayName: String,
    handle: String = "creator.example.com"
  ) throws -> AppBskyFeedDefs.GeneratorView {
    AppBskyFeedDefs.GeneratorView(
      uri: try ATProtocolURI(uriString: uri),
      cid: CIDString(try CID.parse(Self.sampleCID)),
      did: try DID(didString: "did:web:feeds.example.com"),
      creator: try makeProfileView(handle: handle),
      displayName: displayName,
      description: nil, descriptionFacets: nil, avatar: nil, likeCount: nil,
      acceptsInteractions: nil, labels: nil, viewer: nil, contentMode: nil,
      indexedAt: ATProtocolDate(date: Self.sampleDate)
    )
  }

  private func makeListView(
    uri: String,
    name: String,
    handle: String = "curator.example.com"
  ) throws -> AppBskyGraphDefs.ListView {
    AppBskyGraphDefs.ListView(
      uri: try ATProtocolURI(uriString: uri),
      cid: CIDString(try CID.parse(Self.sampleCID)),
      creator: try makeProfileView(handle: handle),
      name: name,
      purpose: .appbskygraphdefscuratelist,
      description: nil,
      listItemCount: nil,
      indexedAt: ATProtocolDate(date: Self.sampleDate)
    )
  }
}

@MainActor
private final class MetadataConcurrencyGate {
  private let expectedCount: Int
  private var arrivedCount = 0
  private(set) var maxConcurrentArrivals = 0
  private var continuations: [CheckedContinuation<Void, Never>] = []

  init(expectedCount: Int) {
    self.expectedCount = expectedCount
  }

  func arriveAndWait() async {
    arrivedCount += 1
    maxConcurrentArrivals = max(maxConcurrentArrivals, arrivedCount)
    if arrivedCount >= expectedCount {
      let pending = continuations
      continuations.removeAll()
      for continuation in pending { continuation.resume() }
      return
    }
    await withCheckedContinuation { continuation in continuations.append(continuation) }
  }
}

@MainActor
private final class MetadataReleaseGate {
  private var released = false
  private var continuations: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    if released { return }
    await withCheckedContinuation { continuation in continuations.append(continuation) }
  }

  func release() {
    released = true
    let pending = continuations
    continuations.removeAll()
    for continuation in pending { continuation.resume() }
  }
}
