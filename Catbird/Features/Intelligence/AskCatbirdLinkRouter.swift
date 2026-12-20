import Foundation
import Petrel
import SwiftUI

/// Untrusted link gateway shared by Ask Catbird and Thread Digest surfaces.
///
/// Routes verified Bluesky entity references (`at://`, `did:`, and canonical `bsky.app`
/// profile/post/feed/list/starter-pack paths) directly to native `NavigationDestination`
/// views, and opens allowlisted external `http`/`https` links directly in the system
/// browser via `TileExternalLinkOpener`. Never forwards AI links to `URLHandler`, so
/// untrusted output can never trigger OAuth callbacks or `ExternalURLIntent` actions.
enum AskCatbirdLinkRouter {
  static let maxURLLength = TileExternalLinkOpener.maxURLLength

  enum Route: Equatable, Sendable {
    case native(NavigationDestination)
    case systemBrowser(URL)
    case rejected
  }

  /// Validates length bounds and rejects ASCII control characters (`< 0x20` or `0x7F`).
  static func isValidRawURLString(_ raw: String) -> Bool {
    guard !raw.isEmpty, raw.count <= maxURLLength else { return false }
    return !raw.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
  }

  /// Validates that `url` is an absolute `http` or `https` URL within `TileExternalLinkOpener` bounds.
  static func isAllowedExternalURL(_ url: URL) -> Bool {
    TileExternalLinkOpener.isAllowedExternalURL(url)
  }

  /// Returns true when `url` targets an internal Catbird/Bluesky OAuth callback, custom app
  /// scheme, or `ExternalURLIntent` route that untrusted AI links must never invoke.
  static func isBlockedInternalURL(_ url: URL) -> Bool {
    if ExternalURLIntent.parse(from: url) != nil {
      return true
    }
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
      return false
    }
    let scheme = (components.scheme ?? "").lowercased()
    let host = (components.host ?? "").lowercased()
    let path = components.path.lowercased()

    if scheme == "catbird" || scheme == "blue.catbird" || scheme == "bluesky" {
      return true
    }

    if (scheme == "http" || scheme == "https"),
       host == "catbird.blue" || host.hasSuffix(".catbird.blue") {
      if path == "/oauth/callback" || path.hasPrefix("/oauth/") || path == "/join" || path.hasPrefix("/join/") {
        return true
      }
    }

    return false
  }

  /// Parses a verified Bluesky entity URL (`at://`, `did:`, or canonical `bsky.app` entity path)
  /// directly into a native `NavigationDestination`. Never parses intents, chat invites, or settings.
  static func navigationDestination(for url: URL) -> NavigationDestination? {
    let raw = url.absoluteString
    guard isValidRawURLString(raw), !isBlockedInternalURL(url) else { return nil }
    if let direct = navigationDestination(forRawURI: raw) {
      return direct
    }

    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
          let scheme = components.scheme?.lowercased(),
          scheme == "https",
          let host = components.host?.lowercased(),
          host == "bsky.app" || host == "www.bsky.app" else {
      return nil
    }

    let cleanPath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let segments = cleanPath.split(separator: "/").map {
      $0.removingPercentEncoding ?? String($0)
    }
    guard !segments.isEmpty else { return nil }

    // Canonical starter pack: /starter-pack/{actor}/{rkey} or /start/{actor}/{rkey}
    if segments.count == 3,
       segments[0] == "starter-pack" || segments[0] == "start" {
      let actor = segments[1]
      let rkey = segments[2]
      guard isValidActorSegment(actor), isValidRecordKey(rkey),
            let uri = try? ATProtocolURI(uriString: "at://\(actor)/app.bsky.graph.starterpack/\(rkey)") else {
        return nil
      }
      return .starterPack(uri)
    }

    // Canonical profile and profile-scoped entities: /profile/{actor}[/post|feed|lists|starter-pack/{rkey}]
    guard segments[0] == "profile", segments.count >= 2 else { return nil }
    let actor = segments[1]
    guard isValidActorSegment(actor) else { return nil }

    if segments.count == 2 {
      return .profile(actor)
    }

    guard segments.count == 4 else { return nil }
    let kind = segments[2]
    let rkey = segments[3]
    guard isValidRecordKey(rkey) else { return nil }

    switch kind {
    case "post":
      guard let uri = try? ATProtocolURI(uriString: "at://\(actor)/app.bsky.feed.post/\(rkey)") else { return nil }
      return .post(uri)
    case "feed":
      guard let uri = try? ATProtocolURI(uriString: "at://\(actor)/app.bsky.feed.generator/\(rkey)") else { return nil }
      return .feed(uri)
    case "lists", "list":
      guard let uri = try? ATProtocolURI(uriString: "at://\(actor)/app.bsky.graph.list/\(rkey)") else { return nil }
      return .list(uri)
    case "starter-pack", "starterpack":
      guard let uri = try? ATProtocolURI(uriString: "at://\(actor)/app.bsky.graph.starterpack/\(rkey)") else { return nil }
      return .starterPack(uri)
    default:
      return nil
    }
  }

  /// Parses raw `at://` or `did:` identifiers directly into a native `NavigationDestination`.
  static func navigationDestination(forRawURI raw: String) -> NavigationDestination? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard isValidRawURLString(trimmed) else { return nil }

    if trimmed.hasPrefix("at://"), let atURI = try? ATProtocolURI(uriString: trimmed) {
      switch atURI.collection {
      case "app.bsky.feed.post":
        return .post(atURI)
      case "app.bsky.feed.generator":
        return .feed(atURI)
      case "app.bsky.graph.list":
        return .list(atURI)
      case "app.bsky.graph.starterpack":
        return .starterPack(atURI)
      default:
        return nil
      }
    }

    if trimmed.hasPrefix("did:"), !trimmed.contains(where: \.isWhitespace) {
      return .profile(trimmed)
    }

    return nil
  }

  /// Computes the routing decision for a tapped AI URL without performing side effects.
  static func route(for url: URL, allowedLinkKeys: Set<String>? = nil) -> Route {
    guard isValidRawURLString(url.absoluteString) else { return .rejected }
    if isBlockedInternalURL(url) {
      return .rejected
    }
    if let destination = navigationDestination(for: url) {
      return .native(destination)
    }
    guard isAllowedExternalURL(url) else {
      return .rejected
    }
    if let allowedLinkKeys {
      let key = AskCatbirdLinkRegistry.key(for: url)
      guard allowedLinkKeys.contains(key) else {
        return .rejected
      }
    }
    return .systemBrowser(url)
  }

  /// Executes the untrusted link routing decision for SwiftUI `OpenURLAction`.
  /// Always bypasses `URLHandler` so OAuth callbacks and `ExternalURLIntent` are never invoked.
  @MainActor
  static func open(
    _ url: URL,
    allowedLinkKeys: Set<String>? = nil,
    navigate: (NavigationDestination) -> Void,
    systemBrowserOpener: (@MainActor @Sendable (URL) async -> Bool)? = nil
  ) -> OpenURLAction.Result {
    switch route(for: url, allowedLinkKeys: allowedLinkKeys) {
    case .native(let destination):
      navigate(destination)
      return .handled
    case .systemBrowser(let externalURL):
      Task { @MainActor in
        _ = await TileExternalLinkOpener.openInSystemBrowser(externalURL, opener: systemBrowserOpener)
      }
      return .handled
    case .rejected:
      return .discarded
    }
  }

  private static func isValidActorSegment(_ actor: String) -> Bool {
    guard !actor.isEmpty, !actor.contains(where: \.isWhitespace), !actor.contains("/") else { return false }
    if actor.hasPrefix("did:") {
      return actor.count > 4
    }
    return AskCatbirdMarkdown.profileURL(forHandle: actor) != nil
  }

  private static func isValidRecordKey(_ rkey: String) -> Bool {
    !rkey.isEmpty && !rkey.contains(where: \.isWhitespace) && !rkey.contains("/")
  }
}
