import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Community topic preview invalidation", .serialized)
@MainActor
struct CommunityTopicMediaInvalidationTests {
  private typealias Fixture = TopicPreviewBatchTestFixture
  private let suite = "CommunityTopicMediaInvalidationTests.\(UUID().uuidString)"
  private let account = "did:plc:previewviewer"

  private func makeStore() throws -> TrendingTopicMediaStore {
    let defaults = try #require(UserDefaults(suiteName: suite))
    let disk = TrendingTopicsDiskCache(defaults: defaults)
    let store = TrendingTopicMediaStore(lists: TrendingTopicListCache(disk: disk))
    store.setActive(true)
    return store
  }

  private func topic(_ id: String, samples: [String], revision: String = "one") -> ClusterTrendItem {
    ClusterTrendItem(
      trendId: id, dedupKey: id, communityId: 7, communityLabel: "Space", label: id,
      evidenceFingerprint: revision, metrics: .init(authors6h: 3, posts6h: 7),
      samplePosts: samples.map { .init(post: Fixture.uri($0)) })
  }

  private func refresh(_ store: TrendingTopicMediaStore, _ topics: [ClusterTrendItem]) async throws {
    _ = try await store.fetchOrCoalesceClusterTrends(for: account, force: true) { topics }
  }

  private func imagePost(_ name: String) throws -> AppBskyFeedDefs.FeedViewPost {
    .init(post: try Fixture.imagePost(name), reply: nil, reason: nil, feedContext: nil, reqId: nil)
  }

  @Test("An empty sample refresh clears every labeler selection and keeps other topics")
  func emptySamples() async throws {
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let store = try makeStore()
    let original = topic("moon", samples: ["old", "old"])
    let other = topic("sun", samples: ["still-current"])
    let link = original.resolvedFeedURIString
    let keys = ["|" + link, "did:plc:labeler|" + link]
    let unaffected = ["|" + other.resolvedFeedURIString, "|https://bsky.app/search?q=sun"]
    let row = try imagePost("old")
    let token = TopicPreviewContextToken()
    try await refresh(store, [original, other])
    let revision = store.revision
    for key in keys + unaffected {
      await store.load(key: key) { [row] }
      let preview = store.preview(key: key, token: token) { .init() }
      #expect(preview.media.count == 1)
    }
    try await refresh(store, [original, other])
    #expect(store.revision == revision)
    #expect(store.sampleURIs(for: link) == [row.post.uri])
    try await refresh(store, [topic("moon", samples: []), other])
    store.registerClusterTrends([original])
    #expect(store.sampleURIs(for: link).isEmpty)
    for key in keys {
      #expect(!store.hasFreshEntry(for: key))
      #expect(store.cachedSelection(key: key, token: token) == nil)
      #expect(store.preview(key: key, context: .init()).media.isEmpty)
      #expect(!store.storePrehydratedEntry(key: key, posts: [row], quotedPosts: [], expectedRevision: revision))
    }
    for key in unaffected {
      #expect(store.cachedSelection(key: key, token: token)?.media.count == 1)
    }
  }

  @Test("Evidence changes, reordered samples and removal supersede old rows even when a view registers them again")
  func authoritativeLists() async throws {
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let store = try makeStore()
    let original = topic("moon", samples: ["first", "second"])
    let link = original.resolvedFeedURIString
    let key = "|" + link
    let row = try imagePost("first")
    store.registerClusterTrends([original])
    await store.load(key: key) { [row] }
    try await refresh(store, [topic("moon", samples: ["first", "second"], revision: "two")])
    #expect(!store.hasFreshEntry(for: key))
    await store.load(key: key) { [row] }
    let reordered = topic("moon", samples: ["second", "first"], revision: "two")
    try await refresh(store, [reordered])
    store.registerClusterTrends([original])
    #expect(store.sampleURIs(for: link) == reordered.resolvedSamplePostURIs)
    #expect(!store.hasFreshEntry(for: key))
    await store.load(key: key) { [row] }
    try await refresh(store, [])
    store.registerClusterTrends([reordered])
    #expect(store.sampleURIs(for: link).isEmpty)
    #expect(!store.hasFreshEntry(for: key))
  }

  @Test("A delayed direct response and a pending batch cannot repopulate a replaced topic")
  func inFlightReplacement() async throws {
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let store = try makeStore()
    let original = topic("moon", samples: ["old"])
    let key = "|" + original.resolvedFeedURIString
    let row = try imagePost("old")
    try await refresh(store, [original])
    let revision = store.revision
    var gate: CheckedContinuation<Void, Never>?
    let request = Task { @MainActor in
      await store.load(key: key) {
        await withCheckedContinuation { gate = $0 }
        return [row]
      }
    }
    try await Fixture.waitUntil { gate != nil }
    defer { gate?.resume() }
    let batch = UUID()
    store.registerPreviewBatch(id: batch, task: request, for: [key])
    try await refresh(store, [topic("moon", samples: ["new"])])
    #expect(!store.hasInFlightPreviewBatch(for: key))
    gate?.resume()
    gate = nil
    await request.value
    store.finishPreviewBatch(id: batch)
    #expect(!store.storePrehydratedEntry(key: key, posts: [row], quotedPosts: [], expectedRevision: revision))
    #expect(!store.hasFreshEntry(for: key))
    let latest = try imagePost("new")
    await store.load(key: key) { [latest] }
    #expect(store.entrySnapshot(for: key)?.posts.first?.post.uri == latest.post.uri)
  }

  @Test("Suspension, graph and labeler changes clear source URIs before an old card can register again")
  func invalidation() async throws {
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    let store = try makeStore()
    let original = topic("moon", samples: ["old"])
    let invalidations: [() -> Void] = [
      { store.invalidateForSuspension() },
      { store.invalidateForGraphChange() },
      { store.invalidate(labelers: "did:plc:other") }
    ]
    for invalidate in invalidations {
      try await refresh(store, [original])
      #expect(!store.sampleURIs(for: original.resolvedFeedURIString).isEmpty)
      invalidate()
      store.registerClusterTrends([original])
      #expect(store.sampleURIs(for: original.resolvedFeedURIString).isEmpty)
    }
  }
}
