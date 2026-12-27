import Foundation
import Security
import WebKit

// MARK: - TileRuntimeTransport

/// Boundary isolating the WebKit serving transport for a single ephemeral Web Tile run.
@MainActor
protocol TileRuntimeTransport: AnyObject {
  /// Ephemeral URL scheme (e.g. `wt-<16 lowercase hex chars>`) isolating this tile run.
  var scheme: String { get }

  /// Canonical origin string for this tile run (e.g. `wt-<nonce>://tile`).
  var origin: String { get }

  /// Root document URL loaded in the WebView (e.g. `wt-<nonce>://tile/`).
  var rootURL: URL { get }

  /// Registers this transport on the target WebView configuration prior to creating the `WKWebView`.
  func attach(to configuration: WKWebViewConfiguration)

  /// Cancels any in-flight tasks and tears down transport resources when the tile closes.
  func teardown()
}

extension TileRuntimeTransport {
  var origin: String {
    "\(scheme)://tile"
  }

  var rootURL: URL {
    URL(string: "\(scheme)://tile/")!
  }
}

// MARK: - TileSchemeGenerator

/// Generates unique per-run ephemeral custom URL schemes (`wt-<16 lowercase hex chars>`)
/// and unpredictable per-run bridge tokens.
enum TileSchemeGenerator {
  private static let hexDigits: [Character] = Array("0123456789abcdef")

  /// Returns a freshly generated RFC 3986 scheme of the form `"wt-"` followed by
  /// 16 lowercase hexadecimal characters backed by `SecRandomCopyBytes`.
  static func makeEphemeralScheme() -> String {
    "wt-\(randomHexString(byteCount: 8))"
  }

  /// Returns a freshly generated 256-bit (64 lowercase hexadecimal characters) per-run
  /// bridge token backed by `SecRandomCopyBytes`.
  static func makeBridgeToken() -> String {
    randomHexString(byteCount: 32)
  }

  private static func randomHexString(byteCount: Int) -> String {
    var randomBytes = [UInt8](repeating: 0, count: byteCount)
    let status = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)
    if status != errSecSuccess {
      var generator = SystemRandomNumberGenerator()
      for index in randomBytes.indices {
        randomBytes[index] = UInt8.random(in: UInt8.min ... UInt8.max, using: &generator)
      }
    }

    var hex = ""
    hex.reserveCapacity(randomBytes.count * 2)
    for byte in randomBytes {
      hex.append(hexDigits[Int(byte >> 4)])
      hex.append(hexDigits[Int(byte & 0x0F)])
    }
    return hex
  }
}

// MARK: - TileContentRuleListStore

enum TileContentRuleListError: LocalizedError, Sendable {
  case storeUnavailable
  case compilationReturnedNil

  var errorDescription: String? {
    switch self {
    case .storeUnavailable:
      return "WebKit content rule list store is unavailable."
    case .compilationReturnedNil:
      return "WebKit returned no compiled content rule list for Web Tiles egress blocking."
    }
  }
}

/// Compiles and caches the fail-closed `WKContentRuleList` blocking all external
/// HTTP/HTTPS and WebSocket egress from running Web Tiles.
actor TileContentRuleListStore {
  static let shared = TileContentRuleListStore()
  static let identifier = "blue.catbird.webtiles.egress-block.v1"

  static let rulesJSON = """
    [
      { "trigger": { "url-filter": "^https?://.*" }, "action": { "type": "block" } },
      { "trigger": { "url-filter": "^wss?://.*" }, "action": { "type": "block" } }
    ]
    """

  private var cachedRuleList: WKContentRuleList?
  private var inFlightCompilation: Task<WKContentRuleList, Error>?

  /// Returns the compiled egress-blocking `WKContentRuleList`, compiling once on `@MainActor`
  /// and caching the instance across tile runs. Throws on failure (fail-closed).
  func compiledRuleList() async throws -> WKContentRuleList {
    if let cachedRuleList {
      return cachedRuleList
    }

    if let inFlightCompilation {
      return try await inFlightCompilation.value
    }

    let task = Task { @MainActor in
      try await Self.compileOnMainActor()
    }
    inFlightCompilation = task

    do {
      let ruleList = try await task.value
      cachedRuleList = ruleList
      inFlightCompilation = nil
      return ruleList
    } catch {
      inFlightCompilation = nil
      throw error
    }
  }

  @MainActor
  private static func compileOnMainActor() async throws -> WKContentRuleList {
    guard let store = WKContentRuleListStore.default() else {
      throw TileContentRuleListError.storeUnavailable
    }
    guard
      let compiled = try await store.compileContentRuleList(
        forIdentifier: identifier,
        encodedContentRuleList: rulesJSON
      )
    else {
      throw TileContentRuleListError.compilationReturnedNil
    }
    return compiled
  }
}
