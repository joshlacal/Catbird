import Foundation

/// A post's author supplies both a link's visible text and its destination. Compare complete
/// hosts, never prefixes or suffixes, and never fetch the page to decide whether to prompt.
struct PostLinkWarning: Equatable, Sendable {
  let url: URL
  let host: String

  var title: String { String(localized: "Check this link") }
  var message: String {
    // A group invite can carry a bearer secret in the fragment. Keep that secret and
    // embedded credentials out of the alert and its VoiceOver announcement.
    var parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
    parts?.user = nil
    parts?.password = nil
    parts?.fragment = nil
    let address = parts?.string ?? host
    // Isolate the real host from the rest of the URL, including any right-to-left text.
    return String(
      localized:
        "This link opens \u{2066}\(host)\u{2069}. Check the address before continuing.\n\n\u{2066}\(address)\u{2069}")
  }

  init?(url: URL, label: String) {
    guard URLSchemePolicy.isWeb(url) else { return nil }
    let host = url.host()?.lowercased() ?? ""
    let text = label.trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = text.lowercased()
    let fullURL = lower.hasPrefix("https://") || lower.hasPrefix("http://")
    let candidate = URL(string: fullURL ? text : "https://" + text)
    let hasWhitespace = text.contains(where: \.isWhitespace)
    let hasCredentials =
      url.user() != nil || url.password() != nil
      || candidate?.user() != nil || candidate?.password() != nil
    if !host.isEmpty, !hasCredentials {
      if !hasWhitespace, candidate?.host()?.lowercased() == host { return nil }

      // A descriptive caption like "my post" is normal for an internal link. A link that
      // claims to go to another site still warrants a warning, even for an internal target.
      let trusted =
        URLSchemePolicy.isBluesky(url)
        || ["bsky.social", "blueskyweb.xyz", "blueskyweb.zendesk.com"].contains(host)
      let firstWord = text.prefix { !$0.isWhitespace && $0 != "/" }
      if trusted, !fullURL, !firstWord.contains(".") { return nil }
    }
    self.url = url
    self.host = host
  }

  /// SwiftUI supplies only a URL on activation. Check all matching labels when an author
  /// repeats a URL, merging runs that differ in formatting but share a single link.
  static func warning(for url: URL, in text: AttributedString) -> Self? {
    guard URLSchemePolicy.isWeb(url) else { return nil }
    for (target, range) in text.runs[\.link] where target == url {
      if let warning = Self(url: url, label: String(text[range].characters)) {
        return warning
      }
    }
    return nil
  }
}
