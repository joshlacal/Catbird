//
//  CatbirdHLSManifestPrioritizerTests.swift
//  CatbirdTests
//

import AVFoundation
import Foundation
import Testing

@testable import Catbird

extension HLSNetworkPathSnapshot {
  fileprivate static let unconstrainedWiFi = HLSNetworkPathSnapshot(
    status: .satisfied,
    isConstrained: false,
    usesWifi: true
  )
}

@Suite("CatbirdHLSManifestPrioritizer")
struct CatbirdHLSManifestPrioritizerTests {
  private static let bskyPlaylistURL = URL(
    string: "https://video.bsky.app/watch/did%3Aplc%3Aexample123/bafkreitestcid/playlist.m3u8"
  )!

  private static let multiVariantManifest = """
    #EXTM3U
    #EXT-X-VERSION:6
    #EXT-X-INDEPENDENT-SEGMENTS
    #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio-aac",NAME="English",DEFAULT=YES,AUTOSELECT=YES,URI="audio/index.m3u8"
    #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English",LANGUAGE="en",URI="subs/en.m3u8"
    #EXT-X-STREAM-INF:BANDWIDTH=650000,RESOLUTION=480x270,CODECS="avc1.4d4015,mp4a.40.2",AUDIO="audio-aac",SUBTITLES="subs"
    270p/video.m3u8
    #EXT-X-STREAM-INF:BANDWIDTH=1800000,RESOLUTION=1280x720,CODECS="avc1.4d401f,mp4a.40.2",AUDIO="audio-aac",SUBTITLES="subs"
    720p/video.m3u8
    #EXT-X-STREAM-INF:BANDWIDTH=3800000,RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2",AUDIO="audio-aac",SUBTITLES="subs"
    1080p/video.m3u8
    #EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=120000,URI="iframe/index.m3u8"
    """

  @Test("Sorts multi-variant master playlist descending by BANDWIDTH while preserving headers and EXT-X-MEDIA groups")
  func sortsDescendingByBandwidthAndPreservesGroupsAndHeaders() throws {
    let rewritten = try #require(
      CatbirdHLSManifestRewriter.prioritize(Self.multiVariantManifest)
    )
    let lines = rewritten.split(separator: "\n").map(String.init)

    #expect(lines[0] == "#EXTM3U")
    #expect(lines[1] == "#EXT-X-VERSION:6")
    #expect(lines[2] == "#EXT-X-INDEPENDENT-SEGMENTS")
    #expect(lines[3].contains(#"#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio-aac""#))
    #expect(lines[4].contains(#"#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs""#))

    let variantURIs = lines.filter { $0.hasSuffix("/video.m3u8") }
    #expect(variantURIs == ["1080p/video.m3u8", "720p/video.m3u8", "270p/video.m3u8"])

    // Verify paired #EXT-X-STREAM-INF lines moved together with their URI lines and kept AUDIO/SUBTITLES bindings.
    let firstStreamIndex = try #require(lines.firstIndex { $0.hasPrefix("#EXT-X-STREAM-INF:") })
    #expect(lines[firstStreamIndex].contains("BANDWIDTH=3800000"))
    #expect(lines[firstStreamIndex].contains(#"AUDIO="audio-aac""#))
    #expect(lines[firstStreamIndex].contains(#"SUBTITLES="subs""#))
    #expect(lines[firstStreamIndex + 1] == "1080p/video.m3u8")

    #expect(lines.last == #"#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=120000,URI="iframe/index.m3u8""#)
  }

  @Test("Prefers AVERAGE-BANDWIDTH over peak BANDWIDTH when sorting variants")
  func prefersAverageBandwidthOverPeakBandwidth() throws {
    let manifest = """
      #EXTM3U
      #EXT-X-VERSION:3
      #EXT-X-STREAM-INF:BANDWIDTH=3500000,AVERAGE-BANDWIDTH=1900000,RESOLUTION=1280x720
      spiky-720p/video.m3u8
      #EXT-X-STREAM-INF:BANDWIDTH=3000000,AVERAGE-BANDWIDTH=2600000,RESOLUTION=1920x1080
      steady-1080p/video.m3u8
      #EXT-X-STREAM-INF:BANDWIDTH=2200000,RESOLUTION=960x540
      no-avg-540p/video.m3u8
      """

    let rewritten = try #require(CatbirdHLSManifestRewriter.prioritize(manifest))
    let variantURIs =
      rewritten
      .split(separator: "\n")
      .map(String.init)
      .filter { $0.hasSuffix("/video.m3u8") }

    // Effective bitrates: steady-1080p (2,600,000) > no-avg-540p (2,200,000) > spiky-720p (1,900,000).
    #expect(variantURIs == ["steady-1080p/video.m3u8", "no-avg-540p/video.m3u8", "spiky-720p/video.m3u8"])
  }

  @Test("Resolves relative variant and EXT-X-MEDIA URIs against the master playlist base URL")
  func resolvesRelativeURIsAgainstBaseURL() throws {
    let rewritten = try #require(
      CatbirdHLSManifestRewriter.prioritize(
        Self.multiVariantManifest,
        resolvingRelativeTo: Self.bskyPlaylistURL
      )
    )
    let lines = rewritten.split(separator: "\n").map(String.init)
    let expectedPrefix = "https://video.bsky.app/watch/did%3Aplc%3Aexample123/bafkreitestcid/"

    #expect(lines.contains { $0.contains(#"URI="\#(expectedPrefix)audio/index.m3u8""#) })
    #expect(lines.contains { $0.contains(#"URI="\#(expectedPrefix)subs/en.m3u8""#) })
    #expect(lines.contains { $0.contains(#"URI="\#(expectedPrefix)iframe/index.m3u8""#) })
    #expect(lines.contains("\(expectedPrefix)1080p/video.m3u8"))
    #expect(lines.contains("\(expectedPrefix)720p/video.m3u8"))
    #expect(lines.contains("\(expectedPrefix)270p/video.m3u8"))
  }

  @Test(
    "Returns nil for malformed or unrecognized playlists to trigger transparent fallback",
    arguments: [
      // Missing #EXTM3U header
      """
      #EXT-X-STREAM-INF:BANDWIDTH=2000000
      720p/video.m3u8
      """,
      // Media playlist (not a master playlist)
      """
      #EXTM3U
      #EXT-X-TARGETDURATION:4
      #EXTINF:4.0,
      segment0.ts
      """,
      // Dangling STREAM-INF without following URI line
      """
      #EXTM3U
      #EXT-X-STREAM-INF:BANDWIDTH=2000000
      """,
      // Consecutive STREAM-INF missing a URI between them
      """
      #EXTM3U
      #EXT-X-STREAM-INF:BANDWIDTH=1000000
      #EXT-X-STREAM-INF:BANDWIDTH=2000000
      720p/video.m3u8
      """,
      // Missing BANDWIDTH attribute
      """
      #EXTM3U
      #EXT-X-STREAM-INF:RESOLUTION=1280x720
      720p/video.m3u8
      """,
      // Non-numeric BANDWIDTH
      """
      #EXTM3U
      #EXT-X-STREAM-INF:BANDWIDTH=high
      720p/video.m3u8
      """,
      // Unclosed quote in attribute list
      """
      #EXTM3U
      #EXT-X-STREAM-INF:BANDWIDTH=2000000,CODECS="avc1.4d401f
      720p/video.m3u8
      """,
      // Unrecognized #EXT-X- directive
      """
      #EXTM3U
      #EXT-X-UNSUPPORTED-CUSTOM-DIRECTIVE:FOO=BAR
      #EXT-X-STREAM-INF:BANDWIDTH=2000000
      720p/video.m3u8
      """,
      // Empty playlist
      ""
    ])
  func rejectsMalformedOrUnrecognizedPlaylists(rawPlaylist: String) {
    #expect(CatbirdHLSManifestRewriter.prioritize(rawPlaylist) == nil)
  }

  @Test("Gates activation strictly on unconstrained Wi-Fi, wired Ethernet, or unconstrained cellular paths")
  func gatesActivationOnNWPathSnapshot() {
    let unconstrainedWiFi = HLSNetworkPathSnapshot(status: .satisfied, isConstrained: false, usesWifi: true)
    let unconstrainedWired = HLSNetworkPathSnapshot(status: .satisfied, isConstrained: false, usesWiredEthernet: true)
    let unconstrainedCellular = HLSNetworkPathSnapshot(
      status: .satisfied,
      isConstrained: false,
      isExpensive: true,
      usesCellular: true
    )
    let constrainedCellular = HLSNetworkPathSnapshot(
      status: .satisfied,
      isConstrained: true,
      isExpensive: true,
      usesCellular: true
    )
    let constrainedWiFi = HLSNetworkPathSnapshot(status: .satisfied, isConstrained: true, usesWifi: true)
    let offline = HLSNetworkPathSnapshot(status: .unsatisfied, isConstrained: false, usesWifi: true)

    #expect(unconstrainedWiFi.shouldPrioritizeHighestBitrate)
    #expect(unconstrainedWired.shouldPrioritizeHighestBitrate)
    #expect(unconstrainedCellular.shouldPrioritizeHighestBitrate)
    #expect(!constrainedCellular.shouldPrioritizeHighestBitrate)
    #expect(!constrainedWiFi.shouldPrioritizeHighestBitrate)
    #expect(!offline.shouldPrioritizeHighestBitrate)
  }

  @Test("Rewrites eligible video.bsky.app HLS assets only when network path is unconstrained")
  func makeAssetRespectsNetworkPathAndURLHost() {
    let prioritizer = CatbirdHLSManifestPrioritizer(
      startMonitoring: false,
      initialPath: .unconstrainedWiFi
    )

    let prioritizedAsset = prioritizer.makeAsset(for: Self.bskyPlaylistURL)
    #expect(prioritizedAsset.url.scheme == CatbirdHLSManifestPrioritizer.customHTTPSScheme)
    #expect(CatbirdHLSManifestPrioritizer.originalURL(from: prioritizedAsset.url) == Self.bskyPlaylistURL)

    // Non-Bluesky / non-HLS URL stays unmodified even on Wi-Fi.
    let tenorURL = URL(string: "https://media.tenor.com/abc/clip.mp4")!
    let tenorAsset = prioritizer.makeAsset(for: tenorURL)
    #expect(tenorAsset.url == tenorURL)

    // Constrained path (Low Data Mode) falls back to the unmodified original HTTPS URL.
    prioritizer.updatePathSnapshot(
      HLSNetworkPathSnapshot(status: .satisfied, isConstrained: true, usesCellular: true)
    )
    let constrainedAsset = prioritizer.makeAsset(for: Self.bskyPlaylistURL)
    #expect(constrainedAsset.url == Self.bskyPlaylistURL)
  }

  @Test("Fetches, prioritizes, and caches valid multivariant playlists without duplicate network calls")
  func fetchAndPrioritizeCachesValidManifest() async throws {
    let fetchCounter = CounterBox()
    let validData = Data(Self.multiVariantManifest.utf8)

    let prioritizer = CatbirdHLSManifestPrioritizer(
      startMonitoring: false,
      initialPath: .unconstrainedWiFi,
      fetcher: { url in
        fetchCounter.increment()
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        return (validData, response)
      }
    )

    let firstOutcome = await prioritizer.fetchAndPrioritizeManifest(for: Self.bskyPlaylistURL)
    guard case .prioritized(let firstData, let resolvedURL) = firstOutcome else {
      Issue.record("Expected prioritized outcome for valid multivariant playlist")
      return
    }
    #expect(resolvedURL == Self.bskyPlaylistURL)
    let rewrittenText = try #require(String(data: firstData, encoding: .utf8))
    let firstVariantLine = try #require(
      rewrittenText.split(separator: "\n").map(String.init).first { $0.contains("video.m3u8") }
    )
    #expect(firstVariantLine.hasSuffix("/1080p/video.m3u8"))
    #expect(fetchCounter.count == 1)

    let secondOutcome = await prioritizer.fetchAndPrioritizeManifest(for: Self.bskyPlaylistURL)
    #expect(secondOutcome == firstOutcome)
    #expect(fetchCounter.count == 1)
  }

  @Test("Falls back transparently on HTTP errors, malformed payloads, and constrained network paths")
  func fetchFallsBackOnHTTPErrorsMalformedAndConstrainedPaths() async {
    let errorPrioritizer = CatbirdHLSManifestPrioritizer(
      startMonitoring: false,
      initialPath: .unconstrainedWiFi,
      fetcher: { url in
        let response = HTTPURLResponse(url: url, statusCode: 503, httpVersion: "HTTP/1.1", headerFields: nil)!
        return (Data("service unavailable".utf8), response)
      }
    )
    let errorOutcome = await errorPrioritizer.fetchAndPrioritizeManifest(for: Self.bskyPlaylistURL)
    #expect(errorOutcome == .fallback(originalURL: Self.bskyPlaylistURL))

    let malformedPrioritizer = CatbirdHLSManifestPrioritizer(
      startMonitoring: false,
      initialPath: .unconstrainedWiFi,
      fetcher: { url in
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        return (Data("<html>not a playlist</html>".utf8), response)
      }
    )
    let malformedOutcome = await malformedPrioritizer.fetchAndPrioritizeManifest(for: Self.bskyPlaylistURL)
    #expect(malformedOutcome == .fallback(originalURL: Self.bskyPlaylistURL))

    let constrainedCounter = CounterBox()
    let validData = Data(Self.multiVariantManifest.utf8)
    let constrainedPrioritizer = CatbirdHLSManifestPrioritizer(
      startMonitoring: false,
      initialPath: HLSNetworkPathSnapshot(status: .satisfied, isConstrained: true, usesCellular: true),
      fetcher: { url in
        constrainedCounter.increment()
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (validData, response)
      }
    )
    let constrainedOutcome = await constrainedPrioritizer.fetchAndPrioritizeManifest(for: Self.bskyPlaylistURL)
    #expect(constrainedOutcome == .fallback(originalURL: Self.bskyPlaylistURL))
    #expect(constrainedCounter.count == 0)
  }
}

private final class CounterBox: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0

  var count: Int {
    lock.withLock { value }
  }

  func increment() {
    lock.withLock { value += 1 }
  }
}
