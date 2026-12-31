import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Trending topic list cache", .serialized)
@MainActor
struct TrendingTopicListCacheTests {
  private let accountA = "did:plc:trendcachealice"
  private let accountB = "did:plc:trendcachebob"

  @Test("A graph change removes every account's stored trends, in memory and on disk")
  func graphChangeClearsDisk() async throws {
    let env = try Environment()
    defer { env.tearDown() }
    let store = env.makeStore()
    _ = try await store.fetchOrCoalesceTrends(for: accountA) { [makeTrend("alpha")] }
    _ = try await store.fetchOrCoalesceTrends(for: accountB) { [makeTrend("beta")] }
    #expect(env.storedData(for: accountA) != nil)
    #expect(env.storedData(for: accountB) != nil)

    store.invalidateForGraphChange()

    #expect(env.storedData(for: accountA) == nil)
    #expect(env.storedData(for: accountB) == nil)
    #expect(store.cachedTrends(for: accountA) == nil)
    #expect(env.makeStore().cachedTrends(for: accountA) == nil, "A relaunch must not find pre-mute trends either")
  }

  @Test("A labeler change removes stored trends")
  func labelerChangeClearsDisk() async throws {
    let env = try Environment()
    defer { env.tearDown() }
    let store = env.makeStore()
    _ = try await store.fetchOrCoalesceTrends(for: accountA) { [makeTrend("alpha")] }

    store.invalidate(labelers: "did:plc:newlabeler")

    #expect(env.storedData(for: accountA) == nil)
    #expect(store.cachedTrends(for: accountA) == nil)
  }

  @Test("A request sent before a graph change answers its caller but is never cached")
  func inFlightResponseAfterInvalidationIsNotCached() async throws {
    let env = try Environment()
    defer { env.tearDown() }
    let store = env.makeStore()
    let gate = FetchGate()
    let pending = Task { @MainActor in
      try await store.fetchOrCoalesceTrends(for: accountA) {
        await gate.wait()
        return [makeTrend("pre-mute")]
      }
    }
    try await waitUntil { gate.calls == 1 }

    store.invalidateForGraphChange()
    gate.open()

    #expect(try await pending.value == [makeTrend("pre-mute")])
    #expect(store.cachedTrends(for: accountA) == nil)
    #expect(env.storedData(for: accountA) == nil)
  }

  @Test("Leaving the foreground keeps stored trends to paint, but refreshes them on next use")
  func suspensionKeepsDiskButRefreshes() async throws {
    let env = try Environment()
    defer { env.tearDown() }
    let store = env.makeStore()
    _ = try await store.fetchOrCoalesceTrends(for: accountA) { [makeTrend("alpha")] }
    env.clock.advance(60)

    store.invalidateForSuspension()

    let cached = try #require(store.cachedTrends(for: accountA))
    #expect(cached.trends == [makeTrend("alpha")])
    #expect(!cached.isFresh)
    var fetches = 0
    let refreshed = try await store.fetchOrCoalesceTrends(for: accountA) {
      fetches += 1
      return [makeTrend("refreshed")]
    }
    #expect(fetches == 1)
    #expect(refreshed == [makeTrend("refreshed")])
  }

  @Test("Trends read back in a new launch are shown as stale and refreshed")
  func newLaunchTreatsDiskAsStale() async throws {
    let env = try Environment()
    defer { env.tearDown() }
    let firstLaunch = env.makeStore()
    _ = try await firstLaunch.fetchOrCoalesceTrends(for: accountA) { [makeTrend("alpha")] }
    env.clock.advance(9 * 60)
    #expect(firstLaunch.cachedTrends(for: accountA)?.isFresh == true)
    env.clock.advance(2 * 60)
    #expect(firstLaunch.cachedTrends(for: accountA)?.isFresh == false, "Ten minutes is the fresh window")

    env.clock.advance(-10 * 60)
    let secondLaunch = env.makeStore()
    let cached = try #require(secondLaunch.cachedTrends(for: accountA))
    #expect(cached.trends == [makeTrend("alpha")])
    #expect(!cached.isFresh, "A stored list predates anything this launch knows about mutes, blocks and labels")
  }

  @Test("Concurrent loads for one account share a single request")
  func concurrentLoadsCoalesce() async throws {
    let env = try Environment()
    defer { env.tearDown() }
    let store = env.makeStore()
    let gate = FetchGate()
    let fetch: @MainActor () async throws -> [AppBskyUnspeccedDefs.TrendView] = {
      await gate.wait()
      return [self.makeTrend("shared")]
    }
    async let first = store.fetchOrCoalesceTrends(for: accountA, fetch: fetch)
    async let second = store.fetchOrCoalesceTrends(for: accountA, fetch: fetch)
    try await waitUntil { gate.calls == 1 }
    gate.open()

    #expect(try await first == [makeTrend("shared")])
    #expect(try await second == [makeTrend("shared")])
    #expect(gate.calls == 1)
  }

  @Test("Account B never reads account A's trends")
  func accountsAreIsolated() async throws {
    let env = try Environment()
    defer { env.tearDown() }
    let store = env.makeStore()
    _ = try await store.fetchOrCoalesceTrends(for: accountA) { [makeTrend("alpha")] }

    #expect(store.cachedTrends(for: accountB) == nil)
    #expect(env.makeStore().cachedTrends(for: accountB) == nil)
    var fetchedForB = 0
    let trendsForB = try await store.fetchOrCoalesceTrends(for: accountB) {
      fetchedForB += 1
      return [makeTrend("beta")]
    }
    #expect(fetchedForB == 1, "A's fresh list must not answer B")
    #expect(trendsForB == [makeTrend("beta")])

    // An entry copied under another account's key is rejected and removed.
    let storedForA = try #require(env.storedData(for: accountA))
    env.defaults.set(storedForA, forKey: TrendingTopicsDiskCache.key(for: "did:plc:trendcachecarol"))
    #expect(env.disk.load(accountDID: "did:plc:trendcachecarol") == nil)
    #expect(env.storedData(for: "did:plc:trendcachecarol") == nil)
  }

  @Test("Sign-out and account removal delete only that account's stored trends")
  func removalDeletesKey() async throws {
    let env = try Environment()
    defer { env.tearDown() }
    let store = env.makeStore()
    _ = try await store.fetchOrCoalesceTrends(for: accountA) { [makeTrend("alpha")] }
    _ = try await store.fetchOrCoalesceTrends(for: accountB) { [makeTrend("beta")] }

    TrendingTopicsDiskCache.remove(accountDID: accountA, defaults: env.defaults)

    #expect(env.storedData(for: accountA) == nil)
    #expect(env.storedData(for: accountB) != nil)
    #expect(env.makeStore().cachedTrends(for: accountA) == nil)
  }

  @Test("Empty global trends response clears only global disk cache while preserving cluster trends")
  func emptyGlobalTrendsPreservesClusterTrendsOnDisk() async throws {
    let env = try Environment()
    defer { env.tearDown() }
    let store = env.makeStore()
    let clusterTrend = makeClusterTrend("c101_swift")

    _ = try await store.fetchOrCoalesceTrends(for: accountA) { [makeTrend("alpha")] }
    _ = try await store.fetchOrCoalesceClusterTrends(for: accountA) { [clusterTrend] }
    #expect(env.storedData(for: accountA) != nil)
    #expect(env.storedClusterData(for: accountA) != nil)

    _ = try await store.fetchOrCoalesceTrends(for: accountA, force: true) { [] }

    #expect(env.storedData(for: accountA) == nil)
    #expect(env.disk.loadClusterTrends(accountDID: accountA)?.trends == [clusterTrend])
    #expect(env.makeStore().cachedTrends(for: accountA) == nil)
    #expect(env.makeStore().cachedClusterTrends(for: accountA) == nil)
  }

  @Test("Full account removal deletes both global and cluster trend keys for that account only")
  func fullAccountRemovalDeletesGlobalAndClusterKeys() async throws {
    let env = try Environment()
    defer { env.tearDown() }
    let store = env.makeStore()
    let clusterA = makeClusterTrend("c101_alice")
    let clusterB = makeClusterTrend("c102_bob")

    _ = try await store.fetchOrCoalesceTrends(for: accountA) { [makeTrend("alpha")] }
    _ = try await store.fetchOrCoalesceClusterTrends(for: accountA) { [clusterA] }
    _ = try await store.fetchOrCoalesceTrends(for: accountB) { [makeTrend("beta")] }
    _ = try await store.fetchOrCoalesceClusterTrends(for: accountB) { [clusterB] }

    TrendingTopicsDiskCache.remove(accountDID: accountA, defaults: env.defaults)

    #expect(env.storedData(for: accountA) == nil)
    #expect(env.storedClusterData(for: accountA) == nil)
    #expect(env.storedData(for: accountB) != nil)
    #expect(env.disk.loadClusterTrends(accountDID: accountB)?.trends == [clusterB])
    #expect(env.makeStore().cachedTrends(for: accountA) == nil)
    #expect(env.makeStore().cachedClusterTrends(for: accountA) == nil)
    #expect(env.makeStore().cachedClusterTrends(for: accountB) == nil)
  }

  @Test("Stored trends older than 24 hours, or dated in the future, are ignored and removed")
  func staleEntriesAreIgnored() throws {
    let env = try Environment()
    defer { env.tearDown() }
    let now = env.clock.now
    env.disk.store(
      [makeTrend("almost-a-day")], accountDID: accountA, savedAt: now.addingTimeInterval(-(24 * 60 * 60 - 60)))
    #expect(env.disk.load(accountDID: accountA)?.trends == [makeTrend("almost-a-day")])

    env.disk.store(
      [makeTrend("over-a-day")], accountDID: accountA, savedAt: now.addingTimeInterval(-(24 * 60 * 60 + 1)))
    #expect(env.disk.load(accountDID: accountA) == nil)
    #expect(env.storedData(for: accountA) == nil)
    #expect(env.makeStore().cachedTrends(for: accountA) == nil)

    env.disk.store([makeTrend("future")], accountDID: accountA, savedAt: now.addingTimeInterval(3600))
    #expect(env.disk.load(accountDID: accountA) == nil)
    #expect(env.storedData(for: accountA) == nil)
  }

  @Test("A kept list is a few KB of trend metadata; an oversized one stays in memory only")
  func payloadSize() async throws {
    let env = try Environment()
    defer { env.tearDown() }
    let trends = (0..<10).map { makeTrend("topic-\($0)", actorCount: 5) }
    env.disk.store(trends, accountDID: accountA, savedAt: env.clock.now)
    let data = try #require(env.storedData(for: accountA))
    #expect(data.count < 24 * 1024, "Ten trends with five actors each encoded to \(data.count) bytes")
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(Set(object.keys) == ["accountDID", "trends", "savedAt"])
    #expect(env.disk.load(accountDID: accountA)?.trends == trends)

    let store = env.makeStore()
    let oversized = [
      makeTrend("huge", description: String(repeating: "x", count: TrendingTopicsDiskCache.maxStoredBytes))
    ]
    _ = try await store.fetchOrCoalesceTrends(for: accountA, force: true) { oversized }
    #expect(env.storedData(for: accountA) == nil, "An oversized list replaces, never keeps, the older stored one")
    #expect(store.cachedTrends(for: accountA)?.trends == oversized)
  }

  @Test("While the account is suspended for a switch no request starts and nothing is stored")
  func suspendedAccountRequestsAndStoresNothing() async throws {
    let env = try Environment()
    defer { env.tearDown() }
    let store = env.makeStore()
    var admitted = false
    store.lists.admitsRequests = { admitted }
    var fetches = 0

    let trends = try await store.fetchOrCoalesceTrends(for: accountA, force: true) {
      fetches += 1
      return [makeTrend("other-account")]
    }
    let videos = try await store.fetchOrCoalesceVideos(for: accountA, force: true) {
      fetches += 1
      return []
    }
    #expect(fetches == 0, "Mid-switch the shared client may already carry the next account's credentials")
    #expect(trends.isEmpty)
    #expect(videos.isEmpty)
    #expect(store.cachedTrends(for: accountA) == nil)
    #expect(env.storedData(for: accountA) == nil)

    // A switch rolled back: the account resumes and its next load is sent and kept.
    admitted = true
    let resumed = try await store.fetchOrCoalesceTrends(for: accountA) {
      fetches += 1
      return [makeTrend("alpha")]
    }
    #expect(fetches == 1)
    #expect(resumed == [makeTrend("alpha")])
    #expect(store.cachedTrends(for: accountA)?.isFresh == true)
    #expect(env.storedData(for: accountA) != nil)
  }

  @Test("An answer that arrives while the account is suspended reaches its caller but is not stored")
  func answerDuringSuspensionIsNotStored() async throws {
    let env = try Environment()
    defer { env.tearDown() }
    let store = env.makeStore()
    var admitted = true
    store.lists.admitsRequests = { admitted }
    let gate = FetchGate()
    let pending = Task { @MainActor in
      try await store.fetchOrCoalesceTrends(for: accountA) {
        await gate.wait()
        return [makeTrend("mid-switch")]
      }
    }
    try await waitUntil { gate.calls == 1 }

    admitted = false
    gate.open()

    #expect(try await pending.value == [makeTrend("mid-switch")])
    #expect(store.cachedTrends(for: accountA) == nil)
    #expect(env.storedData(for: accountA) == nil)
  }

  @Test("A forced load skips a fresh list")
  func forceSkipsFreshList() async throws {
    let env = try Environment()
    defer { env.tearDown() }
    let store = env.makeStore()
    _ = try await store.fetchOrCoalesceTrends(for: accountA) { [makeTrend("alpha")] }
    env.clock.advance(60)
    #expect(store.cachedTrends(for: accountA)?.isFresh == true)

    var fetches = 0
    let cached = try await store.fetchOrCoalesceTrends(for: accountA) {
      fetches += 1
      return [makeTrend("unused")]
    }
    let forced = try await store.fetchOrCoalesceTrends(for: accountA, force: true) {
      fetches += 1
      return [makeTrend("refreshed")]
    }
    #expect(cached == [makeTrend("alpha")])
    #expect(forced == [makeTrend("refreshed")])
    #expect(fetches == 1)
    #expect(store.cachedTrends(for: accountA)?.trends == [makeTrend("refreshed")])
  }

  @Test("Cached trends and videos expose fetchedAt and strictly increasing version across updates")
  func cachedMetadataTracksFetchedAtAndMonotonicVersion() async throws {
    let env = try Environment()
    defer { env.tearDown() }
    let store = env.makeStore()

    let t0 = env.clock.now
    _ = try await store.fetchOrCoalesceTrends(for: accountA) { [makeTrend("first")] }
    let first = try #require(store.cachedTrends(for: accountA))
    #expect(first.fetchedAt == t0)
    #expect(first.isFresh)

    // Even with an unchanged clock, a forced refresh advances the monotonic version.
    _ = try await store.fetchOrCoalesceTrends(for: accountA, force: true) { [makeTrend("second")] }
    let second = try #require(store.cachedTrends(for: accountA))
    #expect(second.trends == [makeTrend("second")])
    #expect(second.fetchedAt == t0)
    #expect(second.version > first.version)

    env.clock.advance(45)
    let t1 = env.clock.now
    let videoA = try makeVideo("video-a")
    let videoB = try makeVideo("video-b")
    _ = try await store.fetchOrCoalesceVideos(for: accountA) { [videoA] }
    let firstVideos = try #require(store.cachedVideos(for: accountA))
    #expect(firstVideos.fetchedAt == t1)
    #expect(firstVideos.isFresh)

    _ = try await store.fetchOrCoalesceVideos(for: accountA, force: true) { [videoB] }
    let secondVideos = try #require(store.cachedVideos(for: accountA))
    #expect(secondVideos.videos == [videoB])
    #expect(secondVideos.version > firstVideos.version)
  }

  @Test("Observers fire for the updated account only and prune released owners")
  func observersNotifyPerAccountAndPruneReleasedOwners() async throws {
    let env = try Environment()
    defer { env.tearDown() }
    let store = env.makeStore()

    final class Owner {}
    let liveOwner = Owner()
    var temporaryOwner: Owner? = Owner()

    var liveEvents: [String] = []
    var tempEvents: [String] = []
    let liveID = store.lists.addObserver(owner: liveOwner) { did in liveEvents.append(did) }
    _ = store.lists.addObserver(owner: temporaryOwner!) { did in tempEvents.append(did) }

    _ = try await store.fetchOrCoalesceTrends(for: accountA) { [makeTrend("alpha")] }
    #expect(liveEvents == [accountA])
    #expect(tempEvents == [accountA])

    temporaryOwner = nil
    _ = try await store.fetchOrCoalesceTrends(for: accountB) { [makeTrend("beta")] }
    #expect(liveEvents == [accountA, accountB])
    #expect(tempEvents == [accountA], "Deallocated owners must be pruned instead of invoked")

    store.lists.removeObserver(liveID)
    _ = try await store.fetchOrCoalesceTrends(for: accountA, force: true) { [makeTrend("gamma")] }
    #expect(liveEvents == [accountA, accountB])
  }

  @Test("Soft invalidation bumps invalidationVersion only; hard invalidation bumps both")
  func invalidationVersionsDistinguishSuspensionAndGraphChanges() async throws {
    let env = try Environment()
    defer { env.tearDown() }
    let store = env.makeStore()
    let initialSoft = store.lists.invalidationVersion
    let initialHard = store.lists.hardInvalidationVersion

    store.invalidateForSuspension()
    #expect(store.lists.invalidationVersion == initialSoft + 1)
    #expect(store.lists.hardInvalidationVersion == initialHard)

    store.invalidateForGraphChange()
    #expect(store.lists.invalidationVersion == initialSoft + 2)
    #expect(store.lists.hardInvalidationVersion == initialHard + 1)
  }

  // MARK: Helpers

  private func makeVideo(_ id: String) throws -> AppBskyFeedDefs.FeedViewPost {
    let cid = CID.fromDAGCBOR(Data(id.utf8))
    let author = AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: "did:plc:trendvideoauthor"),
      handle: try Handle(handleString: "videos.example.invalid"),
      displayName: "Video Author", pronouns: nil, avatar: nil, associated: nil, viewer: nil,
      labels: nil, createdAt: nil, verification: nil, status: nil, debug: nil)
    let post = AppBskyFeedDefs.PostView(
      uri: try ATProtocolURI(uriString: "at://did:plc:trendvideoauthor/app.bsky.feed.post/\(id)"),
      cid: CIDString(cid), author: author,
      record: .record(
        AppBskyFeedPost(text: id, createdAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_761_000_000)))),
      embed: .appBskyEmbedVideoView(
        .init(
          cid: CIDString(cid), playlist: URI(uriString: "https://video.example.invalid/\(id).m3u8"),
          thumbnail: nil, alt: id, aspectRatio: .init(width: 9, height: 16))),
      bookmarkCount: nil, replyCount: 0, repostCount: 0, likeCount: 0, quoteCount: nil,
      indexedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_761_000_100)), viewer: nil,
      labels: nil, threadgate: nil, debug: nil)
    return .init(post: post, reply: nil, reason: nil, feedContext: nil, reqId: nil)
  }

  private func makeTrend(
    _ topic: String, actorCount: Int = 0, description: String? = nil
  ) -> AppBskyUnspeccedDefs.TrendView {
    let actors = (0..<actorCount).map { index in
      AppBskyActorDefs.ProfileViewBasic(
        did: try! DID(didString: "did:plc:trendactor\(index)"),
        handle: try! Handle(handleString: "actor\(index).example.invalid"),
        displayName: "Trend Actor \(index)", pronouns: nil,
        avatar: URI(
          uriString:
            "https://cdn.example.invalid/img/avatar/plain/did:plc:trendactor\(index)/bafkreiavatar\(index)@jpeg"),
        associated: nil, viewer: nil, labels: nil, createdAt: nil, verification: nil, status: nil, debug: nil)
    }
    return .init(
      topic: topic, displayName: topic.capitalized, description: description,
      link: "/profile/trending.example.invalid/feed/\(topic)",
      startedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_761_000_000)),
      postCount: 1200, status: "hot", category: "science", actors: actors)
  }

  private func makeClusterTrend(_ id: String) -> ClusterTrendItem {
    ClusterTrendItem(
      trendId: id,
      dedupKey: "tok:\(id)",
      communityId: 101,
      communityLabel: "Swift & Indie Apple",
      displayName: "Cluster \(id)",
      label: "Cluster \(id)",
      metrics: ClusterTrendMetrics(authors6h: 24, posts6h: 64, burstZ: 3.2, lift: 2.8)
    )
  }

  private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<500 where !condition() {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(condition())
  }
}

private final class TestClock {
  var now = Date(timeIntervalSince1970: 1_762_000_000)
  func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

/// Holds a fetch until the test opens it.
@MainActor
private final class FetchGate {
  private(set) var calls = 0
  private var continuation: CheckedContinuation<Void, Never>?

  func wait() async {
    calls += 1
    await withCheckedContinuation { continuation = $0 }
  }

  func open() {
    continuation?.resume()
    continuation = nil
  }
}

/// An isolated UserDefaults suite and clock shared by every store a test builds (one store per launch).
@MainActor
private struct Environment {
  let suiteName: String
  let defaults: UserDefaults
  let clock: TestClock
  let disk: TrendingTopicsDiskCache

  init() throws {
    let suiteName = "TrendingTopicListCacheTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    let clock = TestClock()
    self.suiteName = suiteName
    self.defaults = defaults
    self.clock = clock
    disk = TrendingTopicsDiskCache(defaults: defaults, now: { clock.now })
  }

  func makeStore() -> TrendingTopicMediaStore {
    let clock = clock
    return TrendingTopicMediaStore(lists: TrendingTopicListCache(disk: disk, now: { clock.now }))
  }

  func storedData(for accountDID: String) -> Data? {
    defaults.data(forKey: TrendingTopicsDiskCache.key(for: accountDID))
  }

  func storedClusterData(for accountDID: String) -> Data? {
    defaults.data(forKey: TrendingTopicsDiskCache.clusterKey(for: accountDID))
  }

  func tearDown() {
    defaults.removePersistentDomain(forName: suiteName)
  }
}

@Suite("Trending topic cache cleanup wiring")
struct TrendingTopicCacheCleanupWiringTests {
  @Test("Every sign-out, session-end, removal and deletion path deletes the account's stored trends")
  func removalPathsDeleteStoredTrends() throws {
    let manager = try sourceFile("Catbird/Core/State/AppStateManager.swift")
    for signature in [
      "func logout(isManual: Bool = true, erasingChats: Bool = false) async",
      "private func retireSessionEndedAccount(_ did: String) async",
      "func removeAccount(_ userDID: String, erasingChats: Bool = false) async throws"
    ] {
      let body = try #require(functionBody(signature, in: manager), "Missing \(signature)")
      #expect(body.contains("TrendingTopicsDiskCache.remove(accountDID:"), "\(signature) must delete stored trends")
    }
    let removal = try #require(
      functionBody("func removeAccount(_ userDID: String, erasingChats: Bool = false) async throws", in: manager)
    )
    let deleted = try #require(removal.range(of: "TrendingTopicsDiskCache.remove(accountDID: userDID)"))
    let evicted = try #require(removal.range(of: "authenticatedStates.removeValue(forKey: userDID)"))
    #expect(deleted.lowerBound < evicted.lowerBound, "Drop stored trends before evicting the account")
    // Chat teardown now handles failures internally. No early exit may bypass cache cleanup.
    let beforeDeletion = String(removal[..<deleted.lowerBound])
    #expect(
      beforeDeletion.range(of: #"\b(try\b(?![?!])|throw|return)\b"#, options: .regularExpression) == nil,
      "A failed account removal must still drop stored trends"
    )

    let deletion = try sourceFile("Catbird/Features/Settings/Models/AccountDeletionFlow.swift")
    let purge = try #require(
      functionBody("private static func purgeFilesystemData(forDID did: String) async", in: deletion))
    #expect(purge.contains("TrendingTopicsDiskCache.remove(accountDID: did)"))
  }

  @Test("Account suspension and retirement keep other accounts' stored trends")
  func suspensionDoesNotWipeDisk() throws {
    let appState = try sourceFile("Catbird/Core/State/AppState.swift")
    for signature in ["func suspendForAccountSwitch() async throws", "func cleanup()"] {
      let body = try #require(functionBody(signature, in: appState), "Missing \(signature)")
      #expect(body.contains("trendingTopicMediaStore.invalidateForSuspension()"))
      #expect(!body.contains("trendingTopicMediaStore.invalidateForGraphChange()"))
    }
  }

  private func sourceFile(_ relativePath: String) throws -> String {
    let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let repositoryRoot = testsDirectory.deletingLastPathComponent()
    return try String(contentsOf: repositoryRoot.appendingPathComponent(relativePath), encoding: .utf8)
  }

  private func functionBody(_ signature: String, in source: String) -> String? {
    guard let signatureRange = source.range(of: signature),
      let bodyStart = source[signatureRange.upperBound...].firstIndex(of: "{")
    else { return nil }
    var depth = 0
    var index = bodyStart
    while index < source.endIndex {
      switch source[index] {
      case "{": depth += 1
      case "}":
        depth -= 1
        if depth == 0 { return String(source[bodyStart...index]) }
      default: break
      }
      index = source.index(after: index)
    }
    return nil
  }
}
