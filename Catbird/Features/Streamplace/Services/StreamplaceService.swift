import AVFoundation
import Foundation
import Observation
import OSLog
import Petrel
import PetrelCatbird

@Observable
final class StreamplaceService {
  private static let logger = Logger(subsystem: "blue.catbird", category: "StreamplaceService")
  private var pdsClient: ATProtoClient?
  private let authenticatedClient: ATProtoClient

  private(set) var videos: [VideoRecord] = []
  private(set) var isLoading = false
  private(set) var hasMore = true
  private(set) var errorMessage: String?
  private(set) var loadError: Error?
  private var cursor: String?

  // Thumbnail cache — lives in the service, not the view
  private(set) var thumbnails: [String: CGImage] = [:]
  private var thumbnailTasks: [String: Task<Void, Never>] = [:]

  struct VideoRecord: Identifiable, Equatable {
    let id: String
    let uri: String
    let video: PlaceStreamVideo
    var hlsURL: URL {
      var components = URLComponents(string: "https://vod-beta.stream.place/xrpc/place.stream.playback.getVideoPlaylist")!
      components.queryItems = [URLQueryItem(name: "uri", value: uri)]
      return components.url!
    }
    var formattedDuration: String {
      formattedDuration(locale: .current)
    }

    func formattedDuration(locale: Locale) -> String {
      let totalSeconds = max(0, (video.duration ?? 0) / 1_000_000_000)
      let allowed: Set<Duration.UnitsFormatStyle.Unit> = totalSeconds >= 3600 ? [.hours, .minutes] : [.minutes, .seconds]
      return Duration.seconds(totalSeconds).formatted(
        Duration.UnitsFormatStyle(allowedUnits: allowed, width: .narrow).locale(locale)
      )
    }

    static func == (lhs: VideoRecord, rhs: VideoRecord) -> Bool {
      lhs.id == rhs.id
    }
  }

  init(client: ATProtoClient) {
    self.authenticatedClient = client
  }

  /// Resolves the DID to a PDS URL and creates an unauthenticated client for direct PDS access.
  private func getOrCreatePDSClient(forDID did: String) async throws -> ATProtoClient {
    if let existing = pdsClient { return existing }
    let pdsURL = try await authenticatedClient.resolveDIDToPDSURL(did: did)
    let client = await ATProtoClient(baseURL: pdsURL)
    Self.logger.info("Created unauthenticated PDS client for \(pdsURL.absoluteString)")
    pdsClient = client
    return client
  }

  func loadVideos(forDID did: String) async {
    guard !isLoading else { return }
    isLoading = true
    errorMessage = nil
    loadError = nil
    defer { isLoading = false }

    do {
      let client = try await getOrCreatePDSClient(forDID: did)
      let params = ComAtprotoRepoListRecords.Parameters(
        repo: try ATIdentifier(string: did),
        collection: #nsid("place.stream.video"),
        limit: 50,
        cursor: cursor,
        reverse: true
      )
      let (_, output) = try await client.com.atproto.repo.listRecords(input: params)
      guard let output else {
        errorMessage = String(
          localized: "Couldn’t load videos. Try again.",
          comment: "Error message when loading Streamplace videos returns an empty response"
        )
        return
      }

      let newVideos = output.records.compactMap { record -> VideoRecord? in
        guard let video = record.value.decoded(PlaceStreamVideo.self) else {
          return nil
        }
        return VideoRecord(id: record.uri.uriString(), uri: record.uri.uriString(), video: video)
      }

      if cursor == nil {
        videos = newVideos
      } else {
        videos.append(contentsOf: newVideos)
      }

      cursor = output.cursor
      hasMore = output.cursor != nil

      for video in newVideos {
        requestThumbnail(for: video)
      }
    } catch {
      if !Task.isCancelled && !error.isCancellation {
        loadError = error
        errorMessage = UserFacingError.message(for: error, action: "load videos")
          ?? String(
            localized: "Couldn’t load videos. Try again.",
            comment: "Fallback error message when loading Streamplace videos fails"
          )
      }
      Self.logger.error("Failed to load videos for \(did): \(error.localizedDescription)")
    }
  }

  func requestThumbnail(for video: VideoRecord) {
    guard thumbnails[video.id] == nil, thumbnailTasks[video.id] == nil else { return }

    thumbnailTasks[video.id] = Task.detached(priority: .utility) { [weak self] in
      let image = await Self.generateThumbnail(for: video)
      await MainActor.run {
        self?.thumbnailTasks[video.id] = nil
        if let image {
          self?.thumbnails[video.id] = image
        }
      }
    }
  }

  func hasVideos(forDID did: String) async -> Bool {
    do {
      let client = try await getOrCreatePDSClient(forDID: did)
      let params = ComAtprotoRepoListRecords.Parameters(
        repo: try ATIdentifier(string: did),
        collection: #nsid("place.stream.video"),
        limit: 1,
        cursor: nil,
        reverse: nil
      )
      let (_, output) = try await client.com.atproto.repo.listRecords(input: params)
      return (output?.records.count ?? 0) > 0
    } catch {
      return false
    }
  }

  func reset() {
    videos = []
    cursor = nil
    hasMore = true
    isLoading = false
    errorMessage = nil
    loadError = nil
    pdsClient = nil
    for task in thumbnailTasks.values { task.cancel() }
    thumbnailTasks.removeAll()
    thumbnails.removeAll()
  }

  // MARK: - Thumbnail Generation
  //
  // AVAssetImageGenerator can't seek into Streamplace HLS streams because the
  // init segment is served by a separate XRPC endpoint and the playlists for
  // long videos are massive.
  //
  // Instead: fetch the init segment + a mid-video data segment directly from
  // the CDN, combine into a minimal MP4 fragment, extract a frame from that.

  private static let thumbnailPlaylistMaxBytes = 4 * 1_024 * 1_024
  private static let thumbnailInitSegmentMaxBytes = 2 * 1_024 * 1_024
  private static let thumbnailMediaSegmentMaxBytes = 8 * 1_024 * 1_024
  private static let thumbnailFetchTimeout: TimeInterval = 15
  /// CDNs redirect. Every hop is checked again, so a redirect to a private address fails.
  private static let thumbnailMaxRedirects = 3

  private struct HLSSegment {
    let url: URL
    let length: Int
    let offset: Int
  }

  private static func parseHLSSegments(from playlist: String) -> [HLSSegment] {
    var segments: [HLSSegment] = []
    var pendingByteRange: (length: Int, offset: Int)?

    for rawLine in playlist.components(separatedBy: "\n") {
      let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
      if line.hasPrefix("#EXT-X-BYTERANGE:") {
        let range = line.replacingOccurrences(of: "#EXT-X-BYTERANGE:", with: "")
        let parts = range.split(separator: "@")
        if parts.count == 2,
          let length = Int(parts[0]),
          let offset = Int(parts[1]),
          length > 0,
          offset >= 0
        {
          pendingByteRange = (length, offset)
        }
      } else if line.hasPrefix("https://"),
        let byteRange = pendingByteRange,
        let segmentURL = URL(string: line)
      {
        segments.append(HLSSegment(url: segmentURL, length: byteRange.length, offset: byteRange.offset))
        pendingByteRange = nil
      }
    }
    return segments
  }

  static func fetchThumbnailFragment(
    forURI uri: String,
    fetcher: HardenedURLFetcher = .shared
  ) async throws -> Data? {
    let encodedURI = uri.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? uri
    guard
      let playlistURL = URL(
        string: "https://vod-beta.stream.place/xrpc/place.stream.playback.getVideoPlaylist?uri=\(encodedURI)&track=1"
      ),
      let initURL = URL(
        string: "https://vod-beta.stream.place/xrpc/place.stream.playback.getInitSegment?uri=\(encodedURI)&track=1"
      )
    else {
      return nil
    }

    let playlistPolicy = HardenedFetchPolicy(
      allowedSchemes: ["https"],
      maximumRedirects: thumbnailMaxRedirects,
      maximumBytes: thumbnailPlaylistMaxBytes,
      oversizeBehavior: .fail,
      totalTimeout: thumbnailFetchTimeout
    )
    let playlistResult = try await fetcher.fetch(playlistURL, policy: playlistPolicy)
    guard let playlist = String(data: playlistResult.data, encoding: .utf8) else { return nil }

    let segments = parseHLSSegments(from: playlist)
    guard !segments.isEmpty else { return nil }

    let segment = segments[segments.count / 2]
    guard segment.length <= thumbnailMediaSegmentMaxBytes else { return nil }
    let (endByte, overflow) = segment.offset.addingReportingOverflow(segment.length - 1)
    guard !overflow else { return nil }

    let initPolicy = HardenedFetchPolicy(
      allowedSchemes: ["https"],
      maximumRedirects: thumbnailMaxRedirects,
      maximumBytes: thumbnailInitSegmentMaxBytes,
      oversizeBehavior: .fail,
      totalTimeout: thumbnailFetchTimeout
    )
    let initResult = try await fetcher.fetch(initURL, policy: initPolicy)

    let segmentPolicy = HardenedFetchPolicy(
      allowedSchemes: ["https"],
      maximumRedirects: thumbnailMaxRedirects,
      maximumBytes: thumbnailMediaSegmentMaxBytes,
      oversizeBehavior: .fail,
      totalTimeout: thumbnailFetchTimeout,
      headers: ["Range": "bytes=\(segment.offset)-\(endByte)"]
    )
    let segmentResult = try await fetcher.fetch(segment.url, policy: segmentPolicy)

    var combined = Data(capacity: initResult.data.count + segmentResult.data.count)
    combined.append(initResult.data)
    combined.append(segmentResult.data)
    return combined
  }

  static func generateThumbnail(
    for video: VideoRecord,
    fetcher: HardenedURLFetcher = .shared
  ) async -> CGImage? {
    logger.info("Thumbnail: starting for '\(video.video.title.prefix(40))'")

    do {
      guard let combined = try await fetchThumbnailFragment(forURI: video.uri, fetcher: fetcher) else {
        logger.warning("Thumbnail: no valid segments found in playlist for '\(video.video.title.prefix(30))'")
        return nil
      }

      let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("sp_thumb_\(UUID().uuidString).mp4")
      try combined.write(to: tempURL)
      defer { try? FileManager.default.removeItem(at: tempURL) }

      let asset = AVURLAsset(url: tempURL)
      let generator = AVAssetImageGenerator(asset: asset)
      generator.appliesPreferredTrackTransform = true
      generator.maximumSize = CGSize(width: 640, height: 360)
      generator.requestedTimeToleranceBefore = .positiveInfinity
      generator.requestedTimeToleranceAfter = .positiveInfinity

      let (cgImage, _) = try await generator.image(at: .zero)
      logger.info("Thumbnail: success for '\(video.video.title.prefix(40))' (\(cgImage.width)x\(cgImage.height))")
      return cgImage
    } catch {
      logger.warning("Thumbnail: failed for '\(video.video.title.prefix(40))': \(error.localizedDescription)")
      return nil
    }
  }
}
