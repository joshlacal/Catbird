import Foundation
import Testing
@testable import Catbird

// MARK: - Shared deny-range vectors

/// Identical vectors live in CatbirdMLSCore `MLSPublicAddressPolicyTests`. The two packages
/// keep separate range tables (CatbirdMLSCore cannot depend on the app); these lists are what
/// keeps them in sync. Change both files together.
enum PublicAddressVectors {
  static let blocked: [String] = [
    "0.0.0.0", "10.1.2.3", "100.64.0.1", "100.127.255.254", "127.0.0.1", "169.254.169.254",
    "172.16.0.1", "172.31.255.255", "192.0.0.1", "192.0.2.1", "192.168.1.1", "198.18.0.1",
    "198.51.100.7", "203.0.113.9", "224.0.0.1", "255.255.255.255",
    "::", "::1", "::7f00:1", "::ffff:127.0.0.1", "::ffff:10.0.0.1", "::ffff:169.254.169.254",
    "::ffff:0:10.0.0.1", "64:ff9b::a00:1", "64:ff9b::a9fe:a9fe", "2002:c0a8:101::1",
    "fc00::1", "fd12:3456::1", "fe80::1", "fec0::1", "ff02::1", "2001:db8::1"
  ]
  static let allowed: [String] = [
    "8.8.8.8", "1.1.1.1", "93.184.216.34", "100.128.0.1", "172.32.0.1",
    "2606:4700:4700::1111", "2001:4860:4860::8888", "64:ff9b::808:808", "::ffff:8.8.8.8",
    "2002:808:808::1"
  ]
}

@Suite("Public address deny table")
struct PublicAddressDenyTableTests {
  @Test(arguments: PublicAddressVectors.blocked)
  func nonPublicAddressesAreBlocked(_ address: String) {
    #expect(WebFetchURLPolicy.isBlockedAddressString(address))
  }

  @Test(arguments: PublicAddressVectors.allowed)
  func publicAddressesAreAllowed(_ address: String) {
    #expect(!WebFetchURLPolicy.isBlockedAddressString(address))
  }

  @Test func zoneSuffixAndGarbageAreHandled() {
    #expect(WebFetchURLPolicy.isBlockedAddressString("fe80::1%en0"))
    #expect(WebFetchURLPolicy.isBlockedAddressString("not-an-address"))
    #expect(WebFetchURLPolicy.isBlockedAddressString(""))
  }

  @Test func peerVerdictNeedsAConnectionAndPublicPeers() {
    #expect(!HardenedFetchPeer.allPublic([]))
    #expect(HardenedFetchPeer.allPublic([.init(isProxyConnection: false, remoteAddress: "8.8.8.8")]))
    #expect(!HardenedFetchPeer.allPublic([.init(isProxyConnection: false, remoteAddress: nil)]))
    #expect(!HardenedFetchPeer.allPublic([
      .init(isProxyConnection: false, remoteAddress: "8.8.8.8"),
      .init(isProxyConnection: false, remoteAddress: "169.254.169.254")
    ]))
    // A proxy hop reports the proxy's own address, which may be private.
    #expect(HardenedFetchPeer.allPublic([.init(isProxyConnection: true, remoteAddress: "10.0.0.1")]))
  }
}

/// Holds resolver calls until opened, and reports when the first one has arrived.
final class ResolverGate: @unchecked Sendable {
  private let lock = NSLock()
  private var isOpen = false
  private var entered = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private var entryWaiters: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    await withCheckedContinuation { continuation in
      let (resumeNow, watchers) = lock.withLock { () -> (Bool, [CheckedContinuation<Void, Never>]) in
        entered = true
        let watchers = entryWaiters
        entryWaiters = []
        if isOpen { return (true, watchers) }
        waiters.append(continuation)
        return (false, watchers)
      }
      watchers.forEach { $0.resume() }
      if resumeNow { continuation.resume() }
    }
  }

  func waitUntilEntered() async {
    await withCheckedContinuation { continuation in
      let already = lock.withLock { () -> Bool in
        if entered { return true }
        entryWaiters.append(continuation)
        return false
      }
      if already { continuation.resume() }
    }
  }

  func open() {
    let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
      isOpen = true
      defer { waiters = [] }
      return waiters
    }
    pending.forEach { $0.resume() }
  }
}

// MARK: - Fetcher behaviour

@Suite("Hardened URL fetcher", .serialized)
struct HardenedURLFetcherTests {
  private static func fetcher(peer: String = "93.184.216.34") -> HardenedURLFetcher {
    HardenedURLFetcher(
      protocolClasses: [StubFetchProtocol.self],
      resolver: { host in
        let literal = StubFetchProtocol.resolvedAddress(for: host)
        if let v4 = WebFetchURLPolicy.IPv4Address(literal) { return [.v4(v4)] }
        if let v6 = WebFetchURLPolicy.IPv6Address(literal) { return [.v6(v6)] }
        return []
      },
      peerObserver: { _ in [HardenedFetchPeer(isProxyConnection: false, remoteAddress: peer)] },
      metricsTimeout: 0.5
    )
  }

  private static let imagePolicy = HardenedFetchPolicy(
    allowedSchemes: ["https"], maximumRedirects: 3, maximumBytes: 1_024,
    acceptedMIMEPrefixes: ["image/"], totalTimeout: 10
  )

  /// A fetcher whose resolver does not answer until `gate` is opened, like a lookup stuck in
  /// `getaddrinfo`. It ignores cancellation on purpose.
  private static func stalledFetcher(gate: ResolverGate) -> HardenedURLFetcher {
    HardenedURLFetcher(
      protocolClasses: [StubFetchProtocol.self],
      resolver: { _ in
        await gate.wait()
        return [.v4(WebFetchURLPolicy.IPv4Address("93.184.216.34")!)]
      },
      peerObserver: { _ in [HardenedFetchPeer(isProxyConnection: false, remoteAddress: "93.184.216.34")] },
      metricsTimeout: 0.5
    )
  }

  @Test func firstLookupThatNeverAnswersTimesOutWithoutConnecting() async {
    StubFetchProtocol.install(host: "stalled.example", route: .body(mime: "image/png", chunks: [Data([1, 2, 3])]))
    let gate = ResolverGate()
    var policy = Self.imagePolicy
    policy.totalTimeout = 0.2
    // Only returns at all because the fetch stops waiting; the gate is opened afterwards.
    await #expect(throws: HardenedFetchError.timedOut) {
      _ = try await Self.stalledFetcher(gate: gate).fetch(URL(string: "https://stalled.example/a.png")!, policy: policy)
    }
    #expect(StubFetchProtocol.requestCount(host: "stalled.example") == 0)
    gate.open()
  }

  @Test func cancellingDuringTheFirstLookupEndsTheFetch() async {
    StubFetchProtocol.install(host: "cancelled.example", route: .body(mime: "image/png", chunks: [Data([1, 2, 3])]))
    let gate = ResolverGate()
    let fetcher = Self.stalledFetcher(gate: gate)
    let fetch = Task {
      try await fetcher.fetch(URL(string: "https://cancelled.example/a.png")!, policy: Self.imagePolicy)
    }
    await gate.waitUntilEntered()
    fetch.cancel()
    await #expect(throws: CancellationError.self) { _ = try await fetch.value }
    #expect(StubFetchProtocol.requestCount(host: "cancelled.example") == 0)
    gate.open()
  }

  @Test func lookupTimeIsTakenOffTheTransferBudget() {
    #expect(HardenedURLFetcher.remainingBudget(total: 20, elapsedNanoseconds: 5_000_000_000) == 15)
    #expect(HardenedURLFetcher.remainingBudget(total: 2, elapsedNanoseconds: 3_000_000_000) == 0)
  }

  @Test func publicImageIsReturned() async throws {
    StubFetchProtocol.install(host: "ok.example.com", route: .body(mime: "image/png", chunks: [Data(repeating: 1, count: 100)]))
    let result = try await Self.fetcher().fetch(URL(string: "https://ok.example.com/a.png")!, policy: Self.imagePolicy)
    #expect(result.data.count == 100)
    #expect(!result.wasTruncated)
  }

  @Test func redirectToPrivateLiteralIsRejected() async {
    StubFetchProtocol.install(host: "hop.example.com", route: .redirect(to: "https://169.254.169.254/latest/meta-data"))
    await #expect(throws: HardenedFetchError.rejected(.blockedHost)) {
      _ = try await Self.fetcher().fetch(URL(string: "https://hop.example.com/x")!, policy: Self.imagePolicy)
    }
  }

  @Test func redirectToHostResolvingPrivateIsRejected() async {
    StubFetchProtocol.install(host: "hop2.example.com", route: .redirect(to: "https://rebind.example.com/x"))
    StubFetchProtocol.install(host: "rebind.example.com", route: .body(mime: "image/png", chunks: [Data([1])]), resolvesTo: "10.0.0.7")
    await #expect(throws: HardenedFetchError.rejected(.blockedHost)) {
      _ = try await Self.fetcher().fetch(URL(string: "https://hop2.example.com/x")!, policy: Self.imagePolicy)
    }
    #expect(StubFetchProtocol.requestCount(host: "rebind.example.com") == 0)
  }

  @Test func initialHostResolvingPrivateIsRejectedBeforeConnecting() async {
    StubFetchProtocol.install(host: "internal.example.com", route: .body(mime: "image/png", chunks: [Data([1])]), resolvesTo: "fd00::5")
    await #expect(throws: HardenedFetchError.rejected(.blockedHost)) {
      _ = try await Self.fetcher().fetch(URL(string: "https://internal.example.com/x")!, policy: Self.imagePolicy)
    }
    #expect(StubFetchProtocol.requestCount(host: "internal.example.com") == 0)
  }

  @Test func privateConnectedPeerIsRejected() async {
    StubFetchProtocol.install(host: "peer.example.com", route: .body(mime: "image/png", chunks: [Data([1, 2, 3])]))
    await #expect(throws: HardenedFetchError.rejected(.blockedHost)) {
      _ = try await Self.fetcher(peer: "127.0.0.1").fetch(URL(string: "https://peer.example.com/x")!, policy: Self.imagePolicy)
    }
  }

  @Test func oversizeStreamIsAbortedAtTheCap() async {
    let chunks = Array(repeating: Data(repeating: 7, count: 256), count: 64)
    StubFetchProtocol.install(host: "big.example.com", route: .body(mime: "image/png", chunks: chunks, chunkDelay: 0.01))
    await #expect(throws: HardenedFetchError.tooLarge(limit: 1_024)) {
      _ = try await Self.fetcher().fetch(URL(string: "https://big.example.com/x")!, policy: Self.imagePolicy)
    }
    // The transfer was stopped long before the 16 KB body finished streaming.
    #expect(StubFetchProtocol.chunksSent(host: "big.example.com") < chunks.count)
  }

  @Test func truncatePolicyReturnsTheCappedPrefix() async throws {
    var policy = Self.imagePolicy
    policy.oversizeBehavior = .truncate
    StubFetchProtocol.install(host: "long.example.com", route: .body(mime: "image/png", chunks: Array(repeating: Data(repeating: 3, count: 512), count: 8)))
    let result = try await Self.fetcher().fetch(URL(string: "https://long.example.com/x")!, policy: policy)
    #expect(result.data.count == 1_024)
    #expect(result.wasTruncated)
  }

  @Test func disallowedContentTypeAndSchemeAreRejected() async {
    StubFetchProtocol.install(host: "html.example.com", route: .body(mime: "text/html", chunks: [Data("<html>".utf8)]))
    await #expect(throws: HardenedFetchError.unsupportedContent("text/html")) {
      _ = try await Self.fetcher().fetch(URL(string: "https://html.example.com/x")!, policy: Self.imagePolicy)
    }
    await #expect(throws: HardenedFetchError.rejected(.unsupportedScheme)) {
      _ = try await Self.fetcher().fetch(URL(string: "http://ok.example.com/x")!, policy: Self.imagePolicy)
    }
  }

  // MARK: Callers

  @Test func tileBlobFetchMapsOversizeAndPrivateRedirects() async {
    StubFetchProtocol.install(host: "pds.big.example.com", route: .body(mime: "application/octet-stream",
      chunks: Array(repeating: Data(repeating: 1, count: 600), count: 8)))
    await #expect(throws: TileResourceError.blobTooLarge(size: 2_049, limit: 2_048)) {
      _ = try await TileResourceLoader.defaultFetchBlob(
        from: URL(string: "https://pds.big.example.com/xrpc/com.atproto.sync.getBlob")!,
        maxBlobBytes: 2_048, using: Self.fetcher())
    }
    StubFetchProtocol.install(host: "pds.hop.example.com", route: .redirect(to: "https://127.0.0.1/blob"))
    await #expect(throws: TileResourceError.invalidURL) {
      _ = try await TileResourceLoader.defaultFetchBlob(
        from: URL(string: "https://pds.hop.example.com/xrpc/com.atproto.sync.getBlob")!,
        maxBlobBytes: 2_048, using: Self.fetcher())
    }
  }

  @Test func tilePDSURLMustBePublicHTTPSOnDefaultPort() {
    #expect(TileRecordResolver.isSafePDSURL(URL(string: "https://pds.example.com")!))
    #expect(!TileRecordResolver.isSafePDSURL(URL(string: "https://pds.example.com:8443")!))
    #expect(!TileRecordResolver.isSafePDSURL(URL(string: "https://10.0.0.2")!))
    #expect(!TileRecordResolver.isSafePDSURL(URL(string: "https://[fd00::1]")!))
    #expect(!TileRecordResolver.isSafePDSURL(URL(string: "https://pds.local")!))
    #expect(!TileRecordResolver.isSafePDSURL(URL(string: "http://pds.example.com")!))
  }

  @Test func composerThumbnailDownloadRejectsHTMLAndPrivateTargets() async {
    StubFetchProtocol.install(host: "og.example.com", route: .body(mime: "text/html", chunks: [Data("<html>".utf8)]))
    await #expect(throws: HardenedFetchError.unsupportedContent("text/html")) {
      _ = try await PostComposerViewModel.downloadThumbnail(
        from: URL(string: "https://og.example.com/card.png")!, using: Self.fetcher())
    }
    await #expect(throws: HardenedFetchError.rejected(.blockedHost)) {
      _ = try await PostComposerViewModel.downloadThumbnail(
        from: URL(string: "http://192.168.0.1/router.png")!, using: Self.fetcher())
    }
  }

  @Test(arguments: [
    Data("<!doctype html><html><body>hi</body></html>".utf8),
    Data(#"{"token":"secret"}"#.utf8),
    Data("plain text that is not an image".utf8),
    Data()
  ])
  func nonImageThumbnailIsNeverPreparedForUpload(_ payload: Data) async {
    await #expect(throws: (any Error).self) {
      _ = try await PostComposerViewModel.preparedThumbnailUpload(payload)
    }
  }

  @Test func imageThumbnailIsReencodedAsJPEG() async throws {
    let png = try #require(Data(base64Encoded:
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="))
    let prepared = try await PostComposerViewModel.preparedThumbnailUpload(png)
    #expect(prepared.starts(with: [0xFF, 0xD8, 0xFF]))
  }

  // MARK: DNS Resolution Cache

  @Test func dnsCacheCoalescesConcurrentLookupsReusesWithinTTLAndReResolvesAfterExpiry() async throws {
    let host = "cached-pds.example.com"
    StubFetchProtocol.install(host: host, route: .body(mime: "image/png", chunks: [Data([1, 2, 3, 4])]))

    let clock = TestContinuousClock()
    let dnsCache = WebFetchURLPolicy.DNSResolutionCache(ttl: .seconds(20), now: { clock.now })
    let lookupCounter = LookupCounter()
    let firstLookupGate = ResolverGate()

    let underlyingResolver: WebFetchURLPolicy.AddressResolver = { _ in
      let count = await lookupCounter.increment()
      if count == 1 {
        await firstLookupGate.wait()
      }
      return [.v4(WebFetchURLPolicy.IPv4Address("93.184.216.34")!)]
    }

    let fetcher = HardenedURLFetcher(
      protocolClasses: [StubFetchProtocol.self],
      resolver: { try await dnsCache.resolve($0, using: underlyingResolver) },
      peerObserver: { _ in [HardenedFetchPeer(isProxyConnection: false, remoteAddress: "93.184.216.34")] },
      metricsTimeout: 0.5
    )

    // 1. Concurrent fetches to the same host coalesce into one DNS lookup.
    let task1 = Task { try await fetcher.fetch(URL(string: "https://\(host)/a.png")!, policy: Self.imagePolicy) }
    let task2 = Task { try await fetcher.fetch(URL(string: "https://\(host)/b.png")!, policy: Self.imagePolicy) }
    let task3 = Task { try await fetcher.fetch(URL(string: "https://\(host)/c.png")!, policy: Self.imagePolicy) }

    await firstLookupGate.waitUntilEntered()
    try await Task.sleep(for: .milliseconds(25))
    firstLookupGate.open()

    let (r1, r2, r3) = try await (task1.value, task2.value, task3.value)
    #expect(r1.data.count == 4)
    #expect(r2.data.count == 4)
    #expect(r3.data.count == 4)
    #expect(await lookupCounter.value() == 1)

    // 2. Subsequent fetch within TTL reuses cached public result without re-resolving.
    clock.advance(by: .seconds(10))
    let r4 = try await fetcher.fetch(URL(string: "https://\(host)/d.png")!, policy: Self.imagePolicy)
    #expect(r4.data.count == 4)
    #expect(await lookupCounter.value() == 1)

    // 3. Fetch after TTL expiry re-resolves.
    clock.advance(by: .seconds(15))
    let r5 = try await fetcher.fetch(URL(string: "https://\(host)/e.png")!, policy: Self.imagePolicy)
    #expect(r5.data.count == 4)
    #expect(await lookupCounter.value() == 2)
  }

  @Test func dnsCacheNeverCachesPrivateOrFailedLookupsAndStillEnforcesPeerCheck() async throws {
    let clock = TestContinuousClock()
    let dnsCache = WebFetchURLPolicy.DNSResolutionCache(ttl: .seconds(20), now: { clock.now })

    // 1. Private DNS result is rejected and never cached.
    let privateCounter = LookupCounter()
    let privateHost = "private-nocache.example.com"
    StubFetchProtocol.install(host: privateHost, route: .body(mime: "image/png", chunks: [Data([1])]))
    let privateFetcher = HardenedURLFetcher(
      protocolClasses: [StubFetchProtocol.self],
      resolver: { host in
        try await dnsCache.resolve(host) { _ in
          _ = await privateCounter.increment()
          return [.v4(WebFetchURLPolicy.IPv4Address("10.0.0.5")!)]
        }
      },
      peerObserver: { _ in [HardenedFetchPeer(isProxyConnection: false, remoteAddress: "93.184.216.34")] },
      metricsTimeout: 0.5
    )
    for _ in 0..<2 {
      await #expect(throws: HardenedFetchError.rejected(.blockedHost)) {
        _ = try await privateFetcher.fetch(URL(string: "https://\(privateHost)/x.png")!, policy: Self.imagePolicy)
      }
    }
    #expect(await privateCounter.value() == 2)

    // 2. Failed DNS lookup is never cached.
    let failCounter = LookupCounter()
    let failHost = "unresolvable-nocache.example.com"
    let failFetcher = HardenedURLFetcher(
      protocolClasses: [StubFetchProtocol.self],
      resolver: { host in
        try await dnsCache.resolve(host) { _ in
          _ = await failCounter.increment()
          throw WebFetchURLPolicy.Rejection.unresolvableHost
        }
      },
      peerObserver: { _ in [HardenedFetchPeer(isProxyConnection: false, remoteAddress: "93.184.216.34")] },
      metricsTimeout: 0.5
    )
    for _ in 0..<2 {
      await #expect(throws: HardenedFetchError.rejected(.unresolvableHost)) {
        _ = try await failFetcher.fetch(URL(string: "https://\(failHost)/x.png")!, policy: Self.imagePolicy)
      }
    }
    #expect(await failCounter.value() == 2)

    // 3. Connected peer check still rejects non-public peers even on a DNS cache hit.
    let peerCounter = LookupCounter()
    let peerHost = "rebind-peer-cached.example.com"
    StubFetchProtocol.install(host: peerHost, route: .body(mime: "image/png", chunks: [Data([1, 2, 3])]))
    let cachedResolver: WebFetchURLPolicy.AddressResolver = { host in
      try await dnsCache.resolve(host) { _ in
        _ = await peerCounter.increment()
        return [.v4(WebFetchURLPolicy.IPv4Address("93.184.216.34")!)]
      }
    }

    let publicPeerFetcher = HardenedURLFetcher(
      protocolClasses: [StubFetchProtocol.self],
      resolver: cachedResolver,
      peerObserver: { _ in [HardenedFetchPeer(isProxyConnection: false, remoteAddress: "93.184.216.34")] },
      metricsTimeout: 0.5
    )
    let ok = try await publicPeerFetcher.fetch(URL(string: "https://\(peerHost)/1.png")!, policy: Self.imagePolicy)
    #expect(ok.data.count == 3)
    #expect(await peerCounter.value() == 1)

    let privatePeerFetcher = HardenedURLFetcher(
      protocolClasses: [StubFetchProtocol.self],
      resolver: cachedResolver,
      peerObserver: { _ in [HardenedFetchPeer(isProxyConnection: false, remoteAddress: "127.0.0.1")] },
      metricsTimeout: 0.5
    )
    await #expect(throws: HardenedFetchError.rejected(.blockedHost)) {
      _ = try await privatePeerFetcher.fetch(URL(string: "https://\(peerHost)/2.png")!, policy: Self.imagePolicy)
    }
    #expect(await peerCounter.value() == 1, "Second request should have hit the DNS cache while still failing the connected peer check")
  }
}

private actor LookupCounter {
  private var count = 0
  func increment() -> Int {
    count += 1
    return count
  }
  func value() -> Int { count }
}

private final class TestContinuousClock: @unchecked Sendable {
  private let lock = NSLock()
  private var current: ContinuousClock.Instant = ContinuousClock.now

  var now: ContinuousClock.Instant {
    lock.withLock { current }
  }

  func advance(by duration: Duration) {
    lock.withLock { current = current + duration }
  }
}

// MARK: - URLProtocol stub

final class StubFetchProtocol: URLProtocol, @unchecked Sendable {
  enum Route: Sendable {
    case body(mime: String, chunks: [Data], chunkDelay: TimeInterval = 0)
    case redirect(to: String)
  }

  private struct Entry {
    var route: Route
    var resolvesTo: String
    var requests = 0
    var chunksSent = 0
  }

  private static let lock = NSLock()
  nonisolated(unsafe) private static var entries: [String: Entry] = [:]

  static func install(host: String, route: Route, resolvesTo: String = "93.184.216.34") {
    lock.withLock { entries[host] = Entry(route: route, resolvesTo: resolvesTo) }
  }

  static func resolvedAddress(for host: String) -> String {
    lock.withLock { entries[host]?.resolvesTo ?? "93.184.216.34" }
  }

  static func requestCount(host: String) -> Int { lock.withLock { entries[host]?.requests ?? 0 } }
  static func chunksSent(host: String) -> Int { lock.withLock { entries[host]?.chunksSent ?? 0 } }

  private let stopped = NSLock()
  nonisolated(unsafe) private var isStopped = false

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, let host = url.host else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    let route = Self.lock.withLock { () -> Route? in
      Self.entries[host]?.requests += 1
      return Self.entries[host]?.route
    }
    switch route {
    case .redirect(let target)?:
      let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target])!
      var next = URLRequest(url: URL(string: target)!)
      next.httpMethod = "GET"
      client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
    case .body(let mime, let chunks, let delay)?:
      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": mime])!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      if delay == 0 {
        for chunk in chunks { deliver(chunk, host: host) }
        client?.urlProtocolDidFinishLoading(self)
      } else {
        sendSlowly(chunks[...], delay: delay, host: host)
      }
    case nil:
      client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
    }
  }

  private func deliver(_ chunk: Data, host: String) {
    Self.lock.withLock { Self.entries[host]?.chunksSent += 1 }
    client?.urlProtocol(self, didLoad: chunk)
  }

  private func sendSlowly(_ chunks: ArraySlice<Data>, delay: TimeInterval, host: String) {
    DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
      guard !stopped.withLock({ isStopped }) else { return }
      guard let chunk = chunks.first else {
        client?.urlProtocolDidFinishLoading(self)
        return
      }
      deliver(chunk, host: host)
      sendSlowly(chunks.dropFirst(), delay: delay, host: host)
    }
  }

  override func stopLoading() {
    stopped.withLock { isStopped = true }
  }
}
