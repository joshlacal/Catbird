import Foundation
import OSLog
import WebKit

// MARK: - TileWKURLSchemeHandler

/// Hardened iOS 18+ / macOS 15.6+ `WKURLSchemeHandler` implementing `TileRuntimeTransport`.
///
/// Serves verified tile blobs on demand over an ephemeral `wt-<nonce>://tile/` origin,
/// intercepts `/.well-known/web-tiles/*` exclusively from the host, enforces exact
/// case-sensitive paths with traversal rejection, returns HTTP `428` on CID mismatch,
/// and guarantees stopped `WKURLSchemeTask`s are never touched after `webView(_:stop:)`.
@MainActor
final class TileWKURLSchemeHandler: NSObject, WKURLSchemeHandler, TileRuntimeTransport {
  let scheme: String

  private let manifest: TileManifest
  private let authorDID: String
  private let pdsURL: URL
  private let resourceLoader: TileResourceLoader
  private let capabilities: TileProtocolCapabilities
  private let tileLogger = Logger(subsystem: "blue.catbird", category: "TileWKURLSchemeHandler")

  private var activeTasks: [ObjectIdentifier: Task<Void, Never>] = [:]
  private var stoppedTasks: Set<ObjectIdentifier> = []
  private var isTornDown = false

  init(
    scheme: String = TileSchemeGenerator.makeEphemeralScheme(),
    manifest: TileManifest,
    authorDID: String,
    pdsURL: URL,
    resourceLoader: TileResourceLoader = .shared,
    capabilities: TileProtocolCapabilities = .standalone
  ) {
    self.scheme = scheme
    self.manifest = manifest
    self.authorDID = authorDID
    self.pdsURL = pdsURL
    self.resourceLoader = resourceLoader
    self.capabilities = capabilities
    super.init()
  }

  // MARK: - TileRuntimeTransport

  func attach(to configuration: WKWebViewConfiguration) {
    configuration.setURLSchemeHandler(self, forURLScheme: scheme)
  }

  func teardown() {
    isTornDown = true
    for (taskID, task) in activeTasks {
      stoppedTasks.insert(taskID)
      task.cancel()
    }
    activeTasks.removeAll()
  }

  // MARK: - Path Validation

  /// Returns `true` strictly when `url` matches `<scheme>://tile` with no credentials or port.
  func isExpectedOrigin(_ url: URL) -> Bool {
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return false
    }
    guard let urlScheme = components.scheme, urlScheme.lowercased() == scheme.lowercased() else {
      return false
    }
    guard let urlHost = components.host, urlHost.lowercased() == "tile" else {
      return false
    }
    return components.user == nil && components.password == nil && components.port == nil
  }

  /// Validates `url` against the tile's ephemeral origin and extracts an exact, case-sensitive,
  /// query/fragment-stripped in-tile path. Rejects `.` / `..` segments, `//`, backslashes,
  /// control characters, and encoded-slash/double-encoded traversal bypasses.
  func resolveRequestPath(_ url: URL) -> String? {
    guard isExpectedOrigin(url) else { return nil }
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return nil
    }

    let rawEncodedPath = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
    guard
      let onceDecoded = rawEncodedPath.removingPercentEncoding,
      let twiceDecoded = onceDecoded.removingPercentEncoding
    else {
      return nil
    }

    // Reject encoded path-separator smuggling (e.g. `%2f` / `%2F`).
    let rawSlashCount = rawEncodedPath.filter { $0 == "/" }.count
    let decodedSlashCount = onceDecoded.filter { $0 == "/" }.count
    guard rawSlashCount == decodedSlashCount else { return nil }

    for candidate in [rawEncodedPath, onceDecoded, twiceDecoded] {
      guard Self.isCleanPathCandidate(candidate) else { return nil }
    }

    return onceDecoded
  }

  // MARK: - Request Handling

  /// Resolves and serves a tile HTTP request with Nov 2026 security headers and on-demand CID verification.
  func handleRequest(_ request: URLRequest) async -> (HTTPURLResponse, Data) {
    guard let url = request.url else {
      return makeTextResponse(url: rootURL, statusCode: 400, body: "Bad Request")
    }

    guard isExpectedOrigin(url) else {
      return makeTextResponse(url: url, statusCode: 403, body: "Forbidden")
    }

    guard let path = resolveRequestPath(url) else {
      return makeTextResponse(url: url, statusCode: 404, body: "Not Found")
    }

    if let reservedResponse = serveReservedProtocolModuleIfMatched(path: path, url: url) {
      return reservedResponse
    }

    return await serveManifestResource(path: path, url: url)
  }

  // MARK: - WKURLSchemeHandler

  func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
    let taskID = ObjectIdentifier(urlSchemeTask)
    guard !isTornDown, !stoppedTasks.contains(taskID) else { return }

    let request = urlSchemeTask.request
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      let (response, data) = await self.handleRequest(request)
      self.activeTasks.removeValue(forKey: taskID)
      if self.stoppedTasks.remove(taskID) != nil || Task.isCancelled || self.isTornDown {
        return
      }
      urlSchemeTask.didReceive(response)
      urlSchemeTask.didReceive(data)
      urlSchemeTask.didFinish()
    }
    activeTasks[taskID] = task
  }

  func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
    let taskID = ObjectIdentifier(urlSchemeTask)
    stoppedTasks.insert(taskID)
    activeTasks.removeValue(forKey: taskID)?.cancel()
  }

  // MARK: - Private Helpers

  private func serveReservedProtocolModuleIfMatched(
    path: String,
    url: URL
  ) -> (HTTPURLResponse, Data)? {
    let lowerPath = path.lowercased()
    guard lowerPath == "/.well-known/web-tiles" || lowerPath.hasPrefix("/.well-known/web-tiles/") else {
      return nil
    }

    switch path {
    case "/.well-known/web-tiles/link.js":
      return makeScriptResponse(url: url, source: TileRuntimeScripts.linkProtocolModuleJS)
    case "/.well-known/web-tiles/size.js":
      return makeScriptResponse(url: url, source: TileRuntimeScripts.sizeProtocolModuleJS)
    case "/.well-known/web-tiles/data.js":
      return makeTextResponse(url: url, statusCode: 404, body: "Not Found")
    default:
      return makeTextResponse(url: url, statusCode: 404, body: "Not Found")
    }
  }

  private func serveManifestResource(path: String, url: URL) async -> (HTTPURLResponse, Data) {
    guard let resource = manifest.resources[path], let cid = resource.src.cidString else {
      return makeTextResponse(url: url, statusCode: 404, body: "Not Found")
    }

    let contentType = resource.resolvedContentType(for: path)

    do {
      let cached = try await resourceLoader.loadResource(
        cid: cid,
        contentType: contentType,
        expectedSize: resource.src.size,
        authorDID: authorDID,
        pdsURL: pdsURL
      )
      guard
        let response = TileSecurityPolicy.secureResponse(
          url: url,
          statusCode: 200,
          contentType: cached.contentType,
          contentLength: cached.data.count,
          manifestHeaders: resource.headers
        )
      else {
        return makeTextResponse(url: url, statusCode: 500, body: "Internal Error")
      }
      return (response, cached.data)
    } catch is CancellationError {
      return makeTextResponse(url: url, statusCode: 499, body: "Cancelled")
    } catch TileResourceError.cidMismatch {
      tileLogger.error("CID integrity mismatch for tile path \(path, privacy: .public)")
      return makeTextResponse(url: url, statusCode: 428, body: "Precondition Required")
    } catch TileResourceError.blobTooLarge {
      tileLogger.error("Blob exceeded size limit for tile path \(path, privacy: .public)")
      return makeTextResponse(url: url, statusCode: 413, body: "Payload Too Large")
    } catch let urlError as URLError where urlError.code == .timedOut {
      tileLogger.error("Timeout fetching tile path \(path, privacy: .public)")
      return makeTextResponse(url: url, statusCode: 504, body: "Gateway Timeout")
    } catch {
      tileLogger.error("Failed loading tile path \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return makeTextResponse(url: url, statusCode: 502, body: "Bad Gateway")
    }
  }

  private func makeScriptResponse(url: URL, source: String) -> (HTTPURLResponse, Data) {
    let data = Data(source.utf8)
    let response = TileSecurityPolicy.secureResponse(
      url: url,
      statusCode: 200,
      contentType: "text/javascript; charset=utf-8",
      contentLength: data.count
    ) ?? HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
    return (response, data)
  }

  private func makeTextResponse(url: URL, statusCode: Int, body: String) -> (HTTPURLResponse, Data) {
    let data = Data(body.utf8)
    let response = TileSecurityPolicy.secureResponse(
      url: url,
      statusCode: statusCode,
      contentType: "text/plain; charset=utf-8",
      contentLength: data.count
    ) ?? HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: nil)!
    return (response, data)
  }

  private static func isCleanPathCandidate(_ candidate: String) -> Bool {
    guard
      candidate.hasPrefix("/"),
      !candidate.contains("//"),
      !candidate.contains("\\"),
      !candidate.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
    else {
      return false
    }
    let segments = candidate.split(separator: "/", omittingEmptySubsequences: false)
    return !segments.contains(".") && !segments.contains("..")
  }
}

// MARK: - Legacy TileURLSchemeHandler (retained until Task 6 removes old TileLiveView)

/// Serves tile resources from local cache via a custom URL scheme
/// Each tile gets a unique scheme (e.g., tile-{cid}://) for origin isolation
#if compiler(>=6.2)
@available(iOS 26.0, macOS 26.0, *)
struct TileURLSchemeHandler: URLSchemeHandler {
  typealias TaskSequence = AsyncThrowingStream<URLSchemeTaskResult, Error>

  private let resources: [String: CachedTileResource]
  private let logger = Logger(subsystem: "blue.catbird", category: "TileURLSchemeHandler")

  init(resources: [String: CachedTileResource]) {
    self.resources = resources
  }

  func reply(for request: URLRequest) -> TaskSequence {
    let resources = self.resources

    return AsyncThrowingStream { continuation in
      let path = request.url?.path ?? "/"
      let normalizedPath = path.isEmpty ? "/" : path

      guard let resource = resources[normalizedPath] else {
        let errorResponse = HTTPURLResponse(
          url: request.url ?? URL(string: "about:blank")!,
          statusCode: 404,
          httpVersion: "HTTP/1.1",
          headerFields: ["Content-Type": "text/plain"]
        )!
        continuation.yield(.response(errorResponse))
        continuation.yield(.data(Data("Not Found".utf8)))
        continuation.finish()
        return
      }

      guard
        let response = TileSecurityPolicy.secureResponse(
          url: request.url ?? URL(string: "about:blank")!,
          contentType: resource.contentType,
          contentLength: resource.data.count
        )
      else {
        continuation.finish()
        return
      }

      continuation.yield(.response(response))
      continuation.yield(.data(resource.data))
      continuation.finish()
    }
  }

  /// Generate the custom URL scheme for a tile CID
  static func scheme(for tileCID: String) -> String {
    let sanitized = tileCID
      .replacingOccurrences(of: ":", with: "")
      .prefix(16)
    return "tile-\(sanitized)"
  }
}
#else
struct TileURLSchemeHandler {
  init(resources: [String: CachedTileResource]) {}
  static func scheme(for tileCID: String) -> String {
    let sanitized = tileCID
      .replacingOccurrences(of: ":", with: "")
      .prefix(16)
    return "tile-\(sanitized)"
  }
}
#endif
