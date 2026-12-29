import Foundation

/// Canonical deep-link route contract shared between Catbird widgets and `WidgetURLRouter`.
public enum WidgetDeepLink: Equatable, Sendable {
  /// Canonical URL scheme emitted by Catbird widgets.
  public static let scheme = "blue.catbird"

  /// Supported widget route hosts.
  public enum Host: String, CaseIterable, Equatable, Hashable, Sendable {
    case compose
    case feed
    case profile
    case post
    case search

    /// All supported host names for routing registration.
    public static let allNames: Set<String> = Set(allCases.map(\.rawValue))
  }

  /// Canonical query parameter names for widget deep links.
  public enum QueryParam: Sendable {
    public static let url = "url"
    public static let uri = "uri"
    public static let token = "token"
  }

  /// Supported AT Protocol feed collections for feed widget routes.
  public enum FeedCollection: Sendable {
    public static let generator = "app.bsky.feed.generator"
    public static let list = "app.bsky.graph.list"
  }

  case compose(token: String? = nil)
  case feed(feedURI: String? = nil, token: String? = nil)
  case profile(actor: String, token: String? = nil)
  case post(uri: String, token: String? = nil)
  case search

  /// The canonical host associated with this route.
  public var host: Host {
    switch self {
    case .compose:
      return .compose
    case .feed:
      return .feed
    case .profile:
      return .profile
    case .post:
      return .post
    case .search:
      return .search
    }
  }

  /// Builds the canonical `blue.catbird://` URL for this route.
  public var url: URL? {
    var components = URLComponents()
    components.scheme = Self.scheme
    components.host = host.rawValue

    switch self {
    case .compose(let token):
      if let token, !token.isEmpty {
        components.queryItems = [URLQueryItem(name: QueryParam.token, value: token)]
      }
    case .feed(let feedURI, let token):
      var items: [URLQueryItem] = []
      if let feedURI, !feedURI.isEmpty {
        items.append(URLQueryItem(name: QueryParam.url, value: feedURI))
      }
      if let token, !token.isEmpty {
        items.append(URLQueryItem(name: QueryParam.token, value: token))
      }
      if !items.isEmpty {
        components.queryItems = items
      }
    case .profile(let actor, let token):
      if !actor.isEmpty {
        components.path = "/\(actor)"
      }
      if let token, !token.isEmpty {
        components.queryItems = [URLQueryItem(name: QueryParam.token, value: token)]
      }
    case .post(let uri, let token):
      var items: [URLQueryItem] = []
      if !uri.isEmpty {
        items.append(URLQueryItem(name: QueryParam.uri, value: uri))
      }
      if let token, !token.isEmpty {
        items.append(URLQueryItem(name: QueryParam.token, value: token))
      }
      if !items.isEmpty {
        components.queryItems = items
      }
    case .search:
      break
    }

    return components.url
  }

  /// Returns `true` when `rawURI` is a well-formed AT-URI pointing to an
  /// `app.bsky.feed.generator` or `app.bsky.graph.list` record.
  public static func isSupportedFeedURI(_ rawURI: String) -> Bool {
    guard rawURI.hasPrefix("at://"),
      rawURI.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
    else {
      return false
    }

    let remainder = rawURI.dropFirst("at://".count)
    let segments = remainder.split(separator: "/", omittingEmptySubsequences: false)
    guard segments.count == 3 else {
      return false
    }

    let authority = segments[0]
    let collection = segments[1]
    let rkey = segments[2]
    guard !authority.isEmpty, !rkey.isEmpty,
      !authority.contains("?"), !authority.contains("#"),
      !rkey.contains("?"), !rkey.contains("#")
    else {
      return false
    }

    return collection == FeedCollection.generator || collection == FeedCollection.list
  }
}
