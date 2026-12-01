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
    "sandbox allow-forms allow-same-origin allow-scripts",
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
    "sync-xhr=()",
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
      "X-DNS-Prefetch-Control": "off",
    ]
  }

  /// Merge host security headers with safe, filtered per-resource manifest headers.
  ///
  /// - Drops `speculation-rules`, `service-worker-allowed`, and any header attempting to
  ///   weaken host security headers.
  /// - Filters `link` to keep only safe in-tile relative paths (excluding `/.well-known/web-tiles/*`
  ///   and network hints like `preconnect`/`dns-prefetch`).
  /// - Validates `sourcemap` as a safe in-tile relative path.
  /// - Intersects manifest `content-security-policy` alongside host CSP (`hostCSP, manifestCSP`)
  ///   so the manifest can only further restrict the tile.
  static func mergedHeaders(
    contentType: String,
    contentLength: Int,
    manifestHeaders: [String: String]
  ) -> [String: String] {
    var headers = securityHeaders
    headers["Content-Type"] = contentType
    headers["Content-Length"] = "\(contentLength)"

    let sortedManifestHeaders = manifestHeaders.sorted {
      $0.key.lowercased() < $1.key.lowercased()
    }

    for (rawKey, rawValue) in sortedManifestHeaders {
      let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !key.isEmpty, !value.isEmpty, !containsControlChars(value) else {
        continue
      }

      switch key {
      case "content-security-policy":
        headers["Content-Security-Policy"] = "\(contentSecurityPolicy), \(value)"
      case "link":
        if let filtered = filterLinkHeader(value) {
          headers["Link"] = filtered
        }
      case "sourcemap":
        if isSafeInTileRelativePath(value) {
          headers["SourceMap"] = value
        }
      case "content-language":
        headers["Content-Language"] = value
      case "content-disposition":
        headers["Content-Disposition"] = value
      case "supports-loading-mode":
        headers["Supports-Loading-Mode"] = value
      default:
        // Drop speculation-rules, service-worker-allowed, and any host-controlled or unknown headers.
        continue
      }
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
      else {
        continue
      }

      let targetStart = trimmed.index(after: trimmed.startIndex)
      let target = String(trimmed[targetStart..<closeIndex]).trimmingCharacters(in: .whitespaces)
      guard isSafeInTileRelativePath(target) else { continue }

      let paramsSubstring = trimmed[trimmed.index(after: closeIndex)...]
      if hasDisallowedLinkRelation(String(paramsSubstring)) {
        continue
      }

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

    return HTTPURLResponse(
      url: url,
      statusCode: statusCode,
      httpVersion: "HTTP/1.1",
      headerFields: headers
    )
  }

  // MARK: - Private Validation Helpers

  private static let disallowedLinkRels: Set<String> = [
    "preconnect",
    "dns-prefetch",
  ]

  private static func containsControlChars(_ value: String) -> Bool {
    value.unicodeScalars.contains { scalar in
      scalar.value < 0x20 || scalar.value == 0x7F
    }
  }

  /// Verifies that `raw` is a clean relative in-tile path:
  /// starts with `/`, not `//`, no scheme/host/backslash/control characters,
  /// no `..` traversal, and not inside the reserved `/.well-known/web-tiles/` namespace.
  private static func isSafeInTileRelativePath(_ raw: String) -> Bool {
    guard raw.hasPrefix("/"),
          !raw.hasPrefix("//"),
          !raw.contains("://"),
          !raw.contains("\\"),
          !containsControlChars(raw),
          !raw.contains(where: { $0.isWhitespace })
    else {
      return false
    }

    guard let components = URLComponents(string: raw),
          components.scheme == nil,
          components.host == nil,
          components.user == nil,
          components.password == nil
    else {
      return false
    }

    let rawPath = raw
      .split(separator: "?", maxSplits: 1).first
      .flatMap { $0.split(separator: "#", maxSplits: 1).first }
      .map(String.init) ?? raw

    let decodedPath = rawPath.removingPercentEncoding ?? rawPath

    for candidate in [rawPath, decodedPath] {
      if candidate.hasPrefix("//") || candidate.contains("\\") {
        return false
      }
      let segments = candidate.split(separator: "/", omittingEmptySubsequences: false)
      if segments.contains("..") {
        return false
      }
      let lower = candidate.lowercased()
      if lower == "/.well-known/web-tiles" || lower.hasPrefix("/.well-known/web-tiles/") {
        return false
      }
    }

    return true
  }

  /// Splits an RFC 8288 Link header on top-level commas outside `<...>` and `"..."`.
  private static func splitLinkEntries(_ raw: String) -> [String] {
    var result: [String] = []
    var current = ""
    var inAngles = false
    var inQuotes = false
    var escaped = false

    for ch in raw {
      if escaped {
        current.append(ch)
        escaped = false
        continue
      }
      if inQuotes {
        current.append(ch)
        if ch == "\\" {
          escaped = true
        } else if ch == "\"" {
          inQuotes = false
        }
        continue
      }
      if inAngles {
        current.append(ch)
        if ch == ">" {
          inAngles = false
        }
        continue
      }

      switch ch {
      case "<":
        inAngles = true
        current.append(ch)
      case "\"":
        inQuotes = true
        current.append(ch)
      case ",":
        result.append(current)
        current = ""
      default:
        current.append(ch)
      }
    }

    if !current.isEmpty {
      result.append(current)
    }
    return result
  }

  private static func hasDisallowedLinkRelation(_ params: String) -> Bool {
    for param in params.split(separator: ";") {
      let parts = param.split(separator: "=", maxSplits: 1)
      guard parts.count == 2 else { continue }
      let name = parts[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard name == "rel" else { continue }

      var value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
      if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
        value = String(value.dropFirst().dropLast())
      }
      let relTokens = value.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
      if relTokens.contains(where: { disallowedLinkRels.contains($0) }) {
        return true
      }
    }
    return false
  }
}
