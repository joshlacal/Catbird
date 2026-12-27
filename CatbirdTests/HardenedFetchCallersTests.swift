import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Catbird

private final class HardenedCallerStubProtocol: URLProtocol, @unchecked Sendable {
  enum ResponsePlan: Sendable {
    case body(status: Int = 200, mime: String = "application/octet-stream", data: Data)
    case redirect(status: Int = 302, location: String)
  }

  private struct State {
    var routes: [String: ResponsePlan] = [:]
    var addresses: [String: String] = [:]
    var requests: [URLRequest] = []
  }

  private static let lock = NSLock()
  nonisolated(unsafe) private static var state = State()

  static func reset() {
    lock.withLock { state = State() }
  }

  static func install(
    urlPrefix: String,
    plan: ResponsePlan,
    host: String? = nil,
    resolvesTo: String = "93.184.216.34"
  ) {
    lock.withLock {
      state.routes[urlPrefix] = plan
      if let host {
        state.addresses[host] = resolvesTo
      }
    }
  }

  static func setAddress(host: String, address: String) {
    lock.withLock { state.addresses[host] = address }
  }

  static func resolvedAddress(for host: String) -> String {
    lock.withLock { state.addresses[host] ?? "93.184.216.34" }
  }

  static func recordedRequests() -> [URLRequest] {
    lock.withLock { state.requests }
  }

  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    let urlString = url.absoluteString
    let plan = Self.lock.withLock { () -> ResponsePlan? in
      Self.state.requests.append(request)
      if let exact = Self.state.routes[urlString] {
        return exact
      }
      return Self.state.routes
        .sorted { $0.key.count > $1.key.count }
        .first { urlString.hasPrefix($0.key) }?.value
    }
    switch plan {
    case .body(let status, let mime, let data)?:
      let headers = ["Content-Type": mime, "Content-Length": String(data.count)]
      let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
    case .redirect(let status, let target)?:
      let response = HTTPURLResponse(
        url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Location": target]
      )!
      var next = URLRequest(url: URL(string: target)!)
      next.httpMethod = "GET"
      client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
    case nil:
      client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
    }
  }

  override func stopLoading() {}
}

private func makeStubFetcher(peer: String = "93.184.216.34") -> HardenedURLFetcher {
  HardenedURLFetcher(
    protocolClasses: [HardenedCallerStubProtocol.self],
    resolver: { host in
      let literal = HardenedCallerStubProtocol.resolvedAddress(for: host)
      if let ipv4 = WebFetchURLPolicy.IPv4Address(literal) { return [.v4(ipv4)] }
      if let ipv6 = WebFetchURLPolicy.IPv6Address(literal) { return [.v6(ipv6)] }
      return []
    },
    peerObserver: { _ in [HardenedFetchPeer(isProxyConnection: false, remoteAddress: peer)] },
    metricsTimeout: 0.5
  )
}

private func makeMinimalPNGData() throws -> Data {
  let colorSpace = CGColorSpaceCreateDeviceRGB()
  let context = try #require(
    CGContext(
      data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
      space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )
  )
  let image = try #require(context.makeImage())
  let output = NSMutableData()
  let destination = try #require(CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
  CGImageDestinationAddImage(destination, image, nil)
  #expect(CGImageDestinationFinalize(destination))
  return output as Data
}

@Suite("HardenedURLFetcher callers", .serialized)
struct HardenedFetchCallersTests {
  // MARK: - StreamplaceService

  @Test("StreamplaceService fetches playlist, init, and Range media segment through HardenedURLFetcher")
  func streamplaceFetchesPublicFragmentWithRangeHeader() async throws {
    HardenedCallerStubProtocol.reset()
    let playlist = """
      #EXTM3U
      #EXT-X-BYTERANGE:4@10
      https://cdn.streamplace.example/seg.mp4
      """
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://vod-beta.stream.place/xrpc/place.stream.playback.getVideoPlaylist",
      plan: .body(mime: "application/vnd.apple.mpegurl", data: Data(playlist.utf8))
    )
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://vod-beta.stream.place/xrpc/place.stream.playback.getInitSegment",
      plan: .body(data: Data([0x01, 0x02]))
    )
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://cdn.streamplace.example/seg.mp4",
      plan: .body(status: 206, data: Data([0x03, 0x04, 0x05, 0x06]))
    )

    let fragment = try await StreamplaceService.fetchThumbnailFragment(
      forURI: "at://did:plc:alice/place.stream.video/1",
      fetcher: makeStubFetcher()
    )
    #expect(fragment == Data([0x01, 0x02, 0x03, 0x04, 0x05, 0x06]))
    let segmentReq = try #require(
      HardenedCallerStubProtocol.recordedRequests().first { $0.url?.host == "cdn.streamplace.example" }
    )
    #expect(segmentReq.value(forHTTPHeaderField: "Range") == "bytes=10-13")
  }

  @Test("StreamplaceService rejects private segment host")
  func streamplaceRejectsPrivateIP() async {
    HardenedCallerStubProtocol.reset()
    let privatePlaylist = """
      #EXTM3U
      #EXT-X-BYTERANGE:4@0
      https://internal.streamplace.example/seg.mp4
      """
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://vod-beta.stream.place/xrpc/place.stream.playback.getVideoPlaylist",
      plan: .body(data: Data(privatePlaylist.utf8))
    )
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://vod-beta.stream.place/xrpc/place.stream.playback.getInitSegment",
      plan: .body(data: Data([0x01]))
    )
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://internal.streamplace.example/seg.mp4",
      plan: .body(data: Data([0x02])),
      host: "internal.streamplace.example",
      resolvesTo: "127.0.0.1"
    )
    await #expect(throws: HardenedFetchError.rejected(.blockedHost)) {
      _ = try await StreamplaceService.fetchThumbnailFragment(
        forURI: "at://did:plc:alice/place.stream.video/private",
        fetcher: makeStubFetcher()
      )
    }
  }

  @Test("StreamplaceService follows a public redirect and refuses a private or endless one")
  func streamplaceRedirects() async throws {
    let playlist = """
      #EXTM3U
      #EXT-X-BYTERANGE:1@0
      https://cdn.streamplace.example/seg.mp4
      """
    HardenedCallerStubProtocol.reset()
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://vod-beta.stream.place/xrpc/place.stream.playback.getVideoPlaylist",
      plan: .body(data: Data(playlist.utf8))
    )
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://vod-beta.stream.place/xrpc/place.stream.playback.getInitSegment",
      plan: .body(data: Data([0x01]))
    )
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://cdn.streamplace.example/seg.mp4",
      plan: .redirect(location: "https://edge.streamplace.example/seg.mp4")
    )
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://edge.streamplace.example/seg.mp4",
      plan: .body(status: 206, data: Data([0x02]))
    )
    let fragment = try await StreamplaceService.fetchThumbnailFragment(
      forURI: "at://did:plc:alice/place.stream.video/redirect",
      fetcher: makeStubFetcher()
    )
    #expect(fragment == Data([0x01, 0x02]))

    HardenedCallerStubProtocol.install(
      urlPrefix: "https://edge.streamplace.example/seg.mp4",
      plan: .body(data: Data([0x03])),
      host: "edge.streamplace.example",
      resolvesTo: "10.0.0.5"
    )
    await #expect(throws: HardenedFetchError.rejected(.blockedHost)) {
      _ = try await StreamplaceService.fetchThumbnailFragment(
        forURI: "at://did:plc:alice/place.stream.video/private-redirect",
        fetcher: makeStubFetcher()
      )
    }

    HardenedCallerStubProtocol.reset()
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://vod-beta.stream.place/xrpc/place.stream.playback.getVideoPlaylist",
      plan: .redirect(location: "https://vod-beta.stream.place/xrpc/place.stream.playback.getVideoPlaylist")
    )
    await #expect(throws: HardenedFetchError.tooManyRedirects) {
      _ = try await StreamplaceService.fetchThumbnailFragment(
        forURI: "at://did:plc:alice/place.stream.video/loop",
        fetcher: makeStubFetcher()
      )
    }
  }

  @Test("StreamplaceService rejects oversize playlists")
  func streamplaceRejectsOversize() async {
    HardenedCallerStubProtocol.reset()
    let hugePlaylist = Data(repeating: 0x41, count: 4 * 1_024 * 1_024 + 1)
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://vod-beta.stream.place/xrpc/place.stream.playback.getVideoPlaylist",
      plan: .body(data: hugePlaylist)
    )
    await #expect(throws: HardenedFetchError.tooLarge(limit: 4 * 1_024 * 1_024)) {
      _ = try await StreamplaceService.fetchThumbnailFragment(
        forURI: "at://did:plc:alice/place.stream.video/oversize",
        fetcher: makeStubFetcher()
      )
    }
  }

  // MARK: - LiveHandleDomainProber

  @Test("LiveHandleDomainProber blocks private IPs across well-known and did:web steps")
  @MainActor
  func handleProberRejectsPrivateIPs() async {
    HardenedCallerStubProtocol.reset()
    HardenedCallerStubProtocol.setAddress(host: "private.example", address: "10.0.0.5")
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://private.example/.well-known/atproto-did",
      plan: .body(data: Data("did:web:private.example".utf8))
    )
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://cloudflare-dns.com/dns-query",
      plan: .body(data: Data("{\"Status\":0,\"Answer\":[{\"data\":\"\\\"did=did:web:127.0.0.1\\\"\"}]}".utf8))
    )

    let prober = LiveHandleDomainProber(fetcher: makeStubFetcher())
    let privateResult = await prober.probeHandle("private.example")
    guard case .unverifiedOrFallback(let domain, _) = privateResult else {
      Issue.record("Expected fallback for private host, got \(privateResult)")
      return
    }
    #expect(domain == "private.example")
    #expect(!HardenedCallerStubProtocol.recordedRequests().contains { $0.url?.host == "private.example" })
    #expect(!HardenedCallerStubProtocol.recordedRequests().contains { $0.url?.host == "127.0.0.1" })
  }

  @Test("LiveHandleDomainProber rejects redirects and oversize DoH responses")
  @MainActor
  func handleProberRejectsRedirectAndOversize() async {
    HardenedCallerStubProtocol.reset()
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://redirect.example/.well-known/atproto-did",
      plan: .redirect(location: "https://other.example/.well-known/atproto-did")
    )
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://cloudflare-dns.com/dns-query",
      plan: .body(data: Data(repeating: 0x20, count: LiveHandleDomainProber.maximumResponseBytes + 1))
    )

    let prober = LiveHandleDomainProber(fetcher: makeStubFetcher())
    let result = await prober.probeHandle("redirect.example")
    guard case .unverifiedOrFallback = result else {
      Issue.record("Expected fallback when well-known redirects and DoH exceeds cap")
      return
    }
    #expect(!HardenedCallerStubProtocol.recordedRequests().contains { $0.url?.host == "other.example" })
  }

  @Test("LiveHandleDomainProber.parseDIDDocument rejects cleartext http serviceEndpoint URLs")
  func handleProberRejectsHTTPServiceEndpoint() {
    let httpDoc = """
      {
        "id": "did:web:cleartext.example",
        "service": [
          {
            "id": "#atproto_pds",
            "type": "AtprotoPersonalDataServer",
            "serviceEndpoint": "http://pds.cleartext.example"
          }
        ]
      }
      """
    #expect(LiveHandleDomainProber.parseDIDDocument(data: Data(httpDoc.utf8)) == nil)

    let httpsDoc = """
      {
        "id": "did:web:secure.example",
        "service": [
          {
            "id": "#atproto_pds",
            "type": "AtprotoPersonalDataServer",
            "serviceEndpoint": "https://pds.secure.example"
          }
        ]
      }
      """
    let parsed = LiveHandleDomainProber.parseDIDDocument(data: Data(httpsDoc.utf8))
    #expect(parsed?.pdsEndpoint.absoluteString == "https://pds.secure.example")
  }

  // MARK: - CopilotImageSupport

  @Test("CopilotImageSupport loads public HTTPS images and rejects private IPs")
  func copilotImageSupportLoadsPublicAndRejectsPrivateIP() async throws {
    HardenedCallerStubProtocol.reset()
    let pngData = try makeMinimalPNGData()
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://images.example/valid.png",
      plan: .body(mime: "image/png", data: pngData)
    )
    let image = try await CopilotImageSupport.loadImage(
      URL(string: "https://images.example/valid.png")!,
      fetcher: makeStubFetcher()
    )
    #expect(image.width > 0 && image.height > 0)

    HardenedCallerStubProtocol.reset()
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://internal.images.example/pic.png",
      plan: .body(mime: "image/png", data: pngData),
      host: "internal.images.example",
      resolvesTo: "169.254.169.254"
    )
    await #expect(throws: (any Error).self) {
      _ = try await CopilotImageSupport.loadImage(
        URL(string: "https://internal.images.example/pic.png")!,
        fetcher: makeStubFetcher()
      )
    }
    #expect(HardenedCallerStubProtocol.recordedRequests().isEmpty)
  }

  @Test("CopilotImageSupport rejects redirects and responses larger than 8 MiB")
  func copilotImageSupportRejectsRedirectAndOversize() async {
    HardenedCallerStubProtocol.reset()
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://redirect.images.example/pic.png",
      plan: .redirect(location: "https://other.images.example/pic.png")
    )
    await #expect(throws: (any Error).self) {
      _ = try await CopilotImageSupport.loadImage(
        URL(string: "https://redirect.images.example/pic.png")!,
        fetcher: makeStubFetcher()
      )
    }
    #expect(!HardenedCallerStubProtocol.recordedRequests().contains { $0.url?.host == "other.images.example" })

    HardenedCallerStubProtocol.reset()
    let oversized = Data(repeating: 0, count: CopilotImageSupport.maximumDownloadBytes + 1)
    HardenedCallerStubProtocol.install(
      urlPrefix: "https://large.images.example/huge.png",
      plan: .body(mime: "image/png", data: oversized)
    )
    await #expect(throws: (any Error).self) {
      _ = try await CopilotImageSupport.loadImage(
        URL(string: "https://large.images.example/huge.png")!,
        fetcher: makeStubFetcher()
      )
    }
  }
}

/// Answers slowly but steadily, so only a limit on the whole transfer can cut it off.
private final class SlowUploadProtocol: URLProtocol, @unchecked Sendable {
  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url,
      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])
    else { return }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    Task.detached { [self] in
      for _ in 0..<6 {
        try? await Task.sleep(for: .milliseconds(500))
        client?.urlProtocol(self, didLoad: Data([0x41]))
      }
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  override func stopLoading() {}
}

@Suite("Legacy video upload time limit")
struct LegacyVideoUploadTimeoutTests {
  private func client(totalTimeout: TimeInterval?) -> URLSessionVideoHTTPClient {
    URLSessionVideoHTTPClient(totalTimeout: totalTimeout) {
      let configuration = URLSessionConfiguration.ephemeral
      configuration.protocolClasses = [SlowUploadProtocol.self]
      return configuration
    }
  }

  @Test("A steady transfer may outlast the idle timeout when the total allows it")
  func steadyTransferOutlastsIdleTimeout() async throws {
    var request = URLRequest(url: try #require(URL(string: "https://video.example/upload")))
    request.timeoutInterval = 2

    let (data, response) = try await client(totalTimeout: 60).perform(request, fileURL: nil, onProgress: nil)
    #expect(response.statusCode == 200)
    #expect(data.count == 6)

    await #expect(throws: URLError.self) {
      _ = try await client(totalTimeout: nil).perform(request, fileURL: nil, onProgress: nil)
    }
  }

  @Test("The single-request upload allows hours in total")
  @MainActor
  func legacyUploadAllowsHours() async throws {
    let manager = MediaUploadManager(client: await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL))
    let client = try #require(manager.videoHTTPClient as? URLSessionVideoHTTPClient)
    #expect(try #require(client.totalTimeout) >= 3600)
  }
}
