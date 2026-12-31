import Foundation
import Nuke

/// Shared external media URL and provider trust policy used across feed, search, and chat.
///
/// Every candidate URL must be a plain public HTTPS address on the default port with no embedded
/// credentials. Provider domains are matched on whole domain labels (never by substring), and
/// automatic Klipy media loads are restricted to the explicit `klipyMediaHosts` allowlist.
enum ExternalMediaURLPolicy {
  /// Exact Klipy CDN hosts allowed for automatic inline GIF/video loading.
  static let klipyMediaHosts: Set<String> = ["static.klipy.com"]

  /// Authoritative provider domain table, matched strictly on whole domain labels.
  private static let providerDomains: [(domain: String, provider: ExternalMediaProvider)] = [
    ("tenor.com", .tenor),
    ("giphy.com", .giphy),
    ("klipy.com", .klipy),
    ("vimeo.com", .vimeo),
    ("twitch.tv", .twitch),
    ("spotify.com", .spotify),
    ("music.apple.com", .appleMusic),
    ("soundcloud.com", .soundcloud),
    ("flickr.com", .flickr),
    ("flic.kr", .flickr),
    ("bandcamp.com", .bandcamp)
  ]

  // MARK: - URL & Host Validation

  /// The lowercased, still-encoded host of a public HTTPS address on the default port with no
  /// embedded username or password; `nil` for everything else.
  static func validatedHost(for url: URL) -> String? {
    guard url.scheme?.lowercased() == "https",
      (try? WebFetchURLPolicy.validate(url)) != nil,
      let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.encodedHost?.lowercased(),
      !host.isEmpty
    else { return nil }
    return host
  }

  /// Matches `host` against `domain` on whole domain labels after trimming a single trailing dot.
  static func hostMatches(_ host: String, domain: String) -> Bool {
    let lowered = host.lowercased()
    let normalizedHost = lowered.hasSuffix(".") ? String(lowered.dropLast()) : lowered
    let normalizedDomain = domain.lowercased()
    guard !normalizedHost.isEmpty, !normalizedDomain.isEmpty else { return false }
    return normalizedHost == normalizedDomain || normalizedHost.hasSuffix(".\(normalizedDomain)")
  }

  /// Whether `host` is an exact, authentic Klipy media CDN host.
  static func isKlipyMediaHost(_ host: String) -> Bool {
    klipyMediaHosts.contains(host.lowercased())
  }

  /// Whether `url` is a validated public HTTPS URL on an authentic Klipy media CDN host.
  static func isKlipyMediaURL(_ url: URL) -> Bool {
    guard let host = validatedHost(for: url) else { return false }
    return isKlipyMediaHost(host)
  }

  // MARK: - Provider Classification

  /// The External Media provider for `url`, or `nil` if `url` fails HTTPS/public-host validation
  /// or does not match any known provider domain on whole domain labels.
  static func provider(for url: URL) -> ExternalMediaProvider? {
    guard let host = validatedHost(for: url) else { return nil }
    return provider(forHost: host, url: url)
  }

  /// The External Media provider for an already-validated `host`, matched on whole domain labels.
  static func provider(forHost host: String, url: URL? = nil) -> ExternalMediaProvider? {
    if hostMatches(host, domain: "youtube.com") {
      return url.map { ExternalMediaProvider.youTubeProvider(for: $0) } ?? .youtube
    }
    if hostMatches(host, domain: "youtu.be") {
      return .youtube
    }
    return providerDomains.first { hostMatches(host, domain: $0.domain) }?.provider
  }

  /// Whether `url` is a validated HTTPS GIF provider URL eligible for inline GIF presentation.
  static func isGifHost(_ url: URL) -> Bool {
    guard let host = validatedHost(for: url) else { return false }
    if hostMatches(host, domain: "tenor.com") || hostMatches(host, domain: "giphy.com") {
      return true
    }
    guard isKlipyMediaHost(host) else { return false }
    return klipyVideoURL(for: url) != nil || validatedKlipyInlineImageURL(for: url) != nil
  }

  // MARK: - Media Identifier & Klipy Parameter Validation

  /// Validates a Tenor path identifier before constructing a derived `media.tenor.com` URL.
  static func isValidTenorID(_ identifier: String) -> Bool {
    guard (3...64).contains(identifier.count) else { return false }
    return identifier.unicodeScalars.allSatisfy { scalar in
      (scalar >= "A" && scalar <= "Z")
        || (scalar >= "a" && scalar <= "z")
        || (scalar >= "0" && scalar <= "9")
        || scalar == "_"
        || scalar == "-"
    }
  }

  /// Validates a GIPHY identifier before constructing a derived `media.giphy.com` URL.
  static func isValidGiphyID(_ identifier: String) -> Bool {
    guard (4...64).contains(identifier.count) else { return false }
    return identifier.unicodeScalars.allSatisfy { scalar in
      (scalar >= "A" && scalar <= "Z")
        || (scalar >= "a" && scalar <= "z")
        || (scalar >= "0" && scalar <= "9")
    }
  }

  /// Validates a Klipy `mp4` query parameter filename slug, rejecting path traversal, separators,
  /// percent-encoding, and control characters.
  static func isValidKlipyMP4Slug(_ slug: String) -> Bool {
    guard (1...128).contains(slug.count),
      !slug.contains(".."),
      !slug.hasPrefix("."),
      !slug.hasSuffix(".")
    else { return false }
    return slug.unicodeScalars.allSatisfy { scalar in
      (scalar >= "A" && scalar <= "Z")
        || (scalar >= "a" && scalar <= "z")
        || (scalar >= "0" && scalar <= "9")
        || scalar == "_"
        || scalar == "-"
        || scalar == "."
    }
  }

  /// Resolves a validated HTTPS Klipy video URL from a `static.klipy.com` embed URL.
  static func klipyVideoURL(for url: URL) -> URL? {
    guard isKlipyMediaURL(url),
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return nil }
    let mp4Items = components.queryItems?.filter { $0.name == "mp4" } ?? []
    if !mp4Items.isEmpty {
      guard mp4Items.count == 1,
        let slug = mp4Items[0].value,
        isValidKlipyMP4Slug(slug)
      else { return nil }
      var derivedComponents = components
      derivedComponents.query = nil
      derivedComponents.fragment = nil
      guard let baseURL = derivedComponents.url else { return nil }
      let derived = baseURL.deletingLastPathComponent().appendingPathComponent("\(slug).mp4")
      return isKlipyMediaURL(derived) ? derived : nil
    }
    let file = url.lastPathComponent.lowercased()
    return (file.hasSuffix(".mp4") || file.hasSuffix(".m4v")) ? url : nil
  }

  /// Returns `url` only when it is a validated HTTPS Klipy media URL without a rejected `mp4`
  /// query parameter, eligible for automatic inline image fallback.
  static func validatedKlipyInlineImageURL(for url: URL) -> URL? {
    guard isKlipyMediaURL(url),
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return nil }
    let hasMP4Query = components.queryItems?.contains { $0.name == "mp4" } ?? false
    guard !hasMP4Query else { return nil }
    return url
  }

  // MARK: - Hardened Fetch Policies

  /// Fetch policy for external media images. Automatic loads never follow redirects; user-tapped
  /// loads may follow up to 3 public HTTPS redirects.
  static func imageFetchPolicy(allowsRedirects: Bool) -> HardenedFetchPolicy {
    HardenedFetchPolicy(
      allowedSchemes: ["https"],
      maximumRedirects: allowsRedirects ? 3 : 0,
      maximumBytes: 10 * 1_048_576,
      acceptedMIMEPrefixes: ["image/"],
      headers: ["Accept": "image/*"]
    )
  }

  /// Strict no-redirect HTTPS HEAD validation policy for derived GIF video checks.
  /// Uses `.truncate` so HEAD replies carrying a full video's `Content-Length` are not rejected.
  static let headValidationFetchPolicy = HardenedFetchPolicy(
    allowedSchemes: ["https"],
    maximumRedirects: 0,
    maximumBytes: 1_024,
    oversizeBehavior: .truncate,
    totalTimeout: 5,
    httpMethod: "HEAD"
  )

  /// Checks a derived GIF video URL with a strict no-redirect HTTPS HEAD request, returning the
  /// HTTP status code (including non-2xx statuses) or throwing on transport/policy rejection.
  static func validateDerivedVideoExists(
    at url: URL,
    fetcher: HardenedURLFetcher = .shared
  ) async throws -> Int {
    do {
      let result = try await fetcher.fetch(url, policy: headValidationFetchPolicy)
      return result.response.statusCode
    } catch HardenedFetchError.httpStatus(let statusCode) {
      return statusCode
    }
  }

  /// Builds a Nuke `ImageRequest` backed by `HardenedURLFetcher` using `imageFetchPolicy`.
  static func imageRequest(
    for url: URL,
    allowsRedirects: Bool,
    fetcher: HardenedURLFetcher = .shared
  ) -> ImageRequest {
    let policy = imageFetchPolicy(allowsRedirects: allowsRedirects)
    return ImageRequest(
      id: url.absoluteString,
      data: {
        try await fetcher.fetch(url, policy: policy).data
      })
  }
}
