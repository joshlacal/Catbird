import Foundation
@testable import Petrel
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import Catbird

/// End-to-end cache synchronization between Home Feed's trending interstitial (`FeedStateManager`)
/// and Search (`RefinedSearchViewModel`) over their shared `TrendingTopicMediaStore`.
@Suite("Trending cache sync across Search and Home Feed", .serialized)
@MainActor
struct TrendingCacheSyncTests {
  private let accountA = "did:plc:trendsyncalice"
  private let accountB = "did:plc:trendsyncbob"

  @Test("Search adopts fresher trends after Home Feed force-refreshes, with zero redundant requests")
  func searchAdoptsFresherTrendsAfterFeedForceRefresh() async throws {
    let server = TrendingSyncStubProtocol.makeServer()
    defer { TrendingSyncStubProtocol.release(server) }
    let t1 = makeTrend("alpha-v1")
    let t2 = makeTrend("beta-v2")
    server.setTrends([t1])

    let fixture = try await makeFixture(did: accountA, server: server, showTopics: true, showVideos: false)
    defer { fixture.tearDown() }

    // 1. Search loads T1.
    await fixture.searchModel.fetchTrendingTopics(client: fixture.appState.client, displayScale: 3)
    #expect(fixture.searchModel.trendingTopics == [t1])
    #expect(server.trendsRequests == 1)

    // 2. Server updates to T2; Home Feed pulls to refresh (force: true).
    server.setTrends([t2])
    await fixture.feedManager.loadTrendingIfNeeded(requestID: fixture.requestID, displayScale: 3, force: true)
    #expect(fixture.feedManager.trendingContent(for: fixture.requestID).trends == [t2])
    #expect(server.trendsRequests == 2)

    // 3. Search fetches again (non-forced) — must show T2 with zero redundant network calls.
    await fixture.searchModel.fetchTrendingTopics(client: fixture.appState.client, displayScale: 3)
    #expect(fixture.searchModel.trendingTopics == [t2])
    #expect(server.trendsRequests == 2, "Search must reuse Feed's fresh T2 instead of refetching")
  }

  @Test("A Search ViewModel holding stale trends replaces them with fresh cached trends on fetchTrendingTopics")
  func staleSearchViewModelReplacesExistingTrendsFromFreshCache() async throws {
    let server = TrendingSyncStubProtocol.makeServer()
    defer { TrendingSyncStubProtocol.release(server) }
    let t1 = makeTrend("stale-v1")
    let t2 = makeTrend("fresh-v2")
    server.setTrends([t1])

    let fixture = try await makeFixture(did: accountA, server: server, showTopics: true, showVideos: false)
    defer { fixture.tearDown() }

    await fixture.searchModel.fetchTrendingTopics(client: fixture.appState.client, displayScale: 3)
    #expect(fixture.searchModel.trendingTopics == [t1])
    #expect(server.trendsRequests == 1)

    let secondSearch = RefinedSearchViewModel(appState: fixture.appState)
    #expect(secondSearch.trendingTopics == [t1])

    // Fresh T2 arrives in the shared cache without touching the stub server again for Search.
    _ = try await fixture.appState.trendingTopicMediaStore.fetchOrCoalesceTrends(for: accountA, force: true) { [t2] }
    await secondSearch.fetchTrendingTopics(client: fixture.appState.client, displayScale: 3)
    #expect(secondSearch.trendingTopics == [t2])
    #expect(server.trendsRequests == 1)
  }

  @Test("Home Feed adopts fresher trends and videos after Search force-refreshes, without reshuffling videos needlessly")
  func feedAdoptsFresherTrendsAfterSearchForceRefresh() async throws {
    let server = TrendingSyncStubProtocol.makeServer()
    defer { TrendingSyncStubProtocol.release(server) }
    let t1 = makeTrend("feed-initial")
    let t2 = makeTrend("search-refreshed")
    let v1 = try makeVideo("vid-v1")
    let v2 = try makeVideo("vid-v2")
    server.setTrends([t1])
    server.setVideos([v1])

    let fixture = try await makeFixture(did: accountA, server: server, showTopics: true, showVideos: true)
    defer { fixture.tearDown() }

    // 1. Home Feed loads T1 + V1.
    await fixture.feedManager.loadTrendingIfNeeded(requestID: fixture.requestID, displayScale: 3)
    #expect(fixture.feedManager.trendingContent(for: fixture.requestID).trends == [t1])
    #expect(fixture.feedManager.trendingContent(for: fixture.requestID).videos == [v1])
    #expect(server.trendsRequests == 1)
    #expect(server.videosRequests == 1)

    // 2. Search force-refreshes trends ONLY to T2.
    server.setTrends([t2])
    await fixture.searchModel.fetchTrendingTopics(client: fixture.appState.client, displayScale: 3, force: true)
    #expect(fixture.searchModel.trendingTopics == [t2])
    #expect(server.trendsRequests == 2)
    #expect(server.videosRequests == 1)

    // 3. Home Feed reappears within its 15-minute window: must adopt T2 immediately and preserve V1 with 0 network calls.
    await fixture.feedManager.loadTrendingIfNeeded(requestID: fixture.requestID, displayScale: 3)
    #expect(fixture.feedManager.trendingContent(for: fixture.requestID).trends == [t2])
    #expect(fixture.feedManager.trendingContent(for: fixture.requestID).videos == [v1],
      "Adopting fresher trends must not reshuffle or drop the existing trending videos")
    #expect(server.trendsRequests == 2, "Feed must adopt T2 from shared cache without a redundant trends request")
    #expect(server.videosRequests == 1, "Feed must not refetch thevids when only trends changed")

    // 4. Search force-refreshes videos to V2; Home Feed adopts V2 without a redundant videos request.
    server.setVideos([v2])
    await fixture.searchModel.fetchTrendingVideos(client: fixture.appState.client, force: true)
    #expect(fixture.searchModel.trendingVideos == [v2])
    #expect(server.videosRequests == 2)

    await fixture.feedManager.loadTrendingIfNeeded(requestID: fixture.requestID, displayScale: 3)
    #expect(fixture.feedManager.trendingContent(for: fixture.requestID).videos == [v2])
    #expect(server.videosRequests == 2, "Feed must adopt V2 from shared cache without a redundant videos request")

    server.setVideos([])
    await fixture.feedManager.loadTrendingIfNeeded(requestID: fixture.requestID, displayScale: 3, force: true)
    let emptyVideos = try #require(fixture.appState.trendingTopicMediaStore.cachedVideos(for: accountA))
    #expect(emptyVideos.videos.isEmpty)

    await fixture.feedManager.loadTrendingIfNeeded(requestID: fixture.requestID, displayScale: 3)
    #expect(fixture.feedManager.trendingContent(for: fixture.requestID).videos.isEmpty)
    await fixture.searchModel.fetchTrendingVideos(client: fixture.appState.client)
    #expect(fixture.searchModel.trendingVideos.isEmpty)
    #expect(server.videosRequests == 3)

    server.setTrends([])
    server.setVideos([v2])
    await fixture.feedManager.loadTrendingIfNeeded(requestID: fixture.requestID, displayScale: 3, force: true)
    let emptyTrends = try #require(fixture.appState.trendingTopicMediaStore.cachedTrends(for: accountA))
    #expect(emptyTrends.trends.isEmpty)

    await fixture.feedManager.loadTrendingIfNeeded(requestID: fixture.requestID, displayScale: 3)
    #expect(fixture.feedManager.trendingContent(for: fixture.requestID).trends.isEmpty)
    #expect(fixture.feedManager.trendingContent(for: fixture.requestID).videos == [v2])
    await fixture.searchModel.fetchTrendingTopics(client: fixture.appState.client, displayScale: 3)
    #expect(fixture.searchModel.trendingTopics.isEmpty)
    #expect(server.trendsRequests == 4)
  }

  @Test("Cold launch with disk-cached trends seeds both Search and Home Feed before network completes, then updates cleanly")
  func coldLaunchDiskCacheSeedsBothSearchAndFeed() async throws {
    let server = TrendingSyncStubProtocol.makeServer()
    defer { TrendingSyncStubProtocol.release(server) }
    let diskTrend = makeTrend("from-disk")
    let freshTrend = makeTrend("from-network")
    server.setTrends([freshTrend])
    server.holdTrendsRequests()

    // Seed disk cache as if written during a previous launch, then create a fresh AppState (new process launch).
    TrendingTopicsDiskCache.remove(accountDID: accountA)
    TrendingTopicsDiskCache().store([diskTrend], accountDID: accountA, savedAt: Date().addingTimeInterval(-60))

    let fixture = try await makeFixture(
      did: accountA, server: server, showTopics: true, showVideos: false, clearDiskOnStart: false
    )
    defer {
      server.releaseTrendsRequests()
      fixture.tearDown()
    }

    // Confirm disk entry is stale on cold launch (new TrendingTopicListCache).
    let initialCached = try #require(fixture.appState.trendingTopicMediaStore.cachedTrends(for: accountA))
    #expect(initialCached.trends == [diskTrend])
    #expect(!initialCached.isFresh)

    // Search paints disk-cached trends immediately on init.
    #expect(fixture.searchModel.trendingTopics == [diskTrend])
    #expect(fixture.searchModel.hasLoadedTrendingTopics)

    // Start both Home Feed and Search loads concurrently while the network gate is closed.
    let feedTask = Task { @MainActor in
      await fixture.feedManager.loadTrendingIfNeeded(requestID: fixture.requestID, displayScale: 3)
    }
    let searchTask = Task { @MainActor in
      await fixture.searchModel.fetchTrendingTopics(client: fixture.appState.client, displayScale: 3)
    }

    try await waitUntil { server.inFlightTrendsRequests == 1 }

    // While the background network refresh is still in flight, BOTH Feed and Search paint the disk seed!
    #expect(fixture.feedManager.trendingContent(for: fixture.requestID).trends == [diskTrend],
      "Home Feed must seed from disk-cached trends immediately before awaiting the network")
    #expect(fixture.searchModel.trendingTopics == [diskTrend],
      "Search must keep disk-cached trends painted while refreshing")

    // Release network response and verify both surfaces update cleanly from a single coalesced request.
    server.releaseTrendsRequests()
    await feedTask.value
    await searchTask.value

    #expect(server.trendsRequests == 1, "Concurrent cold-launch refreshes from Feed and Search must coalesce")
    #expect(fixture.feedManager.trendingContent(for: fixture.requestID).trends == [freshTrend])
    #expect(fixture.searchModel.trendingTopics == [freshTrend])
    #expect(fixture.appState.trendingTopicMediaStore.cachedTrends(for: accountA)?.isFresh == true)
  }

  @Test("Cold launch offline failure keeps disk-seeded trends on Home Feed and still retries on next appear")
  func coldLaunchOfflineFailureRetriesOnNextAppear() async throws {
    let server = TrendingSyncStubProtocol.makeServer()
    defer { TrendingSyncStubProtocol.release(server) }
    let diskTrend = makeTrend("disk-offline")
    let onlineTrend = makeTrend("online-recovered")
    server.setTrendsError(URLError(.notConnectedToInternet))

    TrendingTopicsDiskCache.remove(accountDID: accountA)
    TrendingTopicsDiskCache().store([diskTrend], accountDID: accountA, savedAt: Date().addingTimeInterval(-60))

    let fixture = try await makeFixture(
      did: accountA, server: server, showTopics: true, showVideos: false, clearDiskOnStart: false
    )
    defer { fixture.tearDown() }

    await fixture.feedManager.loadTrendingIfNeeded(requestID: fixture.requestID, displayScale: 3)
    #expect(server.trendsRequests == 1)
    #expect(fixture.feedManager.trendingContent(for: fixture.requestID).trends == [diskTrend])

    // Network comes back online: the very next appear must retry (not wait 15 minutes).
    server.setTrends([onlineTrend])
    await fixture.feedManager.loadTrendingIfNeeded(requestID: fixture.requestID, displayScale: 3)
    #expect(server.trendsRequests == 2)
    #expect(fixture.feedManager.trendingContent(for: fixture.requestID).trends == [onlineTrend])
  }

  @Test("Account isolation prevents cross-account trend leakage across Feed and Search")
  func accountIsolationPreventsCrossAccountLeakage() async throws {
    let serverA = TrendingSyncStubProtocol.makeServer()
    let serverB = TrendingSyncStubProtocol.makeServer()
    defer {
      TrendingSyncStubProtocol.release(serverA)
      TrendingSyncStubProtocol.release(serverB)
    }
    let trendA = makeTrend("alice-trend")
    let trendB = makeTrend("bob-trend")
    serverA.setTrends([trendA])
    serverB.setTrends([trendB])

    let fixtureA = try await makeFixture(did: accountA, server: serverA, showTopics: true, showVideos: false)
    let fixtureB = try await makeFixture(did: accountB, server: serverB, showTopics: true, showVideos: false)
    defer {
      fixtureA.tearDown()
      fixtureB.tearDown()
    }

    await fixtureA.feedManager.loadTrendingIfNeeded(requestID: fixtureA.requestID, displayScale: 3)
    await fixtureA.searchModel.fetchTrendingTopics(client: fixtureA.appState.client, displayScale: 3)
    #expect(fixtureA.feedManager.trendingContent(for: fixtureA.requestID).trends == [trendA])
    #expect(fixtureA.searchModel.trendingTopics == [trendA])
    #expect(serverA.trendsRequests == 1)

    // Account B sees zero of Account A's trends before loading, then loads only Account B's trends.
    #expect(fixtureB.searchModel.trendingTopics.isEmpty)
    #expect(fixtureB.feedManager.trendingContent(for: fixtureB.requestID).trends.isEmpty)
    #expect(fixtureB.appState.trendingTopicMediaStore.cachedTrends(for: accountB) == nil)

    await fixtureB.searchModel.fetchTrendingTopics(client: fixtureB.appState.client, displayScale: 3)
    await fixtureB.feedManager.loadTrendingIfNeeded(requestID: fixtureB.requestID, displayScale: 3)
    #expect(fixtureB.searchModel.trendingTopics == [trendB])
    #expect(fixtureB.feedManager.trendingContent(for: fixtureB.requestID).trends == [trendB])
    #expect(fixtureA.feedManager.trendingContent(for: fixtureA.requestID).trends == [trendA])
    #expect(fixtureA.searchModel.trendingTopics == [trendA])
  }

  @Test("Graph invalidation clears pre-mute trends and videos on both Feed and Search and reloads cleanly")
  func graphInvalidationClearsPreMuteTrendsAndVideos() async throws {
    let server = TrendingSyncStubProtocol.makeServer()
    defer { TrendingSyncStubProtocol.release(server) }
    let preMuteTrend = makeTrend("pre-mute-trend")
    let cleanTrend = makeTrend("post-mute-trend")
    let preMuteVideo = try makeVideo("pre-mute-video")
    server.setTrends([preMuteTrend])
    server.setVideos([preMuteVideo])

    let fixture = try await makeFixture(did: accountA, server: server, showTopics: true, showVideos: true)
    defer { fixture.tearDown() }

    await fixture.feedManager.loadTrendingIfNeeded(requestID: fixture.requestID, displayScale: 3)
    await fixture.searchModel.fetchTrendingTopics(client: fixture.appState.client, displayScale: 3)
    await fixture.searchModel.fetchTrendingVideos(client: fixture.appState.client)
    #expect(fixture.feedManager.trendingContent(for: fixture.requestID).trends == [preMuteTrend])
    #expect(fixture.searchModel.trendingTopics == [preMuteTrend])
    #expect(fixture.searchModel.trendingVideos == [preMuteVideo])
    #expect(server.trendsRequests == 1)

    // Graph invalidation (mute/block) drops memory + disk; even when only trends subsequently
    // refresh (server returns empty videos), Search must clear the pre-mute video list too.
    server.setTrends([cleanTrend])
    server.setVideos([])
    fixture.appState.trendingTopicMediaStore.invalidateForGraphChange()
    #expect(fixture.appState.trendingTopicMediaStore.cachedTrends(for: accountA) == nil)
    #expect(fixture.appState.trendingTopicMediaStore.cachedVideos(for: accountA) == nil)

    await fixture.feedManager.loadTrendingIfNeeded(requestID: fixture.requestID, displayScale: 3)
    #expect(fixture.feedManager.trendingContent(for: fixture.requestID).trends == [cleanTrend])
    #expect(fixture.feedManager.trendingContent(for: fixture.requestID).videos.isEmpty)
    #expect(server.trendsRequests == 2)

    await fixture.searchModel.fetchTrendingTopics(client: fixture.appState.client, displayScale: 3)
    #expect(fixture.searchModel.trendingTopics == [cleanTrend])
    #expect(fixture.searchModel.trendingVideos.isEmpty,
      "Hard graph invalidation must clear pre-mute trending videos on Search even when only trends refresh")
    #expect(server.trendsRequests == 2, "Search adopts post-invalidation clean trends without refetching")
  }

  @Test("Search resubscribes and reloads after an offscreen graph invalidation")
  func searchReloadsAfterResubscribing() async throws {
    let server = TrendingSyncStubProtocol.makeServer()
    defer { TrendingSyncStubProtocol.release(server) }
    let original = makeTrend("pre-invalidation")
    let updated = makeTrend("post-invalidation")
    server.setTrends([original])

    let fixture = try await makeFixture(did: accountA, server: server, showTopics: true, showVideos: false)
    defer { fixture.tearDown() }
    let search = fixture.searchModel
    let client = fixture.appState.client
    search.initialize(client: client, displayScale: 3)
    try await waitUntil { search.trendingTopics == [original] }

    fixture.appState.trendingTopicMediaStore.invalidateForGraphChange()
    server.setTrends([updated])
    search.subscribeToEvents(displayScale: 3)
    defer { search.unsubscribeFromEvents() }
    search.initialize(client: client, displayScale: 3)
    try await waitUntil { search.trendingTopics == [updated] }
    #expect(server.trendsRequests == 2)
  }

  // MARK: Helpers

  private struct Fixture {
    let did: String
    let appState: AppState
    let feedManager: FeedStateManager
    let searchModel: RefinedSearchViewModel
    let requestID: String
    let previousSettings: (Bool, Bool)

    @MainActor
    func tearDown() {
      feedManager.cleanup()
      appState.cancelTopicPreviewPrefetch(owner: .timeline)
      appState.cancelTopicPreviewPrefetch(owner: .search)
      appState.appSettings.showTrendingTopics = previousSettings.0
      appState.appSettings.showTrendingVideos = previousSettings.1
      appState.cleanup()
      TrendingTopicsDiskCache.remove(accountDID: did)
    }
  }

  private func makeFixture(
    did: String,
    server: TrendingSyncStubServer,
    showTopics: Bool,
    showVideos: Bool,
    clearDiskOnStart: Bool = true
  ) async throws -> Fixture {
    if clearDiskOnStart {
      TrendingTopicsDiskCache.remove(accountDID: did)
    }
    let client = try await ModerationStateNetworkHook.withProtocol(TrendingSyncStubProtocol.self) {
      await ATProtoClient(baseURL: server.baseURL)
    }
    let appState = AppState(userDID: did, client: client, regulatoryChecker: TrendingSyncAgeChecker())
    let previous = (appState.appSettings.showTrendingTopics, appState.appSettings.showTrendingVideos)
    appState.appSettings.showTrendingTopics = showTopics
    appState.appSettings.showTrendingVideos = showVideos
    let model = FeedModel(feedManager: FeedManager(client: nil, fetchType: .timeline), appState: appState)
    let feedManager = FeedStateManager(appState: appState, feedModel: model, feedType: .timeline)
    let searchModel = RefinedSearchViewModel(appState: appState)
    let requestID = "\(did)|timeline|\(showTopics)|\(showVideos)"
    return Fixture(
      did: did,
      appState: appState,
      feedManager: feedManager,
      searchModel: searchModel,
      requestID: requestID,
      previousSettings: previous
    )
  }

  private func makeTrend(_ topic: String) -> AppBskyUnspeccedDefs.TrendView {
    .init(
      topic: topic, displayName: topic.capitalized, description: nil,
      link: "/profile/trending.example.invalid/feed/\(topic)",
      startedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_761_000_000)),
      postCount: 1200, status: "hot", category: "science", actors: []
    )
  }

  private func makeVideo(_ id: String) throws -> AppBskyFeedDefs.FeedViewPost {
    let cid = CID.fromDAGCBOR(Data(id.utf8))
    let author = AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: "did:plc:trendsyncvideo"),
      handle: try Handle(handleString: "videos.sync.invalid"),
      displayName: "Sync Video Author", pronouns: nil, avatar: nil, associated: nil, viewer: nil,
      labels: nil, createdAt: nil, verification: nil, status: nil, debug: nil
    )
    let post = AppBskyFeedDefs.PostView(
      uri: try ATProtocolURI(uriString: "at://did:plc:trendsyncvideo/app.bsky.feed.post/\(id)"),
      cid: CIDString(cid), author: author,
      record: .record(AppBskyFeedPost(
        text: "Video \(id)",
        createdAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_761_000_000))
      )),
      embed: .appBskyEmbedVideoView(.init(
        cid: CIDString(cid),
        playlist: URI(uriString: "https://video.sync.invalid/\(id).m3u8"),
        thumbnail: nil, alt: "Alt \(id)", aspectRatio: .init(width: 9, height: 16)
      )),
      bookmarkCount: nil, replyCount: 0, repostCount: 0, likeCount: 0, quoteCount: nil,
      indexedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_761_000_100)), viewer: nil,
      labels: nil, threadgate: nil, debug: nil
    )
    return .init(post: post, reply: nil, reason: nil, feedContext: nil, reqId: nil)
  }

  private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<500 where !condition() {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(condition())
  }
}

private struct TrendingSyncAgeChecker: AgeRegulatoryChecking {
  func preflight() async -> PlatformAgeSignal {
    .init(requirement: .none, ageBand: nil, significantChangeConsentRequired: false)
  }

  #if canImport(UIKit)
  @MainActor
  func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
  #endif
}

/// Loopback XRPC stub serving `app.bsky.unspecced.getTrends` and `app.bsky.feed.getFeed` with
/// exact request counts and an optional async gate to inspect state while a fetch is in flight.
final class TrendingSyncStubServer: @unchecked Sendable {
  let port: Int
  private let lock = NSLock()
  private var _trendsRequests = 0
  private var _videosRequests = 0
  private var _inFlightTrendsRequests = 0
  private var trendsResponse: Result<Data, Error> = .success(Data(#"{"trends":[]}"#.utf8))
  private var videosResponse: Result<Data, Error> = .success(Data(#"{"feed":[]}"#.utf8))
  private var holdTrends = false
  private var trendsWaiters: [CheckedContinuation<Void, Never>] = []

  init(port: Int) { self.port = port }

  var baseURL: URL { URL(string: "https://127.0.0.1:\(port)")! }
  var trendsRequests: Int { lock.withLock { _trendsRequests } }
  var videosRequests: Int { lock.withLock { _videosRequests } }
  var inFlightTrendsRequests: Int { lock.withLock { _inFlightTrendsRequests } }

  func setTrends(_ trends: [AppBskyUnspeccedDefs.TrendView]) {
    let payload = try! JSONEncoder().encode(AppBskyUnspeccedGetTrends.Output(trends: trends))
    lock.withLock { trendsResponse = .success(payload) }
  }

  func setTrendsError(_ error: Error) {
    lock.withLock { trendsResponse = .failure(error) }
  }

  func setVideos(_ feed: [AppBskyFeedDefs.FeedViewPost]) {
    let payload = try! JSONEncoder().encode(AppBskyFeedGetFeed.Output(cursor: nil, feed: feed))
    lock.withLock { videosResponse = .success(payload) }
  }

  func holdTrendsRequests() {
    lock.withLock { holdTrends = true }
  }

  func releaseTrendsRequests() {
    let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
      holdTrends = false
      let current = trendsWaiters
      trendsWaiters.removeAll()
      return current
    }
    for waiter in waiters { waiter.resume() }
  }

  func respond(path: String) async -> Result<(Int, Data), Error> {
    switch path {
    case "/xrpc/app.bsky.unspecced.getTrends":
      let shouldWait: Bool = lock.withLock {
        _trendsRequests += 1
        _inFlightTrendsRequests += 1
        return holdTrends
      }
      if shouldWait {
        await withCheckedContinuation { continuation in
          let resumeImmediately: Bool = lock.withLock {
            if holdTrends {
              trendsWaiters.append(continuation)
              return false
            }
            return true
          }
          if resumeImmediately { continuation.resume() }
        }
      }
      return lock.withLock {
        _inFlightTrendsRequests -= 1
        return trendsResponse.map { (200, $0) }
      }
    case "/xrpc/app.bsky.feed.getFeed":
      return lock.withLock {
        _videosRequests += 1
        return videosResponse.map { (200, $0) }
      }
    default:
      return .success((404, Data(#"{"error":"NotFound"}"#.utf8)))
    }
  }
}

final class TrendingSyncStubProtocol: URLProtocol, @unchecked Sendable {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var servers: [Int: TrendingSyncStubServer] = [:]
  nonisolated(unsafe) private static var nextPort = 47_000

  private let taskLock = NSLock()
  private var loadingTask: Task<Void, Never>?

  static func makeServer() -> TrendingSyncStubServer {
    lock.withLock {
      nextPort += 1
      let server = TrendingSyncStubServer(port: nextPort)
      servers[nextPort] = server
      return server
    }
  }

  static func release(_ server: TrendingSyncStubServer) {
    server.releaseTrendsRequests()
    lock.withLock { _ = servers.removeValue(forKey: server.port) }
  }

  override class func canInit(with request: URLRequest) -> Bool {
    ["http", "https"].contains(request.url?.scheme?.lowercased() ?? "")
  }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, url.host == "127.0.0.1", let port = url.port,
          let server = Self.lock.withLock({ Self.servers[port] })
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
      return
    }
    let responseTask = Task { [weak self] in
      guard let self else { return }
      let result = await server.respond(path: url.path)
      guard !Task.isCancelled else { return }
      switch result {
      case .failure(let error):
        self.client?.urlProtocol(self, didFailWithError: error)
      case .success(let (status, body)):
        guard let response = HTTPURLResponse(
          url: url, statusCode: status, httpVersion: nil,
          headerFields: ["Content-Type": "application/json"]
        ) else {
          self.client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
          return
        }
        self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        self.client?.urlProtocol(self, didLoad: body)
        self.client?.urlProtocolDidFinishLoading(self)
      }
    }
    taskLock.withLock { loadingTask = responseTask }
  }

  override func stopLoading() {
    taskLock.withLock {
      loadingTask?.cancel()
      loadingTask = nil
    }
  }
}

extension TrendingCacheSyncTests {
  @Test("Empty or failed community updates reach Search and Home while Global is loading", arguments: [true, false])
  func withdrawCommunityRowsDuringGlobalRefresh(failing: Bool) async throws {
    let server = TrendingSyncStubProtocol.makeServer()
    defer { TrendingSyncStubProtocol.release(server) }
    let global = makeTrend("global")
    server.setTrends([global])
    server.holdTrendsRequests()
    let fixture = try await makeFixture(did: accountA, server: server, showTopics: true, showVideos: false)
    defer {
      server.releaseTrendsRequests()
      fixture.tearDown()
    }

    let lists = fixture.appState.trendingTopicMediaStore.lists
    let trend = makeClusterTrendFixture(id: "t1", dedupKey: "topic", displayName: "Nebula", communityLabel: "Stars")
    _ = try await lists.fetchOrCoalesceClusterTrends(for: accountA) { [trend] }
    let home = fixture.feedManager
    let task = Task { @MainActor in
      await home.loadTrendingIfNeeded(requestID: fixture.requestID, displayScale: 3)
    }
    try await waitUntil { server.inFlightTrendsRequests == 1 }
    #expect(home.trendingContent(for: fixture.requestID).clusterTrends == [trend])
    #expect(fixture.searchModel.clusterTrends == [trend])

    do {
      _ = try await lists.fetchOrCoalesceClusterTrends(for: accountA, force: true) {
        if failing { throw URLError(.notConnectedToInternet) }
        return []
      }
      #expect(!failing)
    } catch let error as URLError {
      #expect(failing && error.code == .notConnectedToInternet)
    }
    #expect(fixture.searchModel.clusterTrends.isEmpty)
    #expect(!fixture.searchModel.isClusterTrendsAvailable)
    #expect(home.trendingContent(for: fixture.requestID).clusterTrends.isEmpty)
    server.releaseTrendsRequests()
    await task.value
    #expect(home.trendingContent(for: fixture.requestID).clusterTrends.isEmpty)
    #expect(home.trendingContent(for: fixture.requestID).trends == [global])
    #expect(fixture.searchModel.trendingTopics == [global])
    #expect(server.trendsRequests == 1)
  }
}
