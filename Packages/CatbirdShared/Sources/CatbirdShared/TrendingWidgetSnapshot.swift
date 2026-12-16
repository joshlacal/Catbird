import Foundation

/// Only the active account's approved, text-only topics cross the App Group boundary.
/// The extension neither knows credentials nor needs to fetch avatars, media, or posts.
public struct TrendingWidgetSnapshot: Codable, Equatable, Sendable {
  public static let kind = "CatbirdTrendingTopics"
  public static let key = "widgetData_trendingTopics.v1"
  public static let maxTopics = 5
  public static let lifetime: TimeInterval = 60 * 60

  public struct Topic: Codable, Equatable, Sendable {
    public let title: String
    public let summary: String?
    public let feedURI: String

    public init(title: String, summary: String?, feedURI: String) {
      self.title = title
      self.summary = summary
      self.feedURI = feedURI
    }

    /// Route through Catbird's existing feed handler, without requesting an account switch.
    public var destination: URL? {
      guard feedURI.hasPrefix("at://did:"), feedURI.contains("/app.bsky.feed.generator/") else { return nil }
      return TrendingWidgetSnapshot.route(feedURI)
    }
  }

  public let accountDID: String
  public let fetchedAt: Date
  public let topics: [Topic]

  public init(accountDID: String, fetchedAt: Date, topics: [Topic]) {
    self.accountDID = accountDID
    self.fetchedAt = fetchedAt
    self.topics = Array(topics.prefix(Self.maxTopics))
  }

  public var expiresAt: Date { fetchedAt.addingTimeInterval(Self.lifetime) }

  public func isCurrent(for activeDID: String?, now: Date) -> Bool {
    !accountDID.isEmpty && activeDID == accountDID && fetchedAt <= now && now < expiresAt
  }

  public static var searchURL: URL? { route("https://bsky.app/search") }

  private static func route(_ target: String) -> URL? {
    var components = URLComponents()
    components.scheme = "blue.catbird"
    components.host = "feed"
    components.queryItems = [URLQueryItem(name: "url", value: target)]
    return components.url
  }
}
