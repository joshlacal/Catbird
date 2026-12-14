//
//  AuthorEpochResolverHardeningTests.swift
//  CatbirdTests
//
//  SSRF hardening, error mapping, and negative/transient caching tests for
//  `RepoAuthorEpochResolver.live` through `HardenedURLFetcher`.
//

import Foundation
import Petrel
import Testing

@testable import Catbird

/// A test clock for `RepoAuthorEpochResolver` TTL assertions.
private final class EpochTestClock: @unchecked Sendable {
  private let lock = NSLock()
  private var value = Date(timeIntervalSince1970: 1_800_000_000)
  var now: Date { lock.withLock { value } }
  func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
}

extension CirclePostOpenerTests {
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
      route: .redirect(target: "http://127.0.0.1:8080/xrpc/com.atproto.repo.getRecord")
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
      {"$type":"blue.catbird.partridge.mailboxKeys", "current":{"epochNumber":3,\
      "epochHead":{"$bytes":"\(head.base64EncodedString())"},"futureField":1},"futureTop":"x"}
      """
    let body = Data(
      """
      {"uri":"at://did:plc:bob/blue.catbird.partridge.mailboxKeys/self",\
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
    let clock = EpochTestClock()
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
    let clock = EpochTestClock()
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
    case redirect(target: String)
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

  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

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
      guard
        let response = HTTPURLResponse(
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
