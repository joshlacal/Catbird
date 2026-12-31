import Foundation
import Testing

@testable import Catbird

@Suite("External media URL policy")
struct ExternalMediaURLPolicyTests {
  private func requireURL(_ string: String) throws -> URL {
    try #require(URL(string: string), "\(string) should parse as URL")
  }

  // MARK: - Spoofed hosts and invalid URLs

  @Test(
    "Spoofed provider hostnames are rejected across feed, search, and GIF parsing",
    arguments: [
      "https://klipy.com.attacker.example/ii/a1/b2/cat.mp4",
      "https://evil-klipy.com/ii/a1/b2/cat.mp4",
      "https://static.klipy.com.attacker.example/ii/a1/b2/cat.gif?mp4=clip",
      "https://notklipy.com/cat.mp4",
      "https://tenor.com.attacker.example/abc123AAAAC/cat.gif",
      "https://evil-tenor.com/abc123AAAAC/cat.gif",
      "https://giphy.com.attacker.example/media/abc123/giphy.gif",
      "https://evil-giphy.com/gifs/cat-abc123",
      "https://youtube.com.attacker.example/watch?v=dQw4w9WgXcQ",
      "https://notyoutu.be/dQw4w9WgXcQ",
      "https://vimeo.com.attacker.example/12345678",
      "https://fake-spotify.com/track/4cOdK2wGLETKBW3PvgPWqT"
    ])
  func rejectsSpoofedHosts(_ raw: String) throws {
    let url = try requireURL(raw)
    #expect(ExternalMediaURLPolicy.provider(for: url) == nil)
    #expect(ExternalMediaSite.provider(for: url) == nil)
    #expect(TrendingTopicExternalMediaPolicy.provider(for: url) == nil)
    #expect(!ExternalMediaSite.isGifHost(url))
    #expect(ExternalGif(url: url) == nil)
    #expect(ExternalMediaURLPolicy.validatedKlipyInlineImageURL(for: url) == nil)
    #if os(iOS)
      let allAllowed = NativeFeedRowSupport.ExternalMediaSettings(
        consents: Dictionary(
          uniqueKeysWithValues: ExternalMediaProvider.allCases.map { ($0, ExternalMediaConsent.allow) }))
      #expect(allAllowed.treatment(for: url) == .link)
    #endif
  }

  @Test(
    "Cleartext HTTP, custom ports, credentials, and private/loopback URLs are rejected",
    arguments: [
      "http://static.klipy.com/ii/a1/b2/cat.mp4",
      "http://media.tenor.com/abc123AAAAC/cat.gif",
      "http://media.giphy.com/media/abc123/giphy.gif",
      "https://static.klipy.com:8443/ii/a1/b2/cat.mp4",
      "https://static.klipy.com:80/ii/a1/b2/cat.mp4",
      "https://media.tenor.com:8443/abc123AAAAC/cat.gif",
      "https://user@static.klipy.com/ii/a1/b2/cat.mp4",
      "https://user:pass@static.klipy.com/ii/a1/b2/cat.mp4",
      "https://static.klipy.com@attacker.example/cat.mp4",
      "https://localhost/cat.mp4",
      "https://127.0.0.1/cat.mp4",
      "https://192.168.1.1/cat.mp4",
      "https://10.0.0.1/cat.mp4",
      "https://[::1]/cat.mp4",
      "file:///etc/hosts",
      "ftp://static.klipy.com/cat.mp4"
    ])
  func rejectsUnsafeURLs(_ raw: String) throws {
    let url = try requireURL(raw)
    #expect(ExternalMediaURLPolicy.validatedHost(for: url) == nil)
    #expect(ExternalMediaURLPolicy.provider(for: url) == nil)
    #expect(ExternalMediaSite.provider(for: url) == nil)
    #expect(TrendingTopicExternalMediaPolicy.provider(for: url) == nil)
    #expect(!ExternalMediaSite.isGifHost(url))
    #expect(ExternalGif(url: url) == nil)
    #expect(ExternalMediaURLPolicy.validatedKlipyInlineImageURL(for: url) == nil)
    #expect(ChatEmbedMediaPolicy.loadableHost(of: url) == nil)
    #if os(iOS)
      let allAllowed = NativeFeedRowSupport.ExternalMediaSettings(
        consents: Dictionary(
          uniqueKeysWithValues: ExternalMediaProvider.allCases.map { ($0, ExternalMediaConsent.allow) }))
      #expect(allAllowed.treatment(for: url) == .link)
    #endif
  }

  // MARK: - Klipy allowlist and parameter validation

  @Test(
    "Non-CDN Klipy hosts never auto-load as GIFs or inline images",
    arguments: [
      "https://klipy.com/ii/a1/b2/cat.mp4",
      "https://www.klipy.com/cat.gif",
      "https://notstatic.klipy.com/cat.mp4",
      "https://static.klipy.com./ii/a1/b2/cat.mp4"
    ])
  func nonMediaKlipyHostsNeverAutoLoad(_ raw: String) throws {
    let url = try requireURL(raw)
    #expect(ExternalMediaURLPolicy.provider(for: url) == .klipy)
    #expect(!ExternalMediaSite.isGifHost(url))
    #expect(ExternalGif(url: url) == nil)
    #expect(ExternalMediaURLPolicy.validatedKlipyInlineImageURL(for: url) == nil)
    #if os(iOS)
      let klipyAllowed = NativeFeedRowSupport.ExternalMediaSettings(consents: [.klipy: .allow])
      #expect(klipyAllowed.treatment(for: url) == .link)
    #endif
  }

  @Test(
    "Crafted Klipy mp4 query parameters are rejected without constructing media URLs",
    arguments: [
      "https://static.klipy.com/ii/a1/b2/cat.gif?mp4=../evil",
      "https://static.klipy.com/ii/a1/b2/cat.gif?mp4=..%2Fevil",
      "https://static.klipy.com/ii/a1/b2/cat.gif?mp4=dir/clip",
      "https://static.klipy.com/ii/a1/b2/cat.gif?mp4=foo%252Fbar",
      "https://static.klipy.com/ii/a1/b2/cat.gif?mp4=clip%0Ainjected",
      "https://static.klipy.com/ii/a1/b2/cat.gif?mp4=clip%00null",
      "https://static.klipy.com/ii/a1/b2/cat.gif?mp4=",
      "https://static.klipy.com/ii/a1/b2/cat.gif?mp4=.hidden",
      "https://static.klipy.com/ii/a1/b2/cat.gif?mp4=clip..name",
      "https://static.klipy.com/ii/a1/b2/cat.mp4?mp4=../evil",
      "https://static.klipy.com/ii/a1/b2/cat.gif?mp4=good&mp4=../evil"
    ])
  func rejectsCraftedKlipyMP4Parameters(_ raw: String) throws {
    let url = try requireURL(raw)
    #expect(ExternalGif(url: url) == nil)
    #expect(ExternalMediaURLPolicy.validatedKlipyInlineImageURL(for: url) == nil)
    #expect(!ExternalMediaSite.isGifHost(url))
    #if os(iOS)
      let klipyAllowed = NativeFeedRowSupport.ExternalMediaSettings(consents: [.klipy: .allow])
      #expect(klipyAllowed.treatment(for: url) == .link)
    #endif
  }

  @Test(
    "Malformed Tenor and GIPHY path segments are rejected without constructing media URLs",
    arguments: [
      "https://media.tenor.com/..%2Fevil/cat.gif",
      "https://media.tenor.com/a/cat.gif",
      "https://media.tenor.com/abc%20def/cat.gif",
      "https://media.tenor.com/abc!def/cat.gif",
      "https://tenor.com/",
      "https://media.giphy.com/media/..%2Fevil/giphy.gif",
      "https://media.giphy.com/media/ab/giphy.gif",
      "https://giphy.com/gifs/happy-cat-bad!id",
      "https://giphy.com/embed/..%2Fsecret",
      "https://giphy.com/embed/ab"
    ])
  func rejectsMalformedTenorAndGiphyPaths(_ raw: String) throws {
    let url = try requireURL(raw)
    #expect(ExternalGif(url: url) == nil)
  }

  // MARK: - Valid provider URLs

  @Test("Valid HTTPS Klipy, Tenor, and GIPHY URLs resolve and preserve aspect ratios")
  func validGifURLsContinueToWork() throws {
    let klipyMP4Query = try requireURL("https://static.klipy.com/ii/a1/b2/cat.gif?ww=300&hh=600&mp4=catvideo")
    let klipyGif = try #require(ExternalGif(url: klipyMP4Query))
    #expect(klipyGif.source == .klipy)
    #expect(klipyGif.videoURL.absoluteString == "https://static.klipy.com/ii/a1/b2/catvideo.mp4")
    #expect(klipyGif.aspectRatio == 0.5)
    #expect(ExternalMediaSite.isGifHost(klipyMP4Query))

    let legacyKlipyMP4 = try requireURL("https://static.klipy.com/ii/a1/b2/cat.mp4")
    #expect(ExternalGif(url: legacyKlipyMP4)?.videoURL == legacyKlipyMP4)

    let legacyKlipyM4V = try requireURL("https://static.klipy.com/ii/a1/b2/cat.m4v")
    #expect(ExternalGif(url: legacyKlipyM4V)?.videoURL == legacyKlipyM4V)

    let legacyKlipyGif = try requireURL("https://static.klipy.com/ii/a1/b2/cat.gif?ww=400&hh=200")
    #expect(ExternalGif(url: legacyKlipyGif) == nil)
    #expect(ExternalMediaURLPolicy.validatedKlipyInlineImageURL(for: legacyKlipyGif) == legacyKlipyGif)
    #expect(ExternalMediaSite.isGifHost(legacyKlipyGif))

    let tenorURL = try requireURL("https://media.tenor.com/abc123AAAAC/cat.gif?ww=480&hh=270")
    let tenorGif = try #require(ExternalGif(url: tenorURL))
    #expect(tenorGif.source == .tenor)
    #expect(tenorGif.videoURL.absoluteString == "https://media.tenor.com/abc123AAAPo/video.mp4")
    #expect(abs(tenorGif.aspectRatio - 480.0 / 270.0) < 0.0001)

    let giphyURL = try requireURL("https://media.giphy.com/media/abc123/giphy.gif")
    let giphyGif = try #require(ExternalGif(url: giphyURL))
    #expect(giphyGif.source == .giphy)
    #expect(giphyGif.videoURL.absoluteString == "https://media.giphy.com/media/abc123/giphy.mp4")
  }

  @Test("Feed, search, and chat share consistent whole-domain provider classification")
  func sharedProviderClassificationParity() throws {
    let cases: [(String, ExternalMediaProvider)] = [
      ("https://youtube.com/shorts/example", .youtubeShorts),
      ("https://youtu.be/dQw4w9WgXcQ", .youtube),
      ("https://static.klipy.com/ii/a1/b2/cat.gif", .klipy),
      ("https://media.tenor.com./abc123AAAAC/cat.gif", .tenor),
      ("https://media.giphy.com/media/abc123/giphy.gif", .giphy),
      ("https://flic.kr/p/example", .flickr),
      ("https://music.apple.com/us/album/example/123", .appleMusic)
    ]
    for (raw, expected) in cases {
      let url = try requireURL(raw)
      #expect(ExternalMediaURLPolicy.provider(for: url) == expected)
      #expect(ExternalMediaSite.provider(for: url) == expected)
      #expect(TrendingTopicExternalMediaPolicy.provider(for: url) == expected)
    }
  }
}

private final class HeadContentLengthStubProtocol: URLProtocol, @unchecked Sendable {
  private struct State {
    var statusCode = 200
    var contentLength = 0
    var requests: [URLRequest] = []
  }

  private static let lock = NSLock()
  nonisolated(unsafe) private static var state = State()

  static func configure(statusCode: Int, contentLength: Int) {
    lock.withLock {
      state = State(statusCode: statusCode, contentLength: contentLength, requests: [])
    }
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
    let (statusCode, contentLength) = Self.lock.withLock { () -> (Int, Int) in
      Self.state.requests.append(request)
      return (Self.state.statusCode, Self.state.contentLength)
    }
    let headers = [
      "Content-Type": "video/mp4",
      "Content-Length": String(contentLength)
    ]
    guard
      let response = HTTPURLResponse(
        url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: headers
      )
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

@Suite("External media hardened fetch policy", .serialized)
struct ExternalMediaHardenedFetchPolicyTests {
  @Test("Automatic inline image and HEAD validation policies enforce HTTPS and zero redirects")
  func strictNoRedirectPolicies() {
    let autoImage = ExternalMediaURLPolicy.imageFetchPolicy(allowsRedirects: false)
    #expect(autoImage.allowedSchemes == ["https"])
    #expect(autoImage.maximumRedirects == 0)
    #expect(autoImage.httpMethod == "GET")

    let headPolicy = ExternalMediaURLPolicy.headValidationFetchPolicy
    #expect(headPolicy.allowedSchemes == ["https"])
    #expect(headPolicy.maximumRedirects == 0)
    #expect(headPolicy.oversizeBehavior == .truncate)
    #expect(headPolicy.httpMethod == "HEAD")
  }

  @Test("HEAD validation uses HEAD method, returns status codes, and refuses redirects")
  func headValidationRefusesRedirects() async throws {
    HardenedCallerStubProtocol.reset()
    let redirectURL = try #require(URL(string: "https://media.tenor.com/abc123AAAPo/video.mp4"))
    HardenedCallerStubProtocol.install(
      urlPrefix: redirectURL.absoluteString,
      plan: .redirect(status: 302, location: "https://attacker.example/video.mp4")
    )
    let fetcher = makeStubFetcher()
    await #expect(throws: HardenedFetchError.tooManyRedirects) {
      _ = try await ExternalMediaURLPolicy.validateDerivedVideoExists(at: redirectURL, fetcher: fetcher)
    }
    let recorded = HardenedCallerStubProtocol.recordedRequests()
    #expect(recorded.count == 1)
    #expect(recorded.first?.httpMethod == "HEAD")

    let okURL = try #require(URL(string: "https://media.tenor.com/valid123AAAPo/video.mp4"))
    HardenedCallerStubProtocol.install(
      urlPrefix: okURL.absoluteString,
      plan: .body(status: 200, mime: "video/mp4", data: Data())
    )
    let okStatus = try await ExternalMediaURLPolicy.validateDerivedVideoExists(at: okURL, fetcher: fetcher)
    #expect(okStatus == 200)

    let missingURL = try #require(URL(string: "https://media.tenor.com/missingAAAPo/video.mp4"))
    HardenedCallerStubProtocol.install(
      urlPrefix: missingURL.absoluteString,
      plan: .body(status: 404, mime: "text/plain", data: Data())
    )
    let missingStatus = try await ExternalMediaURLPolicy.validateDerivedVideoExists(at: missingURL, fetcher: fetcher)
    #expect(missingStatus == 404)
  }

  @Test("HEAD validation accepts 200 response declaring multi-megabyte Content-Length")
  func headValidationAcceptsLargeDeclaredContentLength() async throws {
    HeadContentLengthStubProtocol.configure(statusCode: 200, contentLength: 5 * 1_048_576)
    let fetcher = HardenedURLFetcher(
      protocolClasses: [HeadContentLengthStubProtocol.self],
      resolver: { _ in
        if let ipv4 = WebFetchURLPolicy.IPv4Address("93.184.216.34") { return [.v4(ipv4)] }
        return []
      },
      peerObserver: { _ in [HardenedFetchPeer(isProxyConnection: false, remoteAddress: "93.184.216.34")] },
      metricsTimeout: 0.5
    )
    let videoURL = try #require(URL(string: "https://media.tenor.com/largevideoAAAPo/video.mp4"))
    let statusCode = try await ExternalMediaURLPolicy.validateDerivedVideoExists(at: videoURL, fetcher: fetcher)
    #expect(statusCode == 200)
    let recorded = HeadContentLengthStubProtocol.recordedRequests()
    #expect(recorded.count == 1)
    #expect(recorded.first?.httpMethod == "HEAD")
  }
}
