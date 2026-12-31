import Foundation
import Petrel
import Testing

@testable import Catbird

#if os(iOS) && !targetEnvironment(macCatalyst)
  import UIKit
#endif

@MainActor
@Suite("Withdrawing unavailable community trends", .serialized)
struct TrendWithdrawalTests {
  private let suite = "TrendWithdrawalTests.\(UUID().uuidString)"
  private let viewer = "did:plc:withdrawalfixture"
  private let other = "did:plc:unaffectedfixture"

  private func topic(_ id: String) -> ClusterTrendItem {
    ClusterTrendItem(
      trendId: id, dedupKey: id, communityId: 7, communityLabel: "Space", label: id,
      evidenceFingerprint: id, metrics: .init(authors6h: 3, posts6h: 7),
      samplePosts: [.init(post: TopicPreviewBatchTestFixture.uri(id))])
  }

  @Test("Withdrawal removes its preview and disk row immediately and shares a single refresh")
  func refresh() async throws {
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var time = Date(timeIntervalSince1970: 1_760_000_000)
    let disk = TrendingTopicsDiskCache(defaults: defaults, now: { time })
    let lists = TrendingTopicListCache(disk: disk, now: { time })
    defer { lists.invalidate() }
    let store = TrendingTopicMediaStore(lists: lists)
    let missing = topic("moon")
    let kept = topic("sun")
    let next = topic("star")
    _ = try await lists.fetchOrCoalesceClusterTrends(for: viewer) { [missing, kept] }
    let original = try #require(store.cachedClusterTrends(for: viewer))
    #expect(!store.sampleURIs(for: missing.resolvedFeedURIString).isEmpty)
    var updates: [[String]] = []
    lists.addObserver(owner: store) { [weak store] account in
      updates.append(store?.cachedClusterTrends(for: account)?.trends.map(\.trendId) ?? [])
    }
    var calls = 0
    time.addTimeInterval(110)
    let refresh = lists.withdrawClusterTrend(missing.trendId, for: viewer, version: original.version) {
      calls += 1
      return [missing, next]
    }
    #expect(store.cachedClusterTrends(for: viewer)?.fetchedAt == original.fetchedAt)
    #expect(disk.loadClusterTrends(accountDID: viewer)?.trends == [kept])
    #expect(store.sampleURIs(for: missing.resolvedFeedURIString).isEmpty)
    #expect(store.sampleURIs(for: kept.resolvedFeedURIString) == kept.resolvedSamplePostURIs)
    let duplicate = lists.withdrawClusterTrend(missing.trendId, for: viewer, version: original.version) {
      calls += 1
      return []
    }
    #expect(duplicate == nil)
    await refresh?.value
    #expect(calls == 1)
    #expect(updates == [["sun"], ["star"]])
    #expect(disk.loadClusterTrends(accountDID: viewer)?.trends == [next])
    _ = try await lists.fetchOrCoalesceClusterTrends(for: viewer, force: true) { [missing] }
    #expect(store.cachedClusterTrends(for: viewer)?.trends == [missing])
  }

  @Test("A different viewer, replacement, suspension, unknown topic or invalidated request cannot refresh")
  func admission() async throws {
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let lists = TrendingTopicListCache(disk: TrendingTopicsDiskCache(defaults: defaults))
    let row = topic("moon")
    _ = try await lists.fetchOrCoalesceClusterTrends(for: viewer) { [row] }
    _ = try await lists.fetchOrCoalesceClusterTrends(for: other) { [row] }
    let old = try #require(lists.cachedClusterTrends(for: viewer))
    _ = try await lists.fetchOrCoalesceClusterTrends(for: viewer, force: true) { [row] }
    let current = try #require(lists.cachedClusterTrends(for: viewer))
    var calls = 0
    let fetch: @MainActor () async throws -> [ClusterTrendItem] = {
      calls += 1
      return [row]
    }
    #expect(lists.withdrawClusterTrend(row.trendId, for: other, version: current.version, fetch: fetch) == nil)
    #expect(lists.withdrawClusterTrend(row.trendId, for: viewer, version: old.version, fetch: fetch) == nil)
    #expect(lists.withdrawClusterTrend("unknown", for: viewer, version: current.version, fetch: fetch) == nil)
    lists.admitsRequests = { false }
    #expect(lists.withdrawClusterTrend(row.trendId, for: viewer, version: current.version, fetch: fetch) == nil)
    lists.admitsRequests = { true }
    #expect(lists.cachedClusterTrends(for: viewer) == current)
    let pending = lists.withdrawClusterTrend(row.trendId, for: viewer, version: current.version, fetch: fetch)
    #expect(lists.cachedClusterTrends(for: other)?.trends == [row])
    lists.invalidate()
    await pending?.value
    #expect(calls == 0)
    #expect(lists.cachedClusterTrends(for: viewer) == nil)
  }

  @Test("A failed recheck withdraws the stale collection and leaves Global alone")
  func offline() async throws {
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let lists = TrendingTopicListCache(disk: TrendingTopicsDiskCache(defaults: defaults))
    let missing = topic("moon")
    let kept = topic("sun")
    _ = try await lists.fetchOrCoalesceClusterTrends(for: viewer) { [missing, kept] }
    _ = try await lists.fetchOrCoalesceTrends(for: viewer) { [] }
    let global = try #require(lists.cachedTrends(for: viewer))
    let current = try #require(lists.cachedClusterTrends(for: viewer))
    let pending = lists.withdrawClusterTrend(missing.trendId, for: viewer, version: current.version) {
      throw URLError(.timedOut)
    }
    await pending?.value
    #expect(lists.cachedClusterTrends(for: viewer) == nil)
    #expect(lists.cachedTrends(for: viewer) == global)
  }

  #if os(iOS) && !targetEnvironment(macCatalyst)
    private struct NoAgePrompt: AgeRegulatoryChecking {
      func preflight() async -> PlatformAgeSignal { .none }
      func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
    }

    @Test("Only a typed missing feed prevents the in-flight list from restoring its row", arguments: [false, true])
    func reader(missing: Bool) async throws {
      let url = try #require(URL(string: "https://withdrawal.invalid"))
      let client = await ATProtoClient(baseURL: url)
      let app = AppState(userDID: viewer, client: client, regulatoryChecker: NoAgePrompt())
      defer {
        app.cleanup()
        TrendingTopicsDiskCache().removeClusterTrends(accountDID: viewer)
      }
      let row = topic("moon")
      let feed = FetchType.feed(try ATProtocolURI(uriString: row.resolvedFeedURIString))
      let manager = FeedManager(client: nil, fetchType: feed) { _, _, _ in
        if missing { throw ClusterTrendNotFoundError() }
        throw URLError(.badServerResponse)
      }
      let model = FeedModel(feedManager: manager, appState: app)
      let store = app.trendingTopicMediaStore
      let account = viewer
      _ = try await store.fetchOrCoalesceClusterTrends(for: account) { [row] }
      let expected = missing ? [] : [row]
      let refreshed = try await store.fetchOrCoalesceClusterTrends(for: account, force: true) {
        await model.loadFeedWithFiltering(fetch: feed, filterSettings: app.feedFilterSettings)
        #expect(store.cachedClusterTrends(for: account)?.trends == expected)
        return [row]
      }
      #expect(refreshed == expected)
      #expect(store.cachedClusterTrends(for: account)?.trends == expected)
    }
  #endif
}
