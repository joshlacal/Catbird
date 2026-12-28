import Foundation
import Testing

@testable import Catbird

@MainActor
@Suite("Community trend freshness")
struct CommunityTrendFreshnessTests {
  private let viewer = "did:plc:trendfreshnessfixture"
  private let other = "did:plc:trendfreshnessother"

  private func trend(_ id: String) -> ClusterTrendItem {
    makeClusterTrendFixture(id: id, dedupKey: id, displayName: id, communityLabel: "Astronomy")
  }

  @Test("Only a current session result can become a card, even with identical disk and launch times")
  func diskAndExpiry() async throws {
    let suite = "blue.catbird.tests.trendfreshness.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var time = Date(timeIntervalSince1970: 1_760_000_000)
    let disk = TrendingTopicsDiskCache(defaults: defaults, now: { time })
    let original = trend("first")
    disk.storeClusterTrends([original], accountDID: viewer, savedAt: time)
    let lists = TrendingTopicListCache(disk: disk, now: { time })
    let store = TrendingTopicMediaStore(lists: lists)
    #expect(lists.cachedClusterTrends(for: viewer)?.isFresh == false)
    #expect(store.cachedClusterTrends(for: viewer) == nil)

    let next = trend("second")
    let result = try await lists.fetchOrCoalesceClusterTrends(for: viewer) { [next] }
    #expect(result == [next])
    #expect(store.cachedClusterTrends(for: viewer)?.trends == [next])
    #expect(store.cachedClusterTrends(for: other) == nil)
    time.addTimeInterval(TrendingTopicListCache.clusterFreshAge)
    #expect(store.cachedClusterTrends(for: viewer) == nil)
    let empty = try await lists.fetchOrCoalesceClusterTrends(for: viewer) { [] }
    #expect(empty.isEmpty)
    #expect(store.cachedClusterTrends(for: viewer)?.trends == [])
    #expect(disk.loadClusterTrends(accountDID: viewer) == nil)
    time.addTimeInterval(-1)
    #expect(store.cachedClusterTrends(for: viewer) == nil)
    lists.invalidate()
  }

  @Test("An old success or failure cannot replace or withdraw the new session", arguments: [true, false])
  func oldRequestFinishesAfterReopen(failing: Bool) async throws {
    let suite = "blue.catbird.tests.trendfreshness.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let lists = TrendingTopicListCache(disk: TrendingTopicsDiskCache(defaults: defaults))
    let earlier = trend("earlier")
    let later = trend("later")
    let account = viewer
    do {
      _ = try await lists.fetchOrCoalesceClusterTrends(for: account) {
        lists.invalidate()
        _ = try await lists.fetchOrCoalesceClusterTrends(for: account) { [later] }
        if failing { throw URLError(.timedOut) }
        return [earlier]
      }
      #expect(!failing)
    } catch let error as URLError {
      #expect(failing && error.code == .timedOut)
    }
    #expect(lists.cachedClusterTrends(for: viewer)?.trends == [later])
    #expect(lists.cachedClusterTrends(for: viewer)?.isFresh == true)
    lists.invalidate()
    #expect(lists.cachedClusterTrends(for: viewer)?.isFresh == false)
  }
}
