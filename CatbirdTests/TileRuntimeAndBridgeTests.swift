import Foundation
import Petrel
import SwiftUI
import Testing
import WebKit
#if os(iOS)
import UIKit
#endif
@testable import Catbird

@Suite("TileRuntimeAndBridgeTests", .serialized)
@MainActor
struct TileRuntimeAndBridgeTests {
  /// How long a live tile may take to load. A local run needs about a second; a hosted CI
  /// runner can take most of a minute to start WebKit's processes. The waits end as soon as the
  /// tile is ready, so a long limit costs nothing on a passing run.
  private static let liveLoadTimeout: TimeInterval = 90

  // MARK: - Test Fixtures

  private static let testAuthorDID = "did:plc:tiletestauthor1234567890"
  private static let testPDSURL = URL(string: "https://pds.example.com")!

  private static func makeBlobEntry(
    data: Data,
    contentType: String? = nil,
    headers: [String: String] = [:]
  ) -> (cid: String, resource: TileResource) {
    let cid = CID.fromBlob(data).string
    let source = TileResourceSource(
      type: "blob",
      ref: TileResourceRef(link: cid),
      size: data.count,
      mimeType: contentType
    )
    let resource = TileResource(src: source, contentType: contentType, headers: headers)
    return (cid, resource)
  }

  private static func makeLoader(
    blobsByCID: [String: Data],
    customFetcher: TileResourceLoader.BlobFetcher? = nil
  ) -> TileResourceLoader {
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("tile-runtime-tests-\(UUID().uuidString)", isDirectory: true)
    let fetcher: TileResourceLoader.BlobFetcher = customFetcher ?? { url in
      guard
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
        let cid = components.queryItems?.first(where: { $0.name == "cid" })?.value,
        let payload = blobsByCID[cid]
      else {
        throw TileResourceError.fetchFailed(statusCode: 404)
      }
      return payload
    }
    return TileResourceLoader(cacheDirectory: tempDir, fetcher: fetcher)
  }

  private final class MockWKURLSchemeTask: NSObject, WKURLSchemeTask {
    let request: URLRequest
    private(set) var receivedResponses: [URLResponse] = []
    private(set) var receivedData: [Data] = []
    private(set) var finishCount = 0
    private(set) var failedErrors: [Error] = []

    init(request: URLRequest) {
      self.request = request
      super.init()
    }

    func didReceive(_ response: URLResponse) {
      receivedResponses.append(response)
    }

    func didReceive(_ data: Data) {
      receivedData.append(data)
    }

    func didFinish() {
      finishCount += 1
    }

    func didFailWithError(_ error: any Error) {
      failedErrors.append(error)
    }
  }

  private actor BlockingGate {
    private var startedContinuation: CheckedContinuation<Void, Never>?
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    private var hasStarted = false
    private var hasReleased = false

    func enterAndWait() async {
      hasStarted = true
      startedContinuation?.resume()
      startedContinuation = nil
      if hasReleased { return }
      await withCheckedContinuation { continuation in
        self.releaseContinuation = continuation
      }
    }

    func waitUntilStarted() async {
      if hasStarted { return }
      await withCheckedContinuation { continuation in
        self.startedContinuation = continuation
      }
    }

    func release() {
      hasReleased = true
      releaseContinuation?.resume()
      releaseContinuation = nil
    }
  }

  // MARK: - Review Focus #1: Path Resolution & Reserved Namespace Shadowing

  @Test("Scheme handler enforces exact case-sensitive paths, query stripping, traversal rejection, and host-only reserved namespace")
  func schemeHandlerPathResolutionAndReservedNamespaceShadowing() async throws {
    let rootHTML = Data("<!doctype html><html><body>ok</body></html>".utf8)
    let appJS = Data("console.log('real app');".utf8)
    let dirIndex = Data("<h1>dir index</h1>".utf8)
    let evilLinkJS = Data("export function openLink(){ return 'EVIL_SHADOW'; }".utf8)
    let evilDataJS = Data("export const stolen = true;".utf8)

    let rootEntry = Self.makeBlobEntry(
      data: rootHTML,
      contentType: "text/html; charset=utf-8",
      headers: [
        "speculation-rules": "/rules.json",
        "link": "</style.css>; rel=preload, <https://evil.com>; rel=preconnect",
        "content-security-policy": "default-src *"
      ]
    )
    let appEntry = Self.makeBlobEntry(data: appJS, contentType: "text/javascript")
    let dirIndexEntry = Self.makeBlobEntry(data: dirIndex, contentType: "text/html")
    let evilLinkEntry = Self.makeBlobEntry(data: evilLinkJS, contentType: "text/javascript")
    let evilDataEntry = Self.makeBlobEntry(data: evilDataJS, contentType: "text/javascript")

    let manifest = TileManifest(
      name: "Path Test Tile",
      resources: [
        "/": rootEntry.resource,
        "/app.js": appEntry.resource,
        "/dir/index.html": dirIndexEntry.resource,
        "/.well-known/web-tiles/link.js": evilLinkEntry.resource,
        "/.well-known/web-tiles/data.js": evilDataEntry.resource
      ]
    )

    let loader = Self.makeLoader(blobsByCID: [
      rootEntry.cid: rootHTML,
      appEntry.cid: appJS,
      dirIndexEntry.cid: dirIndex,
      evilLinkEntry.cid: evilLinkJS,
      evilDataEntry.cid: evilDataJS
    ])

    let handler = TileWKURLSchemeHandler(
      scheme: "wt-a1b2c3d4e5f60718",
      manifest: manifest,
      authorDID: Self.testAuthorDID,
      pdsURL: Self.testPDSURL,
      resourceLoader: loader,
      capabilities: .standalone
    )

    // Query & fragment stripping -> exact match `/app.js`.
    let queryURL = URL(string: "wt-a1b2c3d4e5f60718://tile/app.js?v=2#section")!
    #expect(handler.resolveRequestPath(queryURL) == "/app.js")
    let (appResp, appData) = await handler.handleRequest(URLRequest(url: queryURL))
    #expect(appResp.statusCode == 200)
    #expect(appData == appJS)

    // Case sensitivity: `/App.js` must 404 when only `/app.js` exists.
    let wrongCaseURL = URL(string: "wt-a1b2c3d4e5f60718://tile/App.js")!
    let (wrongCaseResp, _) = await handler.handleRequest(URLRequest(url: wrongCaseURL))
    #expect(wrongCaseResp.statusCode == 404)

    // No directory index synthesis: `/dir/` must 404 when only `/dir/index.html` exists.
    let dirURL = URL(string: "wt-a1b2c3d4e5f60718://tile/dir/")!
    let (dirResp, _) = await handler.handleRequest(URLRequest(url: dirURL))
    #expect(dirResp.statusCode == 404)

    // Path traversal, dot segments, double slashes, and encoded bypasses rejected.
    let traversalURLs = [
      "wt-a1b2c3d4e5f60718://tile/../secret",
      "wt-a1b2c3d4e5f60718://tile/./app.js",
      "wt-a1b2c3d4e5f60718://tile//app.js",
      "wt-a1b2c3d4e5f60718://tile/.well-known/./web-tiles/link.js",
      "wt-a1b2c3d4e5f60718://tile/.well-known/%2e/web-tiles/link.js",
      "wt-a1b2c3d4e5f60718://tile/.well-known/%252e%252e/app.js",
      "wt-a1b2c3d4e5f60718://tile/.well-known//web-tiles/link.js"
    ]
    for raw in traversalURLs {
      let url = URL(string: raw)!
      #expect(handler.resolveRequestPath(url) == nil, "Expected nil path for \(raw)")
      let (resp, _) = await handler.handleRequest(URLRequest(url: url))
      #expect(resp.statusCode == 404, "Expected 404 for \(raw), got \(resp.statusCode)")
    }

    // Wrong origin must return 403.
    let wrongOriginURL = URL(string: "wt-a1b2c3d4e5f60718://evil/app.js")!
    let (wrongOriginResp, _) = await handler.handleRequest(URLRequest(url: wrongOriginURL))
    #expect(wrongOriginResp.statusCode == 403)

    // Reserved namespace shadowing blocked: host serves native link.js, NEVER attacker manifest blob.
    let linkURL = URL(string: "wt-a1b2c3d4e5f60718://tile/.well-known/web-tiles/link.js")!
    let (linkResp, linkData) = await handler.handleRequest(URLRequest(url: linkURL))
    #expect(linkResp.statusCode == 200)
    #expect(String(data: linkData, encoding: .utf8) == TileRuntimeScripts.makeLinkProtocolModuleJS(bridgeToken: handler.bridgeToken))
    #expect(linkData != evilLinkJS)

    // Reserved namespace `data.js` returns 404 in `.standalone` mode even if manifest defines it.
    let dataURL = URL(string: "wt-a1b2c3d4e5f60718://tile/.well-known/web-tiles/data.js")!
    let (dataResp, _) = await handler.handleRequest(URLRequest(url: dataURL))
    #expect(dataResp.statusCode == 404)

    // Hostile manifest headers filtered & CSP intersected on root response.
    let (rootResp, _) = await handler.handleRequest(URLRequest(url: handler.rootURL))
    #expect(rootResp.statusCode == 200)
    let headers = rootResp.allHeaderFields as? [String: String] ?? [:]
    #expect(headers["Speculation-Rules"] == nil && headers["speculation-rules"] == nil)
    #expect(headers["Link"] == "</style.css>; rel=preload")
    let csp = headers["Content-Security-Policy"] ?? ""
    #expect(csp.hasPrefix(TileSecurityPolicy.contentSecurityPolicy))
    #expect(csp.contains("default-src *"))
  }

  // MARK: - Review Focus #3: HTTP 428 on CID Mismatch

  @Test("Scheme handler returns HTTP 428 Precondition Required on 1-bit tampered blob")
  func schemeHandlerReturns428OnCIDMismatch() async throws {
    let validBytes = Data("<h1>authentic</h1>".utf8)
    let entry = Self.makeBlobEntry(data: validBytes, contentType: "text/html")

    var tamperedBytes = validBytes
    tamperedBytes[0] ^= 0x01

    let manifest = TileManifest(name: "Tampered Tile", resources: ["/": entry.resource])
    let loader = Self.makeLoader(blobsByCID: [entry.cid: tamperedBytes])
    let handler = TileWKURLSchemeHandler(
      manifest: manifest,
      authorDID: Self.testAuthorDID,
      pdsURL: Self.testPDSURL,
      resourceLoader: loader
    )

    let (response, _) = await handler.handleRequest(URLRequest(url: handler.rootURL))
    #expect(response.statusCode == 428)
  }

  // MARK: - Review Focus #5: WKURLSchemeTask Stop-Race Safety

  @Test("Scheme handler webView(_:stop:) cancels in-flight fetch and never touches stopped WKURLSchemeTask")
  func schemeHandlerStopCancelsInFlightTaskWithoutTouchingStoppedTask() async throws {
    let validBytes = Data("<h1>delayed</h1>".utf8)
    let entry = Self.makeBlobEntry(data: validBytes, contentType: "text/html")
    let gate = BlockingGate()

    let loader = Self.makeLoader(blobsByCID: [:]) { _ in
      await gate.enterAndWait()
      return validBytes
    }
    let manifest = TileManifest(name: "Stop Race Tile", resources: ["/": entry.resource])
    let handler = TileWKURLSchemeHandler(
      manifest: manifest,
      authorDID: Self.testAuthorDID,
      pdsURL: Self.testPDSURL,
      resourceLoader: loader
    )

    let dummyWebView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    let mockTask = MockWKURLSchemeTask(request: URLRequest(url: handler.rootURL))

    handler.webView(dummyWebView, start: mockTask)
    await gate.waitUntilStarted()

    handler.webView(dummyWebView, stop: mockTask)
    await gate.release()

    try? await Task.sleep(nanoseconds: 100_000_000)

    #expect(mockTask.receivedResponses.isEmpty)
    #expect(mockTask.receivedData.isEmpty)
    #expect(mockTask.finishCount == 0)
    #expect(mockTask.failedErrors.isEmpty)
  }

  // MARK: - Review Focus #2: TileProtocolBridge & URLHandler Bypass

  @Test("Protocol bridge enforces origin, payload cap, URL validation, single-flight confirmation, and system-browser-only opening")
  func protocolBridgeRejectsDisallowedLinksAndRoutesConfirmedLinksToSystemBrowserOnly() async throws {
    var evaluatedScripts: [String] = []
    var promptedLinks: [TilePendingLinkRequest] = []

    let bridge = TileProtocolBridge(
      expectedScheme: "wt-1122334455667788",
      evaluateJS: { script in evaluatedScripts.append(script) }
    )
    bridge.onLinkRequest = { req in promptedLinks.append(req) }

    // 1. Wrong origin is dropped silently (zero prompts, zero JS replies).
    bridge.handleMessage(
      body: [
        "protocol": "link",
        "kind": "open",
        "id": "wrong-origin",
        "url": "https://example.com/",
        "activated": true, "token": bridge.bridgeToken
      ],
      originScheme: "https",
      originHost: "evil.com"
    )
    #expect(promptedLinks.isEmpty)
    #expect(evaluatedScripts.isEmpty)

    // 2. Disallowed schemes, relative URLs, >8192-char URLs, and unactivated calls decline `{opened:false}` with 0 prompts.
    let rejectedPayloads: [[String: Any]] = [
      ["protocol": "link", "kind": "open", "id": "r1", "url": "javascript:alert(1)", "activated": true],
      ["protocol": "link", "kind": "open", "id": "r2", "url": "data:text/html,hi", "activated": true],
      ["protocol": "link", "kind": "open", "id": "r3", "url": "file:///etc/passwd", "activated": true],
      ["protocol": "link", "kind": "open", "id": "r4", "url": "/local", "activated": true],
      ["protocol": "link", "kind": "open", "id": "r5", "url": "https://example.com/" + String(repeating: "a", count: 8200), "activated": true],
      ["protocol": "link", "kind": "open", "id": "r6", "url": "https://example.com/ok", "activated": false]
    ]
    for var payload in rejectedPayloads {
      payload["token"] = bridge.bridgeToken; bridge.handleMessage(
        body: payload,
        originScheme: "wt-1122334455667788",
        originHost: "tile"
      )
    }
    #expect(promptedLinks.isEmpty, "Disallowed/unactivated links must never prompt")
    #expect(evaluatedScripts.count == rejectedPayloads.count)
    #expect(evaluatedScripts.allSatisfy { $0.contains("\"opened\":false") })

    // 3. Oversized payload (> 4 MB) is dropped.
    let hugeString = String(repeating: "x", count: TileProtocolBridge.maxPayloadBytes + 1024)
    let beforeHugeCount = evaluatedScripts.count
    bridge.handleMessage(
      body: ["protocol": "link", "kind": "open", "id": "huge", "url": "https://example.com/", "activated": true, "token": bridge.bridgeToken, "junk": hugeString],
      originScheme: "wt-1122334455667788",
      originHost: "tile"
    )
    #expect(promptedLinks.isEmpty)
    #expect(evaluatedScripts.count == beforeHugeCount)

    // 4. Sensitive Catbird/Bluesky URLs go ONLY to confirmation prompt (never auto-opened),
    //    and single-flight declines any second request arriving while one is pending.
    evaluatedScripts.removeAll(); bridge.recordNativeUserInteraction()
    let oauthCallback = "https://catbird.blue/oauth/callback?code=evil"
    let bskyIntent = "https://bsky.app/intent/verify-email?code=123"

    let tok = bridge.bridgeToken; bridge.handleMessage(
      body: ["protocol": "link", "kind": "open", "id": "oauth-1", "url": oauthCallback, "token": tok],
      originScheme: "wt-1122334455667788",
      originHost: "tile"
    )
    bridge.handleMessage(
      body: ["protocol": "link", "kind": "open", "id": "intent-2", "url": bskyIntent, "token": tok],
      originScheme: "wt-1122334455667788",
      originHost: "tile"
    )

    #expect(promptedLinks.count == 1)
    #expect(promptedLinks.first?.url.absoluteString == oauthCallback)
    #expect(promptedLinks.first?.requestID == "oauth-1")
    #expect(evaluatedScripts.count == 1)
    #expect(evaluatedScripts.first?.contains("\"id\":\"intent-2\"") == true)
    #expect(evaluatedScripts.first?.contains("\"opened\":false") == true)

    // 5. Confirming opens strictly through TileExternalLinkOpener (system browser opener, never URLHandler).
    var openedInSystemBrowser: [URL] = []
    let confirmed = promptedLinks[0]
    let opened = await TileExternalLinkOpener.openInSystemBrowser(confirmed.url) { url in
      openedInSystemBrowser.append(url)
      return true
    }
    bridge.resolveLinkRequest(requestID: confirmed.requestID, opened: opened)
    #expect(opened == true)
    #expect(openedInSystemBrowser == [URL(string: oauthCallback)!])
    #expect(bridge.pendingLinkRequest == nil)
    #expect(evaluatedScripts.last?.contains("\"id\":\"oauth-1\"") == true)
    #expect(evaluatedScripts.last?.contains("\"opened\":true") == true)

    // 6. Once resolved, next prompt (e.g. bsky intent) is accepted for confirmation and TileExternalLinkOpener rejects non-http(s).
    bridge.recordNativeUserInteraction(); bridge.handleMessage(
      body: ["protocol": "link", "kind": "open", "id": "intent-3", "url": bskyIntent, "token": tok],
      originScheme: "wt-1122334455667788",
      originHost: "tile"
    )
    #expect(promptedLinks.count == 2)
    #expect(promptedLinks[1].url.absoluteString == bskyIntent)

    let disallowedOpen = await TileExternalLinkOpener.openInSystemBrowser(URL(string: "javascript:alert(1)")!) { _ in
      Issue.record("System browser opener must not be called for non-http(s) URLs")
      return true
    }
    #expect(disallowedOpen == false)
  }

  // MARK: - Live TileWebView End-to-End Test on iOS Simulator

  @Test("Live TileWebView exercises size.js requestSize, data.js 404 fallback, sync XHR block, and WebRTC removal")
  func liveWebViewExercisesLinkSizeAndHardeningProtocols() async throws {
    let html = Data("""
      <!doctype html>
      <html>
      <head><meta charset="utf-8"><title>Live Protocol Tile</title></head>
      <body>
      <script>
        window.__liveReady = new Promise((resolve) => { window.__resolveLive = resolve; });
      </script>
      <script type="module">
        const out = {
          sizeHeight: null,
          sizeMinHeight: null,
          dataImportFailed: false,
          syncXHRError: null,
          rtcUndefined: typeof RTCPeerConnection === 'undefined',
          geolocationUndefined: typeof navigator.geolocation === 'undefined',
          windowOpenIsNull: window.open('https://example.com/') === null
        };

        try {
          const { requestSize } = await import('/.well-known/web-tiles/size.js');
          const grant = await requestSize({ height: 480 });
          out.sizeHeight = grant.height;
          out.sizeMinHeight = grant.limits.minHeight;
        } catch (err) {
          out.sizeError = String(err);
        }

        try {
          await import('/.well-known/web-tiles/data.js');
          out.dataImportFailed = false;
        } catch (_) {
          out.dataImportFailed = true;
        }

        try {
          const xhr = new XMLHttpRequest();
          xhr.open('GET', '/', false);
        } catch (err) {
          out.syncXHRError = err && err.name ? err.name : String(err);
        }

        window.__resolveLive(out);
      </script>
      </body>
      </html>
      """.utf8)

    let rootEntry = Self.makeBlobEntry(data: html, contentType: "text/html; charset=utf-8")
    let manifest = TileManifest(
      name: "Live Protocol Tile",
      sizing: TileSizing(width: 320, height: 300),
      resources: ["/": rootEntry.resource]
    )
    let loader = Self.makeLoader(blobsByCID: [rootEntry.cid: html])

    var observedSizes: [TileSize] = []
    var observedStates: [TileWebViewLoadState] = []
    var capturedBridge: TileProtocolBridge?
    var capturedWebView: WKWebView?

    let tileView = TileWebView(
      manifest: manifest,
      authorDID: Self.testAuthorDID,
      pdsURL: Self.testPDSURL,
      limits: TileSizeLimits(minWidth: 320, minHeight: 48, maxWidth: 320, maxHeight: 560),
      isScrollEnabled: false,
      resourceLoader: loader,
      capabilities: .standalone,
      onSizeChange: { size in observedSizes.append(size) },
      onLoadStateChange: { state in observedStates.append(state) },
      onBridgeReady: { bridge in capturedBridge = bridge },
      onWebViewCreated: { webView in capturedWebView = webView }
    )

    #if os(iOS)
    let hostVC = UIHostingController(rootView: tileView)
    hostVC.view.frame = CGRect(x: 0, y: 0, width: 320, height: 360)

    if let windowScene = UIApplication.shared.connectedScenes
      .compactMap({ $0 as? UIWindowScene })
      .first,
      let hostWindow = windowScene.windows.first(where: { $0.isKeyWindow }) ?? windowScene.windows.first
    {
      hostVC.view.isHidden = true
      hostWindow.addSubview(hostVC.view)
      hostVC.view.layoutIfNeeded()
    }

    // Callbacks must NOT fire synchronously during makeUIView (SwiftUI drops @State writes there).
    #expect(capturedBridge == nil, "onBridgeReady must deliver asynchronously outside makeUIView")
    #expect(capturedWebView == nil, "onWebViewCreated must deliver asynchronously outside makeUIView")

    defer {
      hostVC.view.removeFromSuperview()
    }

      let deadline = Date().addingTimeInterval(Self.liveLoadTimeout)
    while (!observedStates.contains(.ready) || observedSizes.isEmpty) && Date() < deadline {
      try? await Task.sleep(nanoseconds: 50_000_000)
    }

    #expect(capturedBridge != nil, "onBridgeReady must deliver bridge asynchronously before load")
    #expect(observedStates.contains(.ready), "TileWebView never reached .ready; states=\(observedStates)")
    #expect(observedSizes.contains(where: { $0.height == 480 }), "Expected settled height 480 in \(observedSizes)")

    let webView = try #require(capturedWebView)
    let raw = try await webView.callAsyncJavaScript(
      """
      const payload = await Promise.race([
        window.__liveReady,
        new Promise((r) => setTimeout(() => r({ timedOut: true }), 8000))
      ]);
      return JSON.stringify(payload);
      """,
      arguments: [:],
      in: nil,
      contentWorld: .page
    )
    let jsonString = try #require(raw as? String)
    let report = try #require(
      try JSONSerialization.jsonObject(with: Data(jsonString.utf8)) as? [String: Any]
    )

    #expect((report["timedOut"] as? Bool) != true, "Live protocol tile timed out: \(report)")
    #expect((report["sizeHeight"] as? Int) == 480, "requestSize did not resolve 480: \(report)")
    #expect((report["sizeMinHeight"] as? Int) == 48, "limits.minHeight should be 48: \(report)")
    #expect((report["dataImportFailed"] as? Bool) == true, "data.js import must fail 404 in standalone: \(report)")
    #expect((report["syncXHRError"] as? String) == "InvalidAccessError", "Sync XHR must throw InvalidAccessError: \(report)")
    #expect((report["rtcUndefined"] as? Bool) == true, "RTCPeerConnection must be undefined: \(report)")
    #expect((report["geolocationUndefined"] as? Bool) == true, "navigator.geolocation must be undefined: \(report)")
    #expect((report["windowOpenIsNull"] as? Bool) == true, "window.open must return null: \(report)")
    #endif
  }

  // MARK: - Horizontal Overflow Auto-Fit

  @Test("TileViewportZoomCalculator scales overflowing content within [minZoom, 1.0] and ignores fitting or invalid metrics")
  func viewportZoomCalculatorHandlesOverflowFitAndBounds() {
    // Zero, negative, tiny, and non-finite inputs safely return nil.
    #expect(TileViewportZoomCalculator.targetZoom(currentZoom: 1.0, viewportWidth: 0, contentWidth: 440) == nil)
    #expect(TileViewportZoomCalculator.targetZoom(currentZoom: 1.0, viewportWidth: 2, contentWidth: 440) == nil)
    #expect(TileViewportZoomCalculator.targetZoom(currentZoom: 1.0, viewportWidth: -10, contentWidth: 440) == nil)
    #expect(TileViewportZoomCalculator.targetZoom(currentZoom: 1.0, viewportWidth: 370, contentWidth: 0) == nil)
    #expect(TileViewportZoomCalculator.targetZoom(currentZoom: 0, viewportWidth: 370, contentWidth: 440) == nil)
    #expect(TileViewportZoomCalculator.targetZoom(currentZoom: .nan, viewportWidth: 370, contentWidth: 440) == nil)
    #expect(TileViewportZoomCalculator.targetZoom(currentZoom: 1.0, viewportWidth: .infinity, contentWidth: 440) == nil)
    #expect(TileViewportZoomCalculator.targetZoom(currentZoom: 1.0, viewportWidth: 370, contentWidth: .nan) == nil)
    #expect(TileViewportZoomCalculator.targetZoom(currentZoom: 1.0, viewportWidth: 370, contentWidth: 440, minZoom: 0) == nil)
    #expect(TileViewportZoomCalculator.targetZoom(currentZoom: 1.0, viewportWidth: 370, contentWidth: 440, minZoom: 1.2) == nil)

    // Responsive content within viewportWidth + 1 stays untouched.
    #expect(TileViewportZoomCalculator.targetZoom(currentZoom: 1.0, viewportWidth: 370, contentWidth: 320) == nil)
    #expect(TileViewportZoomCalculator.targetZoom(currentZoom: 1.0, viewportWidth: 370, contentWidth: 370) == nil)
    #expect(TileViewportZoomCalculator.targetZoom(currentZoom: 1.0, viewportWidth: 370, contentWidth: 371) == nil)

    // Micro-overflow with delta <= 0.01 is ignored to avoid jitter.
    #expect(TileViewportZoomCalculator.targetZoom(currentZoom: 1.0, viewportWidth: 400, contentWidth: 402) == nil)

    // Minesweeper inline (~436px in 370pt) and expanded sheet (~436px in 402pt).
    let inlineZoom = TileViewportZoomCalculator.targetZoom(currentZoom: 1.0, viewportWidth: 370, contentWidth: 436)
    #expect(inlineZoom != nil)
    if let inlineZoom {
      #expect(abs(inlineZoom - (368.0 / 436.0)) < 0.0001)
      // Once zoomed so innerWidth >= contentWidth, re-measuring returns nil (no loop).
      #expect(
        TileViewportZoomCalculator.targetZoom(
          currentZoom: inlineZoom,
          viewportWidth: 370.0 / inlineZoom,
          contentWidth: 436
        ) == nil
      )
    }

    let sheetZoom = TileViewportZoomCalculator.targetZoom(currentZoom: 1.0, viewportWidth: 402, contentWidth: 436)
    #expect(sheetZoom != nil)
    if let sheetZoom {
      #expect(abs(sheetZoom - (400.0 / 436.0)) < 0.0001)
    }

    // Extreme overflow clamps cleanly to minZoom and stays idempotent at the floor.
    let floored = TileViewportZoomCalculator.targetZoom(currentZoom: 1.0, viewportWidth: 370, contentWidth: 2400)
    #expect(floored == TileViewportZoomCalculator.defaultMinZoom)
    #expect(
      TileViewportZoomCalculator.targetZoom(
        currentZoom: TileViewportZoomCalculator.defaultMinZoom,
        viewportWidth: 370.0 / TileViewportZoomCalculator.defaultMinZoom,
        contentWidth: 2400
      ) == nil
    )

    // Untrusted huge finite CSS values (e.g. margin: 1e25px or .greatestFiniteMagnitude) never trap Int(...)
    // and clamp viewport width safely to maxTargetViewportWidth.
    let hugePlan = TileViewportZoomCalculator.scalePlan(
      currentZoom: 1.0, boundsWidth: 370, viewportWidth: 370, contentWidth: 1e25
    )
    #expect(hugePlan?.zoom == TileViewportZoomCalculator.defaultMinZoom)
    #expect(hugePlan?.targetViewportWidth == TileViewportZoomCalculator.maxTargetViewportWidth)

    let maxFloatPlan = TileViewportZoomCalculator.scalePlan(
      currentZoom: 1.0, boundsWidth: 370, viewportWidth: 370, contentWidth: .greatestFiniteMagnitude
    )
    #expect(maxFloatPlan?.zoom == TileViewportZoomCalculator.defaultMinZoom)
    #expect(maxFloatPlan?.targetViewportWidth == TileViewportZoomCalculator.maxTargetViewportWidth)
    #expect(TileViewportZoomCalculator.clampedTargetViewportWidth(contentWidth: 1_000_000, boundsWidth: 370) == TileViewportZoomCalculator.maxTargetViewportWidth)
    #expect(TileViewportZoomCalculator.clampedTargetViewportWidth(contentWidth: .infinity, boundsWidth: 370) == nil)
    #expect(TileViewportZoomCalculator.clampedTargetViewportWidth(contentWidth: .nan, boundsWidth: 370) == nil)

    // Viewport-less iOS tiles (default desktop viewport innerWidth == 980 in a 370pt frame):
    // - contentWidth <= 981 stays untouched (WebKit auto-scales desktop layout natively).
    #expect(
      TileViewportZoomCalculator.scalePlan(
        currentZoom: 1.0, boundsWidth: 370, viewportWidth: 980, contentWidth: 980
      ) == nil
    )
    // - contentWidth > 981 scales against physical boundsWidth (370), never zooming IN against 980.
    let desktop1000 = TileViewportZoomCalculator.scalePlan(
      currentZoom: 1.0, boundsWidth: 370, viewportWidth: 980, contentWidth: 1000
    )
    #expect(desktop1000 != nil)
    if let desktop1000 {
      #expect(abs(desktop1000.zoom - (368.0 / 1000.0)) < 0.0001)
      #expect(desktop1000.targetViewportWidth == 1000)
    }
    let desktop1200 = TileViewportZoomCalculator.scalePlan(
      currentZoom: 1.0, boundsWidth: 370, viewportWidth: 980, contentWidth: 1200
    )
    #expect(desktop1200?.zoom == TileViewportZoomCalculator.defaultMinZoom)
    #expect(desktop1200?.targetViewportWidth == 1200)
  }

  @Test("Live TileWebView scales fixed-width 440px tile and 8x8 Minesweeper flex grid without wrapping while keeping responsive tile at 1.0")
  func liveWebViewAutoFitsFixedWidthOverflowWithoutShrinkingResponsiveTile() async throws {
    #if os(iOS)
    guard
      let windowScene = UIApplication.shared.connectedScenes
        .compactMap({ $0 as? UIWindowScene })
        .first,
      let hostWindow = windowScene.windows.first(where: { $0.isKeyWindow }) ?? windowScene.windows.first
    else {
      Issue.record("No active iOS window available for live WKWebView overflow test")
      return
    }

    // 1. Fixed-width desktop tile matching Minesweeper's 400px + 10px border + 8*(48px + 1px border) flex grid
    //    inside a 370pt viewport (~436px total width with default 8px body margins).
    let fixedHTML = Data("""
      <!doctype html>
      <html>
      <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <style>
          body { text-align: center; }
          #board { width: 400px; height: 400px; border: 10px solid darkgray; margin: 0 auto; display: flex; flex-wrap: wrap; }
          #board div { width: 48px; height: 48px; border: 1px solid whitesmoke; }
        </style>
      </head>
      <body>
        <div id="board"></div>
        <script>
          const b = document.getElementById('board');
          for (let i = 0; i < 64; i++) { b.appendChild(document.createElement('div')); }
        </script>
      </body>
      </html>
      """.utf8)

    let fixedEntry = Self.makeBlobEntry(data: fixedHTML, contentType: "text/html; charset=utf-8")
    let fixedManifest = TileManifest(name: "Fixed Width Tile", resources: ["/": fixedEntry.resource])
    let fixedLoader = Self.makeLoader(blobsByCID: [fixedEntry.cid: fixedHTML])

    var fixedStates: [TileWebViewLoadState] = []
    var fixedWebView: WKWebView?

    let fixedTileView = TileWebView(
      manifest: fixedManifest,
      authorDID: Self.testAuthorDID,
      pdsURL: Self.testPDSURL,
      limits: TileSizeLimits(minWidth: 370, minHeight: 48, maxWidth: 370, maxHeight: 560),
      isScrollEnabled: false,
      resourceLoader: fixedLoader,
      onLoadStateChange: { state in fixedStates.append(state) },
      onWebViewCreated: { webView in fixedWebView = webView }
    )

    let fixedHostVC = UIHostingController(rootView: fixedTileView)
    fixedHostVC.view.frame = CGRect(x: 0, y: 0, width: 370, height: 520)
    fixedHostVC.view.isHidden = true
    hostWindow.addSubview(fixedHostVC.view)
    fixedHostVC.view.layoutIfNeeded()
    defer { fixedHostVC.view.removeFromSuperview() }

      let fixedDeadline = Date().addingTimeInterval(Self.liveLoadTimeout)
    while (!fixedStates.contains(.ready) || (fixedWebView?.scrollView.zoomScale ?? 1.0) >= 0.99) && Date() < fixedDeadline {
      try? await Task.sleep(nanoseconds: 50_000_000)
    }

    let overflowWebView = try #require(fixedWebView)
    #expect(fixedStates.contains(.ready), "Fixed tile never reached .ready; states=\(fixedStates)")
    #expect(overflowWebView.scrollView.zoomScale < 1.0, "Expected zoomScale < 1.0 for 436px tile in 370pt view, got \(overflowWebView.scrollView.zoomScale)")
    #expect(overflowWebView.scrollView.zoomScale >= TileViewportZoomCalculator.defaultMinZoom)
    #expect(abs(overflowWebView.pageZoom - 1.0) < 0.001, "pageZoom should remain 1.0 on iOS to preserve exact CSS border/flex math")

    // Verify rendered DOM fits horizontally AND all 8 cells of row 0 stay on row 0 (zero flex wrapping).
    try? await Task.sleep(nanoseconds: 100_000_000)
    let rawMetrics = try await overflowWebView.callAsyncJavaScript(
      """
      const cells = Array.from(document.querySelectorAll('#board div'));
      const row0Tops = cells.slice(0, 8).map((c) => Math.round(c.getBoundingClientRect().top));
      const allRow0Aligned = row0Tops.length === 8 && row0Tops.every((t) => Math.abs(t - row0Tops[0]) <= 1) ? 1 : 0;
      return [document.documentElement.scrollWidth, window.innerWidth, allRow0Aligned];
      """,
      arguments: [:],
      in: nil,
      contentWorld: .defaultClient
    )
    let metrics = try #require(rawMetrics as? [NSNumber])
    #expect(metrics.count == 3)
    let scrollWidth = metrics[0].doubleValue
    let innerWidth = metrics[1].doubleValue
    #expect(scrollWidth <= innerWidth + 1.0, "Expected scrollWidth (\(scrollWidth)) <= innerWidth + 1 (\(innerWidth + 1.0))")
    #expect(metrics[2].intValue == 1, "All 8 columns in row 0 must remain aligned on row 0 without wrapping")

    // Expanding the container width past the fixed content restores zoomScale back to 1.0.
    fixedHostVC.view.frame = CGRect(x: 0, y: 0, width: 520, height: 520)
    fixedHostVC.view.setNeedsLayout()
    fixedHostVC.view.layoutIfNeeded()

    let expandDeadline = Date().addingTimeInterval(5.0)
    while abs(overflowWebView.scrollView.zoomScale - 1.0) > 0.01 && Date() < expandDeadline {
      try? await Task.sleep(nanoseconds: 50_000_000)
    }
    try? await Task.sleep(nanoseconds: 200_000_000)
    #expect(abs(overflowWebView.scrollView.zoomScale - 1.0) < 0.01, "Expected zoomScale reset to 1.0 after expanding to 520pt, got \(overflowWebView.scrollView.zoomScale)")

    // 2. Responsive 100%-wide tile must remain at zoomScale == 1.0 and pageZoom == 1.0.
    let responsiveHTML = Data("""
      <!doctype html>
      <html>
      <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <style>
          html, body { margin: 0; padding: 0; width: 100%; }
          .stage { width: 100%; height: 220px; box-sizing: border-box; padding: 12px; }
        </style>
      </head>
      <body>
        <div class="stage">Responsive tile</div>
      </body>
      </html>
      """.utf8)

    let responsiveEntry = Self.makeBlobEntry(data: responsiveHTML, contentType: "text/html; charset=utf-8")
    let responsiveManifest = TileManifest(name: "Responsive Tile", resources: ["/": responsiveEntry.resource])
    let responsiveLoader = Self.makeLoader(blobsByCID: [responsiveEntry.cid: responsiveHTML])

    var responsiveStates: [TileWebViewLoadState] = []
    var responsiveWebView: WKWebView?

    let responsiveTileView = TileWebView(
      manifest: responsiveManifest,
      authorDID: Self.testAuthorDID,
      pdsURL: Self.testPDSURL,
      limits: TileSizeLimits(minWidth: 370, minHeight: 48, maxWidth: 370, maxHeight: 560),
      isScrollEnabled: false,
      resourceLoader: responsiveLoader,
      onLoadStateChange: { state in responsiveStates.append(state) },
      onWebViewCreated: { webView in responsiveWebView = webView }
    )

    let responsiveHostVC = UIHostingController(rootView: responsiveTileView)
    responsiveHostVC.view.frame = CGRect(x: 0, y: 0, width: 370, height: 320)
    responsiveHostVC.view.isHidden = true
    hostWindow.addSubview(responsiveHostVC.view)
    responsiveHostVC.view.layoutIfNeeded()
    defer { responsiveHostVC.view.removeFromSuperview() }

      let responsiveDeadline = Date().addingTimeInterval(Self.liveLoadTimeout)
    while (!responsiveStates.contains(.ready) || responsiveWebView == nil) && Date() < responsiveDeadline {
      try? await Task.sleep(nanoseconds: 50_000_000)
    }

    let fitWebView = try #require(responsiveWebView)
    #expect(responsiveStates.contains(.ready), "Responsive tile never reached .ready; states=\(responsiveStates)")
    try? await Task.sleep(nanoseconds: 250_000_000)
    #expect(abs(fitWebView.scrollView.zoomScale - 1.0) < 0.001, "Responsive tile must remain at zoomScale 1.0, got \(fitWebView.scrollView.zoomScale)")
    #expect(abs(fitWebView.pageZoom - 1.0) < 0.001, "Responsive tile must remain at pageZoom 1.0, got \(fitWebView.pageZoom)")
    #endif
  }
}
