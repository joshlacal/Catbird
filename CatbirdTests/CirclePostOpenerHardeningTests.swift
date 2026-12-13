//
//  CirclePostOpenerHardeningTests.swift
//  CatbirdTests
//
//  Task 15 fix round 1: raw record bytes for the FFI, payload (not view)
//  memoization, negative caching, epoch-number bounds and cross-Circle memo
//  guards. Scripted crypto and fetches only.
//

// swiftlint:disable file_length
import CatbirdMLSCore
import Foundation
import Petrel
import PetrelCatbird
import Testing

@testable import Catbird

private func likeCount(_ item: CircleOpenedItem) -> Int? {
  item.feedViewPost?.post.likeCount
}

private func epochJSON(number: String, head: Data) -> String {
  "{\"current\":{\"epochNumber\":\(number),\"epochHead\":{\"$bytes\":\"\(head.base64EncodedString())\"}}}"
}

/// A test clock the resolver reads.
private final class TestClock: @unchecked Sendable {
  private let lock = NSLock()
  private var value = Date(timeIntervalSince1970: 1_800_000_000)
  var now: Date { lock.withLock { value } }
  func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
}

extension CirclePostOpenerTests {
  @Test("The live resolver path hands the FFI the exact getRecord value bytes")
  func liveResolverPassesRawRecordBytes() throws {
    let head = Data(repeating: 0x5A, count: 32).base64EncodedString()
    let raw = """
      {"$type":"blue.catbird.labyrinth.mailboxKeys", "current":{"epochNumber":3,\
      "epochHead":{"$bytes":"\(head)"},"futureField":1},"attestation":{"sig":{"$bytes":"AAEC"}},\
      "futureTop":"x"}
      """
    let body = Data(
      """
      {"uri":"at://did:plc:bob/blue.catbird.labyrinth.mailboxKeys/self",\
      "cid":"\(CID.fromDAGCBOR(Data("mk".utf8)).string)","value":\(raw)}
      """.utf8)

    let value = try RepoAuthorEpochResolver.recordValueJSON(statusCode: 200, body: body)

    #expect(value == raw)
    #expect(value?.components(separatedBy: "\"$type\"").count == 2)  // the top-level one only
    #expect(value?.contains("futureTop") == true)
    #expect(value?.contains("futureField") == true)
    // Positive control: the typed Petrel round trip this replaces did not preserve the bytes.
    let typed = try? JSONDecoder().decode(ComAtprotoRepoGetRecord.Output.self, from: body)
    if let reencoded = typed.flatMap({ try? JSONEncoder().encode($0.value) }) {
      #expect(String(decoding: reencoded, as: UTF8.self) != raw)
    }
    // A missing record is nil; a server error is transient (thrown, not "missing").
    #expect(try RepoAuthorEpochResolver.recordValueJSON(statusCode: 400, body: Data("{}".utf8)) == nil)
    #expect(throws: URLError.self) {
      _ = try RepoAuthorEpochResolver.recordValueJSON(statusCode: 502, body: Data())
    }
  }

  @Test("A second page naming the same unknown author head performs no repo reads")
  func unknownEpochHeadIsNegativeCached() async throws {
    let fetched = FetchLog()
    let resolver = RepoAuthorEpochResolver { _, rkey in
      await fetched.append(rkey)
      return rkey == "self" ? epochJSON(number: "0", head: Data(repeating: 0x01, count: 32)) : nil
    }
    let harness = OpenerHarness(resolver: resolver)
    try await harness.holdKeys([1])

    let first = await harness.opener.open(CircleOpenFixtures.encryptedItem(0), circle: CircleOpenFixtures.circle)
    guard case .unverifiable = first else {
      Issue.record("expected .unverifiable, got \(first)")
      return
    }
    let readsAfterFirstPage = await fetched.rkeys.count
    #expect(readsAfterFirstPage == 1)

    // Another post by the same author, same unknown head: zero getRecord calls.
    _ = await harness.opener.open(CircleOpenFixtures.encryptedItem(1), circle: CircleOpenFixtures.circle)
    #expect(await fetched.rkeys.count == readsAfterFirstPage)
    #expect(await harness.crypto.openCalls.isEmpty)
  }

  @Test("The negative cache expires after its TTL, and network errors are remembered only briefly")
  func negativeCacheTTLAndTransientErrors() async throws {
    let clock = TestClock()
    let fetched = FetchLog()
    let resolver = RepoAuthorEpochResolver(
      fetch: { _, rkey in
        await fetched.append(rkey)
        return nil
      }, now: { clock.now })
    let head = Data(repeating: 0x77, count: 32)
    for _ in 0..<2 {
      await #expect(throws: AuthorEpochResolverError.recordUnavailable) {
        _ = try await resolver.epochJSON(did: CircleOpenFixtures.author, epochHead: head)
      }
    }
    #expect(await fetched.rkeys.count == 1)
    clock.advance(RepoAuthorEpochResolver.negativeTTL + 1)
    _ = try? await resolver.epochJSON(did: CircleOpenFixtures.author, epochHead: head)
    #expect(await fetched.rkeys.count == 2)

    // A network failure is replayed for transientTTL (one dead author PDS
    // costs one wait per page, not one per post), then asked again.
    let transientFetches = FetchLog()
    let flaky = RepoAuthorEpochResolver(
      fetch: { _, rkey in
        await transientFetches.append(rkey)
        throw URLError(.cannotConnectToHost)
      }, now: { clock.now })
    for _ in 0..<3 { _ = try? await flaky.epochJSON(did: CircleOpenFixtures.author, epochHead: head) }
    #expect(await transientFetches.rkeys.count == 1)
    clock.advance(RepoAuthorEpochResolver.transientTTL + 1)
    _ = try? await flaky.epochJSON(did: CircleOpenFixtures.author, epochHead: head)
    #expect(await transientFetches.rkeys.count == 2)
  }

  @Test("A Circle pending a key this device has not been sent is refreshed once per interval, not once per load")
  func pendingKeyRefreshIsThrottled() async throws {
    let harness = OpenerHarness()
    try await harness.holdKeys([1])
    // Version 2 never arrives: every load sees the same pending post.
    let pending = CircleOpenRequest.feedItem(CircleOpenFixtures.encryptedItem(0, keyVersion: 2))

    _ = await harness.opener.openBatch([pending])
    let afterFirst = await harness.keyTransport.getKeysCalls
    #expect(afterFirst > 0)
    for _ in 0..<3 { _ = await harness.opener.openBatch([pending]) }
    #expect(await harness.keyTransport.getKeysCalls == afterFirst)
  }

  @Test("Epoch reads for many authors stay under the resolver-wide concurrency bound")
  func epochFetchConcurrencyIsBounded() async throws {
    let gauge = ConcurrencyGauge()
    let resolver = RepoAuthorEpochResolver(fetch: { _, _ in
      await gauge.enter()
      try await Task.sleep(for: .milliseconds(20))
      await gauge.leave()
      return nil
    })
    await withTaskGroup(of: Void.self) { group in
      for index in 0..<40 {
        group.addTask {
          guard let did = try? DID(didString: "did:web:author\(index).example.com") else { return }
          _ = try? await resolver.epochJSON(did: did, epochHead: Data(repeating: 0x42, count: 32))
        }
      }
    }
    #expect(await gauge.peak <= RepoAuthorEpochResolver.maxConcurrentFetches)
    #expect(await gauge.peak > 1)
  }

  @Test("A hung author PDS is abandoned after the fetch timeout")
  func hungFetchTimesOut() async throws {
    let resolver = RepoAuthorEpochResolver(
      fetch: { _, _ in
        try await Task.sleep(for: .seconds(600))
        return nil
      }, fetchTimeout: .milliseconds(50))
    let started = ContinuousClock.now
    await #expect(throws: URLError.self) {
      _ = try await resolver.epochJSON(did: CircleOpenFixtures.author, epochHead: Data(repeating: 0x42, count: 32))
    }
    #expect(ContinuousClock.now - started < .seconds(5))
  }

  @Test("A deterministic FFI failure is memoized for the same inputs")
  func ffiFailureIsMemoized() async throws {
    let harness = OpenerHarness()
    try await harness.holdKeys([1])
    await harness.crypto.setFailure(CircleCryptoError.notOpenable("scripted"))
    let item = CircleOpenFixtures.encryptedItem(0)

    _ = await harness.opener.open(item, circle: item.circle)
    let second = await harness.opener.open(item, circle: item.circle)

    guard case .unverifiable = second else {
      Issue.record("expected .unverifiable, got \(second)")
      return
    }
    #expect(await harness.crypto.openCalls.count == 1)
    #expect(await harness.epochs.calls == 1)
  }

  @Test("Hostile epoch numbers are unverifiable and never trap")
  func hostileEpochNumbersAreUnverifiable() async throws {
    let head = Data(repeating: 0x01, count: 32)
    for number in ["-9223372036854775808", "1e30", "-1", "2.5", "true", "\((1 << 40) + 1)", "99999999999999999999"] {
      #expect(RepoAuthorEpochResolver.parse(epochJSON(number: number, head: head)) == nil, "\(number)")
    }
    #expect(RepoAuthorEpochResolver.parse(epochJSON(number: "\(1 << 40)", head: head))?.number == 1 << 40)
    #expect(RepoAuthorEpochResolver.parse(epochJSON(number: "0", head: head))?.number == 0)

    for number in ["-9223372036854775808", "1e30"] {
      let resolver = RepoAuthorEpochResolver { _, rkey in
        rkey == "self" ? epochJSON(number: number, head: head) : nil
      }
      let harness = OpenerHarness(resolver: resolver)
      try await harness.holdKeys([1])
      let opened = await harness.opener.open(CircleOpenFixtures.encryptedItem(0), circle: CircleOpenFixtures.circle)
      guard case .unverifiable = opened else {
        Issue.record("expected .unverifiable for epochNumber \(number), got \(opened)")
        continue
      }
      #expect(await harness.crypto.openCalls.isEmpty)
    }
  }

  @Test("A memoized open re-synthesizes the view from the current envelope")
  func memoReflectsCurrentEnvelopeCounts() async throws {
    let harness = OpenerHarness()
    try await harness.holdKeys([1])

    let first = await harness.opener.open(CircleOpenFixtures.encryptedItem(0), circle: CircleOpenFixtures.circle)
    #expect(likeCount(first) == 3)

    let later = CircleOpenFixtures.encryptedItem(0, likeCount: 10)
    let second = await harness.opener.open(later, circle: CircleOpenFixtures.circle)

    #expect(likeCount(second) == 10)
    #expect(await harness.crypto.openCalls.count == 1)
  }

  @Test("An envelope opened in Circle A and presented under Circle B never yields the memoized post")
  func memoNeverCrossesCircles() async throws {
    let harness = OpenerHarness()
    try await harness.holdKeys([1])
    let item = CircleOpenFixtures.encryptedItem(0)
    guard case .post(_, let media) = await harness.opener.open(item, circle: CircleOpenFixtures.circle),
      let cid = media.first?.cid
    else {
      Issue.record("expected the post to open in Circle A")
      return
    }

    let otherSpace = try SpaceRef(uriString: "at:space/did:plc:mallory/blue.catbird.circle.encrypted/3evil")
    let circleB = BlueCatbirdCircleDefs.CircleSummary(
      uri: otherSpace, circleId: try TID(tidString: "3l7othercircl"), name: "B",
      owner: try DID(didString: "did:plc:mallory"), memberCount: 2, muted: nil, latestKeyVersion: 1
    )
    let underB = await harness.opener.open(item, circle: circleB)
    guard case .unverifiable = underB else {
      Issue.record("expected .unverifiable under Circle B, got \(underB)")
      return
    }

    // Even a Circle reusing A's circleId in another Space misses the memo.
    let impostor = BlueCatbirdCircleDefs.CircleSummary(
      uri: otherSpace, circleId: CircleOpenFixtures.circle.circleId, name: "Impostor",
      owner: try DID(didString: "did:plc:mallory"), memberCount: 2, muted: nil, latestKeyVersion: 1
    )
    let underImpostor = await harness.opener.open(item, circle: impostor)
    #expect(underImpostor.feedViewPost == nil)

    #expect(
      await harness.mediaLoader.registeredKey(
        accountDID: CircleOpenFixtures.accountDID, space: otherSpace, authorDID: CircleOpenFixtures.author, cid: cid
      ) == nil)
    #expect(await harness.crypto.openCalls.count == 1)
  }

  @Test("getRecordURL preserves PDS base paths and clears fragments")
  func getRecordURLPreservesBasePathAndClearsFragment() throws {
    let base = try #require(URL(string: "https://pds.example.com/nested/base/#fragment"))
    let built = try #require(
      RepoAuthorEpochResolver.getRecordURL(
        pdsURL: base,
        did: CircleOpenFixtures.author.didString(),
        collection: RepoAuthorEpochResolver.collection,
        rkey: "000000000003"
      ))
    let components = try #require(URLComponents(url: built, resolvingAgainstBaseURL: false))
    #expect(components.scheme == "https")
    #expect(components.host == "pds.example.com")
    #expect(components.path == "/nested/base/xrpc/com.atproto.repo.getRecord")
    #expect(components.fragment == nil)
    #expect(
      components.queryItems == [
        URLQueryItem(name: "repo", value: CircleOpenFixtures.author.didString()),
        URLQueryItem(name: "collection", value: RepoAuthorEpochResolver.collection),
        URLQueryItem(name: "rkey", value: "000000000003")
      ])

    let root = try #require(URL(string: "https://pds.example.com/"))
    let rootBuilt = try #require(
      RepoAuthorEpochResolver.getRecordURL(
        pdsURL: root,
        did: CircleOpenFixtures.author.didString(),
        rkey: "self"
      ))
    #expect(URLComponents(url: rootBuilt, resolvingAgainstBaseURL: false)?.path == "/xrpc/com.atproto.repo.getRecord")
  }

  @Test("Live epoch resolver rejects loopback and non-HTTPS PDS URLs without connecting")
  func liveResolverRejectsLoopbackAndNonHTTPSWithoutConnecting() async throws {
    let head = Data(repeating: 0x5A, count: 32)
    let fetcher = makeEpochStubFetcher()

    for rawURL in ["http://127.0.0.1", "https://localhost:8443", "http://[::1]"] {
      EpochFetchStubProtocol.reset()
      let pdsURL = try #require(URL(string: rawURL))
      let resolver = RepoAuthorEpochResolver.live(resolvePDS: { _ in pdsURL }, fetcher: fetcher)
      await #expect(throws: AuthorEpochResolverError.unsafePDSURL) {
        _ = try await resolver.epochJSON(did: CircleOpenFixtures.author, epochHead: head)
      }
      #expect(EpochFetchStubProtocol.totalRequestCount() == 0, "must not connect to \(rawURL)")
    }
  }

  @Test("Live epoch resolver rejects DNS answers resolving to loopback without connecting")
  func liveResolverRejectsDNSResolvingToLoopbackWithoutConnecting() async throws {
    let head = Data(repeating: 0x5A, count: 32)
    let fetcher = makeEpochStubFetcher()
    let loopbackV4 = try #require(WebFetchURLPolicy.IPv4Address("127.0.0.1"))
    let loopbackV6 = try #require(WebFetchURLPolicy.IPv6Address("::1"))

    for (host, address): (String, WebFetchURLPolicy.ResolvedAddress) in [
      ("rebind-v4.example.com", .v4(loopbackV4)),
      ("rebind-v6.example.com", .v6(loopbackV6))
    ] {
      EpochFetchStubProtocol.reset()
      EpochFetchStubProtocol.install(
        host: host,
        route: .response(statusCode: 200, body: Data("{\"value\":{}}".utf8)),
        resolvesTo: [address]
      )
      let pdsURL = try #require(URL(string: "https://\(host)"))
      let resolver = RepoAuthorEpochResolver.live(resolvePDS: { _ in pdsURL }, fetcher: fetcher)
      await #expect(throws: AuthorEpochResolverError.unsafePDSURL) {
        _ = try await resolver.epochJSON(did: CircleOpenFixtures.author, epochHead: head)
      }
      #expect(EpochFetchStubProtocol.requests(host: host).isEmpty)
      #expect(EpochFetchStubProtocol.totalRequestCount() == 0)
    }
  }

  @Test("Live epoch resolver blocks 302 redirects to loopback without contacting the target")
  func liveResolverRejectsRedirectToLoopbackWithoutContactingTarget() async throws {
    EpochFetchStubProtocol.reset()
    let host = "redirect.example.com"
    EpochFetchStubProtocol.install(
      host: host,
      route: .redirect(to: "http://127.0.0.1:8080/xrpc/com.atproto.repo.getRecord")
    )
    let pdsURL = try #require(URL(string: "https://\(host)"))
    let resolver = RepoAuthorEpochResolver.live(resolvePDS: { _ in pdsURL }, fetcher: makeEpochStubFetcher())

    await #expect(throws: AuthorEpochResolverError.malformedRecord) {
      _ = try await resolver.epochJSON(did: CircleOpenFixtures.author, epochHead: Data(repeating: 0x5A, count: 32))
    }
    #expect(EpochFetchStubProtocol.requests(host: host).count == 1)
    #expect(EpochFetchStubProtocol.requests(host: "127.0.0.1").isEmpty)
    #expect(EpochFetchStubProtocol.totalRequestCount() == 1)
  }

  @Test("Live epoch resolver maps HTTP 400 and 404 to nil")
  func liveResolverMapsHTTP400And404ToNil() async throws {
    let fetcher = makeEpochStubFetcher()

    for statusCode in [400, 404] {
      EpochFetchStubProtocol.reset()
      let host = "missing-\(statusCode).example.com"
      EpochFetchStubProtocol.install(
        host: host,
        route: .response(statusCode: statusCode, body: Data("{\"error\":\"RecordNotFound\"}".utf8))
      )
      let pdsURL = try #require(URL(string: "https://\(host)"))
      let record = try await RepoAuthorEpochResolver.fetchRecord(
        pdsURL: pdsURL,
        did: CircleOpenFixtures.author.didString(),
        rkey: "self",
        fetcher: fetcher
      )
      #expect(record == nil)

      let resolver = RepoAuthorEpochResolver.live(resolvePDS: { _ in pdsURL }, fetcher: fetcher)
      await #expect(throws: AuthorEpochResolverError.recordUnavailable) {
        _ = try await resolver.epochJSON(did: CircleOpenFixtures.author, epochHead: Data(repeating: 0x5A, count: 32))
      }
    }
  }

  @Test("Live epoch resolver preserves raw value bytes on HTTP 200 and preserves PDS base path")
  func liveResolverPreservesRaw200ValueBytesAndBasePath() async throws {
    EpochFetchStubProtocol.reset()
    let head = Data(repeating: 0x5A, count: 32)
    let raw = """
      {"$type":"blue.catbird.labyrinth.mailboxKeys", "current":{"epochNumber":3,\
      "epochHead":{"$bytes":"\(head.base64EncodedString())"},"futureField":1},"futureTop":"x"}
      """
    let body = Data(
      """
      {"uri":"at://did:plc:bob/blue.catbird.labyrinth.mailboxKeys/self",\
      "cid":"\(CID.fromDAGCBOR(Data("mk".utf8)).string)","value":\(raw)}
      """.utf8)
    let host = "ok-pds.example.com"
    EpochFetchStubProtocol.install(host: host, route: .response(statusCode: 200, body: body))
    let pdsURL = try #require(URL(string: "https://\(host)/pds/#ignored"))
    let resolver = RepoAuthorEpochResolver.live(resolvePDS: { _ in pdsURL }, fetcher: makeEpochStubFetcher())

    let fetched = try await resolver.epochJSON(did: CircleOpenFixtures.author, epochHead: head)
    #expect(fetched == raw)
    let requested = try #require(EpochFetchStubProtocol.requests(host: host).first)
    let components = try #require(URLComponents(url: requested, resolvingAgainstBaseURL: false))
    #expect(components.path == "/pds/xrpc/com.atproto.repo.getRecord")
    #expect(components.fragment == nil)
  }

  @Test("Live epoch resolver maps oversized responses to malformedRecord")
  func liveResolverRejectsOversizedResponse() async throws {
    EpochFetchStubProtocol.reset()
    let host = "huge.example.com"
    let oversized = Data(repeating: 0x20, count: 1_048_577)
    EpochFetchStubProtocol.install(host: host, route: .response(statusCode: 200, body: oversized))
    let pdsURL = try #require(URL(string: "https://\(host)"))
    let resolver = RepoAuthorEpochResolver.live(resolvePDS: { _ in pdsURL }, fetcher: makeEpochStubFetcher())

    await #expect(throws: AuthorEpochResolverError.malformedRecord) {
      _ = try await resolver.epochJSON(did: CircleOpenFixtures.author, epochHead: Data(repeating: 0x5A, count: 32))
    }
  }

  @Test("Live epoch resolver treats unresolvableHost as transient")
  func liveResolverTreatsUnresolvableHostAsTransient() async throws {
    EpochFetchStubProtocol.reset()
    let clock = TestClock()
    let head = Data(repeating: 0x5A, count: 32)
    let offlineHost = "offline.example.com"
    EpochFetchStubProtocol.install(
      host: offlineHost,
      route: .response(statusCode: 200, body: Data()),
      resolvesTo: nil
    )
    let offlineURL = try #require(URL(string: "https://\(offlineHost)"))
    let lookups = ResolveCounter()
    let resolver = RepoAuthorEpochResolver.live(
      resolvePDS: { _ in
        await lookups.increment()
        return offlineURL
      },
      fetcher: makeEpochStubFetcher(),
      now: { clock.now }
    )
    let harness = OpenerHarness(resolver: resolver)
    try await harness.holdKeys([1])

    let opened = await harness.opener.open(CircleOpenFixtures.encryptedItem(0), circle: CircleOpenFixtures.circle)
    guard case .retryLater = opened else {
      Issue.record("expected .retryLater for unresolvableHost, got \(opened)")
      return
    }
    #expect(await lookups.count == 1)

    await #expect(throws: URLError.self) {
      _ = try await resolver.epochJSON(did: CircleOpenFixtures.author, epochHead: head)
    }
    #expect(await lookups.count == 1)

    clock.advance(RepoAuthorEpochResolver.transientTTL + 1)
    await #expect(throws: URLError.self) {
      _ = try await resolver.epochJSON(did: CircleOpenFixtures.author, epochHead: head)
    }
    #expect(await lookups.count == 2)
  }

  @Test("Live epoch resolver negative-caches unsafePDSURL for negativeTTL")
  func liveResolverNegativeCachesUnsafePDSURL() async throws {
    EpochFetchStubProtocol.reset()
    let clock = TestClock()
    let head = Data(repeating: 0x5A, count: 32)
    let unsafeURL = try #require(URL(string: "http://127.0.0.1"))
    let lookups = ResolveCounter()
    let resolver = RepoAuthorEpochResolver.live(
      resolvePDS: { _ in
        await lookups.increment()
        return unsafeURL
      },
      fetcher: makeEpochStubFetcher(),
      now: { clock.now }
    )
    let harness = OpenerHarness(resolver: resolver)
    try await harness.holdKeys([1])

    let opened = await harness.opener.open(CircleOpenFixtures.encryptedItem(0), circle: CircleOpenFixtures.circle)
    guard case .unverifiable = opened else {
      Issue.record("expected .unverifiable for unsafePDSURL, got \(opened)")
      return
    }
    #expect(await lookups.count == 1)

    clock.advance(RepoAuthorEpochResolver.transientTTL + 1)
    await #expect(throws: AuthorEpochResolverError.unsafePDSURL) {
      _ = try await resolver.epochJSON(did: CircleOpenFixtures.author, epochHead: head)
    }
    #expect(await lookups.count == 1)

    clock.advance(RepoAuthorEpochResolver.negativeTTL + 1)
    await #expect(throws: AuthorEpochResolverError.unsafePDSURL) {
      _ = try await resolver.epochJSON(did: CircleOpenFixtures.author, epochHead: head)
    }
    #expect(await lookups.count == 2)
    #expect(EpochFetchStubProtocol.totalRequestCount() == 0)
  }
}

extension CircleFeedModelTests {
  @Test("Without an opener yet, encrypted items stay unopened (Opening…), not unverifiable")
  func feedModelWithoutOpenerLeavesItemsOpening() async throws {
    let item = CircleOpenFixtures.encryptedItem(0)
    let model = CircleFeedModel(
      service: CircleService(transport: MockCircleTransport(feedItems: [item])),
      space: CircleOpenFixtures.spaceURI,
      accountDID: CircleOpenFixtures.accountDID,
      cache: CircleFeedCache(),
      openerProvider: { nil }
    )

    try await model.load()

    #expect(model.items.count == 1)
    #expect(model.opened[CircleOpenFixtures.postURI(0)] == nil)
  }

  @Test("Reloading a page shows the envelope's current counts for an already-opened post")
  func feedModelReloadPicksUpNewCounts() async throws {
    let harness = OpenerHarness()
    try await harness.holdKeys([1])
    let transport = MockCircleTransport(feedItems: [CircleOpenFixtures.encryptedItem(0)])
    let opener = harness.opener
    let model = CircleFeedModel(
      service: CircleService(transport: transport),
      space: CircleOpenFixtures.spaceURI,
      accountDID: CircleOpenFixtures.accountDID,
      cache: harness.cache,
      openerProvider: { opener }
    )
    try await model.load()
    #expect(model.opened[CircleOpenFixtures.postURI(0)].flatMap(likeCount) == 3)

    await transport.setFeedItems([CircleOpenFixtures.encryptedItem(0, likeCount: 11)], cursor: nil)
    try await model.load()

    #expect(model.opened[CircleOpenFixtures.postURI(0)].flatMap(likeCount) == 11)
    #expect(await harness.crypto.openCalls.count == 1)
  }
}

private actor ConcurrencyGauge {
  private var current = 0
  private(set) var peak = 0
  func enter() {
    current += 1
    peak = max(peak, current)
  }
  func leave() { current -= 1 }
}

private actor ResolveCounter {
  private(set) var count = 0
  func increment() { count += 1 }
}

private func makeEpochStubFetcher(peer: String = "93.184.216.34") -> HardenedURLFetcher {
  HardenedURLFetcher(
    protocolClasses: [EpochFetchStubProtocol.self],
    resolver: { host in try EpochFetchStubProtocol.resolvedAddresses(for: host) },
    peerObserver: { _ in [HardenedFetchPeer(isProxyConnection: false, remoteAddress: peer)] },
    metricsTimeout: 0.5
  )
}

private final class EpochFetchStubProtocol: URLProtocol, @unchecked Sendable {
  enum Route: Sendable {
    case response(statusCode: Int, body: Data, contentType: String = "application/json")
    case redirect(to: String)
  }

  private struct Entry {
    var route: Route
    var resolvesTo: [WebFetchURLPolicy.ResolvedAddress]?
    var requests: [URL] = []
  }

  private static let lock = NSLock()
  nonisolated(unsafe) private static var entries: [String: Entry] = [:]

  static func reset() {
    lock.withLock { entries.removeAll() }
  }

  static func install(
    host: String,
    route: Route,
    resolvesTo: [WebFetchURLPolicy.ResolvedAddress]? = [.v4(WebFetchURLPolicy.IPv4Address(bytes: [93, 184, 216, 34]))]
  ) {
    lock.withLock { entries[host.lowercased()] = Entry(route: route, resolvesTo: resolvesTo) }
  }

  static func resolvedAddresses(for host: String) throws -> [WebFetchURLPolicy.ResolvedAddress] {
    let configured = lock.withLock { entries[host.lowercased()]?.resolvesTo }
    guard let addresses = configured else {
      throw WebFetchURLPolicy.Rejection.unresolvableHost
    }
    return addresses
  }

  static func requests(host: String) -> [URL] {
    lock.withLock { entries[host.lowercased()]?.requests ?? [] }
  }

  static func totalRequestCount() -> Int {
    lock.withLock { entries.values.reduce(0) { $0 + $1.requests.count } }
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, let host = url.host?.lowercased() else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    let route = Self.recordAndLookup(host: host, url: url)
    switch route {
    case .redirect(let target)?:
      guard let targetURL = URL(string: target),
        let response = HTTPURLResponse(
          url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target]
        )
      else {
        client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
        return
      }
      var next = URLRequest(url: targetURL)
      next.httpMethod = "GET"
      client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
    case .response(let statusCode, let body, let contentType)?:
      guard let response = HTTPURLResponse(
        url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": contentType]
      )
      else {
        client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
        return
      }
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      if !body.isEmpty { client?.urlProtocol(self, didLoad: body) }
      client?.urlProtocolDidFinishLoading(self)
    case nil:
      client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
    }
  }

  private static func recordAndLookup(host: String, url: URL) -> Route? {
    lock.withLock {
      if entries[host] != nil {
        entries[host]?.requests.append(url)
      } else {
        entries[host] = Entry(route: .response(statusCode: 500, body: Data()), resolvesTo: nil, requests: [url])
      }
      return entries[host]?.route
    }
  }

  override func stopLoading() {}
}
