import Foundation
import Petrel

// MARK: - Trend Topic Preview Candidates

/// Moderated preview candidates that Nest picks for trend feeds (`blue.catbird.trends.getTopicPreviews`).
///
/// Nest reads each trend feed once for every viewer, drops posts that carry labels from Bluesky's
/// moderation service or Catbird's own labelers, drops replies, quotes and spam-labeled authors,
/// and returns at most eight post URIs per feed with image and video posts first. The app still
/// hydrates those URIs under the viewer's own session and runs `TrendingTopicPreviewPolicy`, so
/// blocks, mutes, muted words and the viewer's subscribed labelers apply exactly as before.
enum TrendTopicPreviewCandidates {
  static let endpoint = "blue.catbird.trends.getTopicPreviews"
  static let maxFeedsPerRequest = 25
  static let maxCandidatesPerFeed = 10

  /// What Nest returned for one requested feed.
  enum Outcome: Equatable, Sendable {
    /// Nest checked the feed; these post URIs are its candidates in rank order (possibly none).
    case candidates([String])
    /// Nest could not finish the feed's read or a moderation check; the app keeps its own path.
    case unavailable
  }

  enum FetchError: Error, Equatable {
    case http(Int)
  }

  /// One trend link and the feed URI Nest knows it by.
  struct Request: Equatable, Sendable {
    let link: String
    let feed: String
  }

  /// A trend Nest checked, with its candidate post URIs in rank order.
  struct ServedLink: Equatable, Sendable {
    let link: String
    let uris: [String]
  }

  private struct OutputPost: Decodable {
    let uri: String
  }

  private struct OutputPreview: Decodable {
    let feed: String
    let status: String
    let posts: [OutputPost]
  }

  private struct Output: Decodable {
    let previews: [OutputPreview]
  }

  /// The feed URI Nest serves for a trend link, or nil when Nest does not serve that link.
  ///
  /// Localized trends are their `at://did:web:intel.catbird.blue/…/trend-<id>` feed URI already.
  /// Global trends are `bsky.app` links and only Bluesky's own trending feeds are served.
  static func requestFeedURI(for link: String) -> String? {
    if ClusterTrendItem.parseTrendFeedURI(link) != nil {
      let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed == link ? link : nil
    }
    guard let uri = TrendingTopicPreviewPolicy.feedURI(for: link) else { return nil }
    let raw = uri.uriString()
    let prefix = "at://\(TrendingTopicPreviewPolicy.trendingDID)/app.bsky.feed.generator/"
    guard raw.hasPrefix(prefix), raw.count > prefix.count else { return nil }
    return raw
  }

  /// Decodes Nest's answer, keeping only feeds that were asked for. A feed Nest left out counts as unavailable.
  static func outcomes(from data: Data, requestedFeeds: [String]) throws -> [String: Outcome] {
    let output = try JSONDecoder().decode(Output.self, from: data)
    let requested = Set(requestedFeeds)
    var result: [String: Outcome] = [:]
    for feed in requestedFeeds {
      result[feed] = .unavailable
    }
    for preview in output.previews where requested.contains(preview.feed) {
      guard preview.status == "ok" else {
        result[preview.feed] = .unavailable
        continue
      }
      var seen = Set<String>()
      var uris: [String] = []
      for post in preview.posts {
        let raw = post.uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.hasPrefix("at://"), (try? ATProtocolURI(uriString: raw)) != nil,
          seen.insert(raw).inserted
        else { continue }
        uris.append(raw)
        if uris.count == maxCandidatesPerFeed { break }
      }
      result[preview.feed] = .candidates(uris)
    }
    return result
  }

  /// The requested trends Nest served, in request order. Unavailable or missing feeds are left out
  /// so the app reads those trends itself.
  static func servedLinks(_ requests: [Request], outcomes: [String: Outcome]) -> [ServedLink] {
    requests.compactMap { request in
      guard case .candidates(let uris) = outcomes[request.feed] else { return nil }
      return ServedLink(link: request.link, uris: uris)
    }
  }

  /// Asks Nest for candidates for up to `maxFeedsPerRequest` feeds in one request.
  static func fetch(feeds: [String], client: ATProtoClient) async throws -> [String: Outcome] {
    let bounded = Array(feeds.prefix(maxFeedsPerRequest))
    guard !bounded.isEmpty else { return [:] }
    let nestDID = CatbirdGatewayConfiguration.current.serviceDID
    await client.setServiceDID(nestDID, for: endpoint)
    let network = await client.networkService
    let request = try await network.createURLRequest(
      endpoint: endpoint,
      method: "GET",
      headers: ["Accept": "application/json"],
      body: nil,
      queryItems: bounded.map { URLQueryItem(name: "feeds", value: $0) }
    )
    let serviceDID = await network.getServiceDID(for: endpoint) ?? nestDID
    let (data, response) = try await network.performRequestReturningHTTPErrorResponses(
      request,
      skipTokenRefresh: false,
      additionalHeaders: ["atproto-proxy": serviceDID]
    )
    guard (200..<300).contains(response.statusCode) else {
      throw FetchError.http(response.statusCode)
    }
    return try outcomes(from: data, requestedFeeds: bounded)
  }
}
