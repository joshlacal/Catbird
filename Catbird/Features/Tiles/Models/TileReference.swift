import Foundation
import Petrel

// MARK: - TileAuthority

/// The repository authority (DID or handle) owning an `ing.dasl.masl` tile record.
enum TileAuthority: Hashable, Sendable {
  case did(String)
  case handle(String)

  var rawValue: String {
    switch self {
    case .did(let value), .handle(let value):
      return value
    }
  }
}

// MARK: - TileReference

/// Lightweight pointer to a DASL Web Tile record (`ing.dasl.masl`),
/// carrying optional preview metadata hydrated by Bluesky's AppView so idle cards
/// require zero network calls while scrolling.
struct TileReference: Hashable, Sendable {
  static let collection = "ing.dasl.masl"

  private static let appmosphereHosts: Set<String> = [
    "appmosphe.re",
    "www.appmosphe.re"
  ]

  private static let reservedFirstSegments: Set<String> = [
    "feed",
    "tiles",
    "authors",
    "publish",
    "developers",
    "about",
    "search",
    "api",
    "img",
    "static",
    "js",
    "index"
  ]

  private static let appmosphereTitleSuffix = " · appmosphe.re"

  let authority: TileAuthority
  let rkey: String
  let sourceURL: URL?
  let previewTitle: String?
  let previewDescription: String?
  let previewThumbnailURL: URL?

  init(
    authority: TileAuthority,
    rkey: String,
    sourceURL: URL? = nil,
    previewTitle: String? = nil,
    previewDescription: String? = nil,
    previewThumbnailURL: URL? = nil
  ) {
    self.authority = authority
    self.rkey = rkey
    self.sourceURL = sourceURL
    self.previewTitle = previewTitle
    self.previewDescription = previewDescription
    self.previewThumbnailURL = previewThumbnailURL
  }

  /// Canonical AT URI (`at://<did-or-handle>/ing.dasl.masl/<rkey>`).
  var canonicalATURI: String {
    "at://\(authority.rawValue)/\(Self.collection)/\(rkey)"
  }

  /// Public `appmosphe.re` viewer URL for this tile.
  var appmosphereURL: URL? {
    switch authority {
    case .handle(let handle):
      return URL(string: "https://appmosphe.re/@\(handle)/\(rkey)")
    case .did(let did):
      return URL(string: "https://appmosphe.re/\(did)/\(rkey)")
    }
  }

  /// Human-friendly authority label (`@handle` or shortened DID).
  var displayAuthority: String {
    switch authority {
    case .handle(let handle):
      return "@\(handle)"
    case .did(let did):
      if did.count > 24 {
        return "\(did.prefix(16))…\(did.suffix(6))"
      }
      return did
    }
  }

  // MARK: - Detection

  /// Detect a Web Tile from an `app.bsky.embed.external#viewExternal` card.
  /// Checks `associatedRefs` for `ing.dasl.masl` first, then falls back to `appmosphe.re` URL parsing.
  static func detect(external: AppBskyEmbedExternal.ViewExternal) -> TileReference? {
    let sourceURL = safeHTTPURL(from: external.uri.originalString ?? external.uri.uriString())
    let title = cleanedPreviewTitle(external.title)
    let description = nonEmptyTrimmed(external.description)
    let thumbnailURL = external.thumb.flatMap { safeHTTPURL(from: $0.originalString ?? $0.uriString()) }

    if let associatedRefs = external.associatedRefs {
      for ref in associatedRefs {
        guard ref.uri.collection == Self.collection,
              let authority = parseAuthority(ref.uri.authority),
              let rkey = ref.uri.recordKey,
              isValidRkey(rkey)
        else { continue }

        return TileReference(
          authority: authority,
          rkey: rkey,
          sourceURL: sourceURL,
          previewTitle: title,
          previewDescription: description,
          previewThumbnailURL: thumbnailURL
        )
      }
    }

    guard let sourceURL else { return nil }
    return detect(
      url: sourceURL,
      title: external.title,
      description: external.description,
      thumbnailURL: thumbnailURL
    )
  }

  /// Detect a Web Tile from an `appmosphe.re` web URL or direct `at://.../ing.dasl.masl/...` URL.
  static func detect(
    url: URL,
    title: String? = nil,
    description: String? = nil,
    thumbnailURL: URL? = nil
  ) -> TileReference? {
    let safeThumb = thumbnailURL.flatMap { safeHTTPURL(from: $0.absoluteString) }
    if url.scheme?.lowercased() == "at" {
      guard let parsed = detect(atURI: url.absoluteString) else { return nil }
      return TileReference(
        authority: parsed.authority,
        rkey: parsed.rkey,
        sourceURL: nil,
        previewTitle: cleanedPreviewTitle(title),
        previewDescription: nonEmptyTrimmed(description),
        previewThumbnailURL: safeThumb
      )
    }

    guard let components = validatedAppmosphereComponents(from: url),
          let (authority, rkey) = parseAppmospherePath(components.path)
    else { return nil }

    return TileReference(
      authority: authority,
      rkey: rkey,
      sourceURL: url,
      previewTitle: cleanedPreviewTitle(title),
      previewDescription: nonEmptyTrimmed(description),
      previewThumbnailURL: safeThumb
    )
  }

  /// Detect a Web Tile from a direct AT URI (`at://<did-or-handle>/ing.dasl.masl/<rkey>`).
  static func detect(atURI: String) -> TileReference? {
    let trimmed = atURI.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.lowercased().hasPrefix("at://"),
          !trimmed.contains("?"),
          !trimmed.contains("#")
    else { return nil }

    let body = String(trimmed.dropFirst("at://".count))
    let segments = body.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard segments.count == 3,
          segments[1] == Self.collection,
          let authority = parseAuthority(segments[0]),
          isValidRkey(segments[2])
    else { return nil }

    return TileReference(authority: authority, rkey: segments[2])
  }

  // MARK: - Validation Helpers

  private static func validatedAppmosphereComponents(from url: URL) -> URLComponents? {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let scheme = components.scheme?.lowercased(),
          scheme == "https" || scheme == "http",
          components.user == nil,
          components.password == nil,
          let host = components.host?.lowercased(),
          appmosphereHosts.contains(host)
    else { return nil }
    return components
  }

  private static func parseAppmospherePath(_ path: String) -> (TileAuthority, String)? {
    var trimmedPath = path
    if trimmedPath.hasPrefix("/") { trimmedPath.removeFirst() }
    if trimmedPath.hasSuffix("/") { trimmedPath.removeLast() }

    let segments = trimmedPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard segments.count == 2 else { return nil }

    let actorSegment = segments[0]
    let rkeySegment = segments[1]
    guard !actorSegment.isEmpty,
          !reservedFirstSegments.contains(actorSegment.lowercased()),
          isValidRkey(rkeySegment),
          let authority = parseAppmosphereActor(actorSegment)
    else { return nil }
    return (authority, rkeySegment)
  }

  private static func parseAppmosphereActor(_ actorSegment: String) -> TileAuthority? {
    if actorSegment.hasPrefix("@") {
      let rawHandle = String(actorSegment.dropFirst())
      guard let validatedHandle = try? Handle(handleString: rawHandle) else { return nil }
      return .handle(validatedHandle.value)
    }
    if actorSegment.hasPrefix("did:") {
      return isValidDID(actorSegment) ? .did(actorSegment) : nil
    }
    return nil
  }

  private static func parseAuthority(_ raw: String) -> TileAuthority? {
    guard !raw.isEmpty else { return nil }
    if raw.hasPrefix("did:") {
      return isValidDID(raw) ? .did(raw) : nil
    }
    guard let handle = try? Handle(handleString: raw) else { return nil }
    return .handle(handle.value)
  }

  private static func isValidDID(_ value: String) -> Bool {
    guard (try? DID(didString: value)) != nil else { return false }
    return value.hasPrefix("did:plc:") || value.hasPrefix("did:web:")
  }

  private static func isValidRkey(_ value: String) -> Bool {
    guard !value.isEmpty, value.count <= 512, value != ".", value != ".." else { return false }
    return (try? RecordKey(keyString: value)) != nil
  }

  private static func safeHTTPURL(from raw: String) -> URL? {
    guard let components = URLComponents(string: raw),
          let scheme = components.scheme?.lowercased(),
          scheme == "https" || scheme == "http",
          let host = components.host, !host.isEmpty,
          components.user == nil,
          components.password == nil
    else { return nil }
    return components.url
  }

  private static func cleanedPreviewTitle(_ raw: String?) -> String? {
    guard var title = nonEmptyTrimmed(raw) else { return nil }
    if title.lowercased().hasSuffix(appmosphereTitleSuffix) {
      title = String(title.dropLast(appmosphereTitleSuffix.count))
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return title.isEmpty ? nil : title
  }

  private static func nonEmptyTrimmed(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}
