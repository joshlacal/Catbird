import Foundation
import Nuke

/// Decides when a picture or GIF whose address arrived inside a chat message may be loaded.
///
/// Only the Bluesky image service and the app's own GIF provider load without being asked. Any other
/// public HTTPS address waits for a tap, and anything else is never requested.
enum ChatEmbedMediaPolicy {
  enum Kind: Hashable, Sendable {
    case image
    case video
  }

  enum BlockReason: Hashable, Sendable {
    /// Not a plain public HTTPS address.
    case address
    /// The viewer blocks this provider in External Media settings.
    case setting
  }

  enum Decision: Hashable, Sendable {
    case automatic
    case askFirst
    case blocked(BlockReason)
  }

  typealias Consent = (ExternalMediaProvider) -> ExternalMediaConsent

  /// Hosts are compared whole, never by suffix or substring.
  static let blueskyImageHosts: Set<String> = ["cdn.bsky.app"]
  /// Where the GIF picker's own results are served from (`GifPickerView`).
  static let gifHosts: Set<String> = ["static.klipy.com"]

  /// - Parameter isOwnMessage: The viewer sent the message, so they chose this GIF themselves.
  static func decision(
    for url: URL, kind: Kind, isOwnMessage: Bool, consent: Consent
  ) -> Decision {
    guard let host = loadableHost(of: url) else { return .blocked(.address) }
    let providerConsent = provider(forHost: host).map(consent)
    if providerConsent == .hide { return .blocked(.setting) }
    if kind == .image, blueskyImageHosts.contains(host) { return .automatic }
    guard gifHosts.contains(host) else { return .askFirst }
    return providerConsent == .allow || isOwnMessage ? .automatic : .askFirst
  }

  /// Whether `url` may be requested now. `approvedURL` is the address the viewer tapped to load; it
  /// is compared in full, so a reused row never inherits another message's approval.
  static func mayLoad(
    _ url: URL, kind: Kind, isOwnMessage: Bool, approvedURL: URL?, consent: Consent
  ) -> Bool {
    switch decision(for: url, kind: kind, isOwnMessage: isOwnMessage, consent: consent) {
    case .automatic: true
    case .askFirst: approvedURL == url
    case .blocked: false
    }
  }

  /// The still shown behind a GIF: one that may load by itself, or one on the host the viewer just
  /// agreed to contact for the GIF.
  static func gifPreviewURL(
    for gif: GIFEmbedData, isOwnMessage: Bool, approvedURL: URL?, consent: Consent
  ) -> URL? {
    guard let preview = gif.previewURL else { return nil }
    switch decision(for: preview, kind: .image, isOwnMessage: isOwnMessage, consent: consent) {
    case .automatic:
      return preview
    case .askFirst:
      let sharesApprovedHost =
        approvedURL == gif.url
        && loadableHost(of: preview) == loadableHost(of: gif.url)
      return sharesApprovedHost ? preview : nil
    case .blocked:
      return nil
    }
  }

  /// Decodes a media address from a message, dropping one that could never be requested.
  static func loadableURL(from string: String?) -> URL? {
    guard let string, let url = URL(string: string), loadableHost(of: url) != nil else { return nil }
    return url
  }

  /// The lowercased, still-encoded host of a public HTTPS address on the default port with no user
  /// name or password; nil for everything else.
  static func loadableHost(of url: URL) -> String? {
    guard url.scheme?.lowercased() == "https",
      (try? WebFetchURLPolicy.validate(url)) != nil,
      let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.encodedHost?.lowercased(),
      !host.isEmpty
    else { return nil }
    return host
  }

  /// The External Media settings entry that covers `host`, matched on whole domain labels.
  private static func provider(forHost host: String) -> ExternalMediaProvider? {
    let providers: [(domain: String, provider: ExternalMediaProvider)] = [
      ("klipy.com", .klipy), ("tenor.com", .tenor), ("giphy.com", .giphy)
    ]
    let name = host.hasSuffix(".") ? String(host.dropLast()) : host
    return providers.first { name == $0.domain || name.hasSuffix("." + $0.domain) }?.provider
  }

  // MARK: - Image requests

  /// An image that loads by itself stays on its host: a redirect fails instead of reaching another
  /// one. A tapped image may be redirected, to public HTTPS hosts only.
  static func fetchPolicy(allowsRedirects: Bool) -> HardenedFetchPolicy {
    HardenedFetchPolicy(
      allowedSchemes: ["https"],
      maximumRedirects: allowsRedirects ? 3 : 0,
      maximumBytes: 10 * 1_048_576,
      acceptedMIMEPrefixes: ["image/"],
      headers: ["Accept": "image/*"]
    )
  }

  static func imageRequest(
    for url: URL, allowsRedirects: Bool, fetcher: HardenedURLFetcher = .shared
  ) -> ImageRequest {
    let policy = fetchPolicy(allowsRedirects: allowsRedirects)
    return ImageRequest(
      id: url.absoluteString,
      data: {
        try await fetcher.fetch(url, policy: policy).data
      })
  }
}
