import Foundation

/// Dispatch policy for links received from posts, profiles, and message embeds.
/// Petrel preserves the original wire URL; deciding which schemes can leave the
/// app belongs here rather than in URI decoding.
enum URLSchemePolicy {
  static let maxWebURLLength = 8192

  static func isWeb(_ url: URL) -> Bool {
    switch url.scheme?.lowercased() {
    case "http", "https": return true
    default: return false
    }
  }

  /// Strict validation for untrusted web URLs: requires an `http` or `https`
  /// scheme, a non-empty host, bounded length, and no ASCII control characters.
  static func isValidatedWebURL(_ url: URL) -> Bool {
    guard isWeb(url),
          let host = url.host,
          !host.isEmpty else {
      return false
    }
    let raw = url.absoluteString
    guard raw.count <= maxWebURLLength else { return false }
    return !raw.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
  }

  /// Parses and validates a raw string as a strict `http`/`https` web URL.
  static func validatedWebURL(from rawString: String?) -> URL? {
    guard let rawString,
          !rawString.isEmpty,
          let url = URL(string: rawString),
          isValidatedWebURL(url) else {
      return nil
    }
    return url
  }

  static func allowsSystemOpen(_ url: URL) -> Bool {
    switch url.scheme?.lowercased() {
    case "http", "https", "mailto", "tel", "sms": return true
    default: return false
    }
  }

  static func isBluesky(_ url: URL) -> Bool {
    if url.scheme?.lowercased() == "bluesky" { return true }
    guard isWeb(url) else { return false }
    switch url.host?.lowercased() {
    case "bsky.app", "main.bsky.dev", "staging.bsky.app", "go.bsky.app": return true
    default: return false
    }
  }
}
