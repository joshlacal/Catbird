import Foundation

// MARK: - TileSecurityPolicy

/// Generates HTTP response headers enforcing the November 2026 DASL Web Tiles security model
/// and safely filters/intersects optional per-resource manifest headers.
/// See: https://dasl.ing/tiles.html#tile-execution-contexts
enum TileSecurityPolicy {
  /// Host-enforced CSP applied to every tile response.
  /// Strictly omits `allow-popups`, `allow-popups-to-escape-sandbox`, `allow-top-navigation*`,
  /// `allow-modals`, and `allow-downloads` for feed/embed contexts.
  static let contentSecurityPolicy = [
    "default-src 'self' blob: data:",
    "script-src 'self' blob: data: 'unsafe-inline' 'unsafe-eval' 'wasm-unsafe-eval'",
    "style-src 'self' blob: data: 'unsafe-inline'",
    "connect-src 'self' blob: data:",
    "frame-src 'self' blob: data:",
    "worker-src 'self'",
    "form-action 'self'",
    "manifest-src 'none'",
    "object-src 'none'",
    "base-uri 'self'",
    "webrtc 'block'",
    "sandbox allow-forms allow-same-origin allow-scripts"
  ].joined(separator: "; ")

  /// Host-enforced Permissions-Policy disabling sensitive device, navigation, and legacy sync APIs.
  static let permissionsPolicy = [
    "interest-cohort=()",
    "browsing-topics=()",
    "camera=()",
    "microphone=()",
    "geolocation=()",
    "gamepad=()",
    "picture-in-picture=()",
    "fullscreen=()",
    "display-capture=()",
    "sync-xhr=()"
  ].joined(separator: ", ")

  /// All mandatory security headers required on every tile response.
  static var securityHeaders: [String: String] {
    [
      "Connection-Allowlist": "(response-origin)",
      "Content-Security-Policy": contentSecurityPolicy,
      "Cross-Origin-Opener-Policy": "same-origin",
      "Cross-Origin-Resource-Policy": "cross-origin",
      "Origin-Agent-Cluster": "?1",
      "Permissions-Policy": permissionsPolicy,
      "Referrer-Policy": "no-referrer",
      "X-Content-Type-Options": "nosniff",
      "X-DNS-Prefetch-Control": "off"
    ]
  }

  /// Merge host security headers with safe, filtered per-resource manifest headers.
  ///
  /// - Sanitizes `contentType` against control characters (CRLF injection).
  /// - Drops `speculation-rules`, `service-worker-allowed`, and any header attempting to
  ///   weaken host security headers.
  /// - Filters `link` to keep only safe in-tile relative paths (excluding `/.well-known/web-tiles/*`,
  ///   dot/double-slash traversal, malformed parameter smuggling, and `preconnect`/`dns-prefetch`).
  /// - Validates `sourcemap` as a safe in-tile relative path.
  /// - Intersects every manifest `content-security-policy` entry alongside host CSP so the
  ///   manifest can only further restrict the tile.
  static func mergedHeaders(
    contentType: String,
    contentLength: Int,
    manifestHeaders: [String: String]
  ) -> [String: String] {
    var headers = securityHeaders
    headers["Content-Type"] = sanitizedContentType(contentType)
    headers["Content-Length"] = "\(contentLength)"

    let sortedManifestHeaders = manifestHeaders.sorted {
      let lhsLower = $0.key.lowercased()
      let rhsLower = $1.key.lowercased()
      return lhsLower != rhsLower ? lhsLower < rhsLower : $0.key < $1.key
    }

    for (rawKey, rawValue) in sortedManifestHeaders {
      let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !key.isEmpty, !value.isEmpty, !containsControlChars(value) else { continue }
      applyManifestHeader(key: key, value: value, into: &headers)
    }

    return headers
  }

  /// Filters an RFC 8288 HTTP `Link` header so only safe in-tile relative path targets remain.
  static func filterLinkHeader(_ raw: String) -> String? {
    guard !containsControlChars(raw) else { return nil }

    let entries = splitLinkEntries(raw)
    var kept: [String] = []

    for entry in entries {
      let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
      guard trimmed.hasPrefix("<"),
            let closeIndex = trimmed.firstIndex(of: ">")
      else { continue }

      let targetStart = trimmed.index(after: trimmed.startIndex)
      let target = String(trimmed[targetStart..<closeIndex]).trimmingCharacters(in: .whitespaces)
      guard isSafeInTileRelativePath(target) else { continue }

      let params = String(trimmed[trimmed.index(after: closeIndex)...])
      guard isValidLinkParameters(params), !hasDisallowedLinkRelation(params) else { continue }

      kept.append(trimmed)
    }

    return kept.isEmpty ? nil : kept.joined(separator: ", ")
  }

  /// Creates an `HTTPURLResponse` carrying all host security headers merged with filtered manifest headers.
  static func secureResponse(
    url: URL,
    statusCode: Int = 200,
    contentType: String,
    contentLength: Int,
    manifestHeaders: [String: String] = [:]
  ) -> HTTPURLResponse? {
    let headers = mergedHeaders(
      contentType: contentType,
      contentLength: contentLength,
      manifestHeaders: manifestHeaders
    )
    return HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: headers)
  }

  // MARK: - Private Validation Helpers

  private static let disallowedLinkRels: Set<String> = [
    "preconnect",
    "dns-prefetch"
  ]

  private static func sanitizedContentType(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !containsControlChars(trimmed) else {
      return "application/octet-stream"
    }
    return trimmed
  }

  private static func applyManifestHeader(key: String, value: String, into headers: inout [String: String]) {
    switch key {
    case "content-security-policy":
      let existing = headers["Content-Security-Policy"] ?? contentSecurityPolicy
      headers["Content-Security-Policy"] = "\(existing), \(value)"
    case "link":
      if let filtered = filterLinkHeader(value) {
        if let existing = headers["Link"] {
          headers["Link"] = "\(existing), \(filtered)"
        } else {
          headers["Link"] = filtered
        }
      }
    case "sourcemap":
      if isSafeInTileRelativePath(value) { headers["SourceMap"] = value }
    case "content-language":
      headers["Content-Language"] = value
    case "content-disposition":
      headers["Content-Disposition"] = value
    case "supports-loading-mode":
      headers["Supports-Loading-Mode"] = value
    default:
      break
    }
  }

  private static func containsControlChars(_ value: String) -> Bool {
    value.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
  }

  /// Verifies that `raw` is a clean relative in-tile path:
  /// starts with `/`, contains no `//`, no `.` or `..` segments, no scheme/host/backslash/control
  /// characters, no encoded slashes, and does not target `/.well-known/web-tiles/*`.
  private static func isSafeInTileRelativePath(_ raw: String) -> Bool {
    guard raw.hasPrefix("/"),
          !raw.contains("//"),
          !raw.contains("://"),
          !raw.contains("\\"),
          !containsControlChars(raw),
          !raw.contains(where: { $0.isWhitespace })
    else { return false }

    guard let components = URLComponents(string: raw),
          components.scheme == nil,
          components.host == nil,
          components.user == nil,
          components.password == nil
    else { return false }

    let rawPath = raw
      .split(separator: "?", maxSplits: 1).first
      .flatMap { $0.split(separator: "#", maxSplits: 1).first }
      .map(String.init) ?? raw

    let onceDecoded = rawPath.removingPercentEncoding ?? rawPath
    let twiceDecoded = onceDecoded.removingPercentEncoding ?? onceDecoded

    for candidate in [rawPath, onceDecoded, twiceDecoded] {
      guard isCleanTilePathCandidate(candidate) else { return false }
    }
    return true
  }

  private static func isCleanTilePathCandidate(_ candidate: String) -> Bool {
    guard !candidate.contains("//"), !candidate.contains("\\") else { return false }
    let segments = candidate.split(separator: "/", omittingEmptySubsequences: false)
    guard !segments.contains("."), !segments.contains("..") else { return false }
    let lower = candidate.lowercased()
    if lower == "/.well-known/web-tiles" || lower.hasPrefix("/.well-known/web-tiles/") {
      return false
    }
    return true
  }

  /// Ensures trailing RFC 8288 Link parameters are either empty or start with `;`
  /// and contain no unquoted `<` or `>` characters (preventing `</a.css><https://evil.com>` smuggling).
  private static func isValidLinkParameters(_ params: String) -> Bool {
    let trimmed = params.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return true }
    guard trimmed.hasPrefix(";") else { return false }

    var inQuotes = false
    var escaped = false
    for character in trimmed {
      if escaped {
        escaped = false
        continue
      }
      if inQuotes {
        if character == "\\" { escaped = true } else if character == "\"" { inQuotes = false }
        continue
      }
      if character == "\"" {
        inQuotes = true
      } else if character == "<" || character == ">" {
        return false
      }
    }
    return !inQuotes
  }

  /// Splits an RFC 8288 Link header on top-level commas outside `<...>` and `"..."`.
  private static func splitLinkEntries(_ raw: String) -> [String] {
    var result: [String] = []
    var current = ""
    var inAngles = false
    var inQuotes = false
    var escaped = false

    for character in raw {
      if escaped {
        current.append(character)
        escaped = false
        continue
      }
      if inQuotes {
        current.append(character)
        escaped = (character == "\\")
        if character == "\"" { inQuotes = false }
        continue
      }
      if inAngles {
        current.append(character)
        if character == ">" { inAngles = false }
        continue
      }
      if character == "," {
        result.append(current)
        current = ""
      } else {
        inAngles = (character == "<")
        inQuotes = (character == "\"")
        current.append(character)
      }
    }

    if !current.isEmpty { result.append(current) }
    return result
  }

  private static func hasDisallowedLinkRelation(_ params: String) -> Bool {
    for param in params.split(separator: ";") {
      let parts = param.split(separator: "=", maxSplits: 1)
      guard parts.count == 2 else { continue }
      guard parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "rel" else { continue }

      var value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
      if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
        value = String(value.dropFirst().dropLast())
      }
      let relTokens = value.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
      if relTokens.contains(where: { disallowedLinkRels.contains($0) }) { return true }
    }
    return false
  }
}
