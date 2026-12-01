import Foundation
import Testing
@testable import Catbird

@Suite("Tile Security Policy and Size Resolver Tests")
struct TileSecurityAndSizeTests {
  @Test("Host CSP matches Nov 2026 spec and forbids popups, modals, downloads, and legacy directives")
  func hostCSPMatchNov2026SpecAndForbidsPopupsModalsDownloads() {
    let csp = TileSecurityPolicy.contentSecurityPolicy

    #expect(csp.contains("default-src 'self' blob: data:"))
    #expect(csp.contains("script-src 'self' blob: data: 'unsafe-inline' 'unsafe-eval' 'wasm-unsafe-eval'"))
    #expect(csp.contains("style-src 'self' blob: data: 'unsafe-inline'"))
    #expect(csp.contains("connect-src 'self' blob: data:"))
    #expect(csp.contains("frame-src 'self' blob: data:"))
    #expect(csp.contains("worker-src 'self'"))
    #expect(csp.contains("form-action 'self'"))
    #expect(csp.contains("manifest-src 'none'"))
    #expect(csp.contains("object-src 'none'"))
    #expect(csp.contains("base-uri 'self'"))
    #expect(csp.contains("webrtc 'block'"))
    #expect(csp.contains("sandbox allow-forms allow-same-origin allow-scripts"))

    #expect(!csp.contains("allow-popups"))
    #expect(!csp.contains("allow-modals"))
    #expect(!csp.contains("allow-downloads"))
    #expect(!csp.contains("form-src"))
    #expect(!csp.contains("script-src-attr"))
  }

  @Test("Security headers include Connection-Allowlist, COOP/CORP, OAC, and restricted Permissions-Policy")
  func securityHeadersIncludeConnectionAllowlistAndPermissionsPolicy() throws {
    let headers = TileSecurityPolicy.securityHeaders

    #expect(headers["Connection-Allowlist"] == "(response-origin)")
    #expect(headers["Referrer-Policy"] == "no-referrer")
    #expect(headers["X-Content-Type-Options"] == "nosniff")
    #expect(headers["X-DNS-Prefetch-Control"] == "off")
    #expect(headers["Cross-Origin-Opener-Policy"] == "same-origin")
    #expect(headers["Cross-Origin-Resource-Policy"] == "cross-origin")
    #expect(headers["Origin-Agent-Cluster"] == "?1")

    let permissions = try #require(headers["Permissions-Policy"])
    for feature in [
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
    ] {
      #expect(permissions.contains(feature), "Permissions-Policy missing \(feature)")
    }
  }

  @Test("Manifest headers drop speculation-rules, filter external Link entries, validate SourceMap, and intersect CSP")
  func manifestHeadersDropSpeculationRulesFilterLinkAndIntersectCSP() throws {
    let rawLink = [
      "</style.css>; rel=preload",
      "<https://evil.com>; rel=preconnect",
      "<//evil.com/x>; rel=preload",
      "</.well-known/web-tiles/link.js>; rel=preload",
      "</font.woff2>; rel=preload",
    ].joined(separator: ", ")

    #expect(
      TileSecurityPolicy.filterLinkHeader(rawLink)
        == "</style.css>; rel=preload, </font.woff2>; rel=preload"
    )
    #expect(TileSecurityPolicy.filterLinkHeader("<https://evil.com>; rel=preconnect") == nil)

    let mergedEvilMap = TileSecurityPolicy.mergedHeaders(
      contentType: "text/html; charset=utf-8",
      contentLength: 123,
      manifestHeaders: [
        "speculation-rules": "/rules.json",
        "service-worker-allowed": "/",
        "link": rawLink,
        "content-security-policy": "default-src *",
        "sourcemap": "https://evil.com/app.map",
        "content-language": "en",
        "referrer-policy": "unsafe-url",
        "connection-allowlist": "(*)",
      ]
    )

    let lowercasedKeys = Set(mergedEvilMap.keys.map { $0.lowercased() })
    #expect(!lowercasedKeys.contains("speculation-rules"))
    #expect(!lowercasedKeys.contains("service-worker-allowed"))
    #expect(!lowercasedKeys.contains("sourcemap"))

    #expect(mergedEvilMap["Link"] == "</style.css>; rel=preload, </font.woff2>; rel=preload")
    #expect(
      mergedEvilMap["Content-Security-Policy"]
        == "\(TileSecurityPolicy.contentSecurityPolicy), default-src *"
    )
    #expect(mergedEvilMap["Content-Language"] == "en")
    #expect(mergedEvilMap["Referrer-Policy"] == "no-referrer")
    #expect(mergedEvilMap["Connection-Allowlist"] == "(response-origin)")
    #expect(mergedEvilMap["Content-Type"] == "text/html; charset=utf-8")
    #expect(mergedEvilMap["Content-Length"] == "123")

    let mergedRelativeMap = TileSecurityPolicy.mergedHeaders(
      contentType: "text/javascript",
      contentLength: 42,
      manifestHeaders: [
        "sourcemap": "/app.js.map",
      ]
    )
    #expect(mergedRelativeMap["SourceMap"] == "/app.js.map")

    let url = try #require(URL(string: "wt-0123456789abcdef://tile/"))
    let response = try #require(
      TileSecurityPolicy.secureResponse(
        url: url,
        statusCode: 200,
        contentType: "text/html; charset=utf-8",
        contentLength: 123,
        manifestHeaders: ["content-language": "en"]
      )
    )
    #expect(response.statusCode == 200)
    #expect(response.value(forHTTPHeaderField: "Content-Language") == "en")
    #expect(response.value(forHTTPHeaderField: "Connection-Allowlist") == "(response-origin)")

    // Hardening regressions pinned from security audit:
    // 1. Reserved-path bypass via dot segments, percent-encoded dot, and interior double slashes
    let bypassLinks = [
      "</.well-known/./web-tiles/link.js>; rel=preload",
      "</.well-known/%2e/web-tiles/link.js>; rel=preload",
      "</.well-known//web-tiles/link.js>; rel=preload",
      "</style.css><https://evil.com>; rel=preload",
      "</ok.css>; rel=\"preload\""
    ].joined(separator: ", ")
    #expect(TileSecurityPolicy.filterLinkHeader(bypassLinks) == "</ok.css>; rel=\"preload\"")

    // 2. SourceMap rejects dot/double-slash bypasses
    for badMap in ["/.well-known/./web-tiles/link.js", "/.well-known/%2e/web-tiles/link.js", "/.well-known//web-tiles/link.js"] {
      let headers = TileSecurityPolicy.mergedHeaders(
        contentType: "text/javascript",
        contentLength: 10,
        manifestHeaders: ["sourcemap": badMap]
      )
      #expect(headers["SourceMap"] == nil, "Expected SourceMap \(badMap) to be dropped")
    }

    // 3. Content-Type CRLF control-char injection falls back safely & case-variant duplicate CSPs all intersect
    let hardenedHeaders = TileSecurityPolicy.mergedHeaders(
      contentType: "text/html\r\nX-Evil: 1",
      contentLength: 10,
      manifestHeaders: [
        "content-security-policy": "img-src 'self'",
        "Content-Security-Policy": "font-src 'none'"
      ]
    )
    #expect(hardenedHeaders["Content-Type"] == "application/octet-stream")
    let combinedCSP = try #require(hardenedHeaders["Content-Security-Policy"])
    #expect(combinedCSP.hasPrefix(TileSecurityPolicy.contentSecurityPolicy))
    #expect(combinedCSP.contains("img-src 'self'"))
    #expect(combinedCSP.contains("font-src 'none'"))
  }

  @Test("resolveSize enforces 48px floor, manifest/host precedence, rounding, and fitDimensions")
  func resolveSizeEnforcesFloorPrecedenceAndRounding() {
    #expect(TileSizeResolver.sizeFloor == 48)

    let fallback = TileSize(width: 320, height: 360)

    // Hidden-tile attacks: { width: 0, height: 1 } and { height: -500 } clamp to 48
    let tiny = TileSizeResolver.resolveSize(
      wantWidth: 0,
      wantHeight: 1,
      sizing: nil,
      limits: TileSizeLimits(),
      fallback: fallback
    )
    #expect(tiny == TileSize(width: 48, height: 48))

    let negative = TileSizeResolver.resolveSize(
      wantHeight: -500,
      sizing: nil,
      limits: TileSizeLimits(),
      fallback: fallback
    )
    #expect(negative.height == 48)
    #expect(negative.width == 320)

    // Huge request clamps to host limits.maxHeight
    let huge = TileSizeResolver.resolveSize(
      wantHeight: 99_999,
      sizing: nil,
      limits: TileSizeLimits(maxHeight: 560),
      fallback: fallback
    )
    #expect(huge.height == 560)

    // Extreme finite Doubles with unbounded host limits clamp safely without integer-overflow traps
    let extreme = TileSizeResolver.resolveSize(
      wantWidth: 1e30,
      wantHeight: .greatestFiniteMagnitude,
      sizing: nil,
      limits: TileSizeLimits(),
      fallback: fallback
    )
    #expect(extreme == TileSize(width: TileSizeResolver.maxSafeDimension, height: TileSizeResolver.maxSafeDimension))

    let extremeNegative = TileSizeResolver.resolveSize(
      wantWidth: -.greatestFiniteMagnitude,
      wantHeight: -1e30,
      sizing: nil,
      limits: TileSizeLimits(),
      fallback: fallback
    )
    #expect(extremeNegative == TileSize(width: 48, height: 48))

    // Contradicting manifest minHeight > maxHeight: minHeight wins
    let contradicting = TileSizing(minHeight: 500, maxHeight: 200)
    let resolvedContradicting = TileSizeResolver.resolveSize(
      sizing: contradicting,
      limits: TileSizeLimits(maxHeight: 900),
      fallback: fallback
    )
    #expect(resolvedContradicting.height == 500)

    // Host maxHeight beats manifest minHeight
    let hostWins = TileSizeResolver.resolveSize(
      sizing: contradicting,
      limits: TileSizeLimits(maxHeight: 400),
      fallback: fallback
    )
    #expect(hostWins.height == 400)

    // Rounding to whole CSS pixels
    let rounded = TileSizeResolver.resolveSize(
      wantWidth: 300.6,
      wantHeight: 250.4,
      sizing: nil,
      limits: TileSizeLimits(),
      fallback: fallback
    )
    #expect(rounded == TileSize(width: 301, height: 250))

    // effectiveLimits floor and max >= min clamp
    let effective = TileSizeResolver.effectiveLimits(
      TileSizeLimits(minWidth: 10, minHeight: 100, maxWidth: 20, maxHeight: 80)
    )
    #expect(effective == TileEffectiveLimits(minWidth: 48, minHeight: 100, maxWidth: 48, maxHeight: 100))

    // fitDimensions mapping
    let fitHeight = TileSizeResolver.fitDimensions(TileSizing(fit: .height))
    #expect(fitHeight.width == false && fitHeight.height == true)

    let fitWidth = TileSizeResolver.fitDimensions(TileSizing(fit: .width))
    #expect(fitWidth.width == true && fitWidth.height == false)

    let fitBoth = TileSizeResolver.fitDimensions(TileSizing(fit: .both))
    #expect(fitBoth.width == true && fitBoth.height == true)

    let fitNone = TileSizeResolver.fitDimensions(TileSizing(fit: .none))
    #expect(fitNone.width == false && fitNone.height == false)

    let fitNil = TileSizeResolver.fitDimensions(nil)
    #expect(fitNil.width == false && fitNil.height == false)
  }

  @Test("TileSizeNegotiator coalesces rapid bursts, merges width+height, and throttles >20 updates/5s")
  @MainActor
  func sizeNegotiatorCoalescesBurstsAndThrottlesThrashing() async throws {
    var grants: [TileSizeGrant] = []
    let negotiator = TileSizeNegotiator(
      sizing: nil,
      limits: TileSizeLimits(minWidth: 200, minHeight: 48, maxWidth: 800, maxHeight: 900),
      initialFallback: TileSize(width: 320, height: 360),
      coalesceDuration: .milliseconds(40),
      onGrant: { grant in
        grants.append(grant)
      }
    )

    // 3 rapid height requests within coalescing window -> 1 grant with height 620 answering all 3 IDs
    negotiator.submitRequest(id: "a", height: 500)
    negotiator.submitRequest(id: "b", height: 700)
    negotiator.submitRequest(id: "c", height: 620)

    for _ in 0..<50 where grants.isEmpty {
      try await Task.sleep(for: .milliseconds(20))
    }
    try await Task.sleep(for: .milliseconds(50))

    #expect(grants.count == 1)
    let firstGrant = try #require(grants.first)
    #expect(firstGrant.size.height == 620)
    #expect(firstGrant.size.width == 320)
    #expect(firstGrant.answeredIDs == ["a", "b", "c"])
    #expect(firstGrant.isThrottled == false)

    // Width request followed by height request in same burst preserves both dimensions
    grants.removeAll()
    negotiator.submitRequest(id: "w1", width: 450)
    negotiator.submitRequest(id: "h1", height: 510)

    for _ in 0..<50 where grants.isEmpty {
      try await Task.sleep(for: .milliseconds(20))
    }
    try await Task.sleep(for: .milliseconds(50))

    #expect(grants.count == 1)
    let mergedGrant = try #require(grants.first)
    #expect(mergedGrant.size == TileSize(width: 450, height: 510))
    #expect(mergedGrant.answeredIDs == ["w1", "h1"])
    #expect(negotiator.currentSize == TileSize(width: 450, height: 510))

    // Host limit update immediately re-settles against last requested size
    let resized = negotiator.updateLimits(TileSizeLimits(minWidth: 300, minHeight: 48, maxWidth: 360, maxHeight: 400))
    #expect(resized.size == TileSize(width: 360, height: 400))
    #expect(negotiator.currentSize == TileSize(width: 360, height: 400))

    // Thrash guard: >20 updates inside 5-second window throttles further changes while still answering IDs
    var currentTime = Date(timeIntervalSince1970: 1_700_000_000)
    var thrashGrants: [TileSizeGrant] = []
    let thrashNegotiator = TileSizeNegotiator(
      sizing: nil,
      limits: TileSizeLimits(minWidth: 320, minHeight: 48, maxWidth: 320, maxHeight: 900),
      initialFallback: TileSize(width: 320, height: 300),
      coalesceDuration: .zero,
      thrashWindow: 5.0,
      maxUpdatesPerWindow: 20,
      now: { currentTime },
      onGrant: { grant in
        thrashGrants.append(grant)
      }
    )

    for i in 1...20 {
      currentTime = currentTime.addingTimeInterval(0.1)
      thrashNegotiator.submitRequest(id: "ok-\(i)", height: Double(300 + i * 10))
    }
    #expect(thrashGrants.count == 20)
    #expect(thrashGrants.last?.isThrottled == false)
    #expect(thrashGrants.last?.size.height == 500)

    // 21st update within the 5-second window must throttle and hold height at 500 while still answering id
    currentTime = currentTime.addingTimeInterval(0.1)
    thrashNegotiator.submitRequest(id: "throttled-21", height: 750)
    #expect(thrashGrants.count == 21)
    let throttled = try #require(thrashGrants.last)
    #expect(throttled.isThrottled == true)
    #expect(throttled.size.height == 500)
    #expect(throttled.answeredIDs == ["throttled-21"])
    #expect(thrashNegotiator.isThrottled == true)
  }
}
