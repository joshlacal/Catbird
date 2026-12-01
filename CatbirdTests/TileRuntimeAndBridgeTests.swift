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
    #expect(String(data: linkData, encoding: .utf8) == TileRuntimeScripts.linkProtocolModuleJS)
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
        "activated": true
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
    for payload in rejectedPayloads {
      bridge.handleMessage(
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
      body: ["protocol": "link", "kind": "open", "id": "huge", "url": "https://example.com/", "activated": true, "junk": hugeString],
      originScheme: "wt-1122334455667788",
      originHost: "tile"
    )
    #expect(promptedLinks.isEmpty)
    #expect(evaluatedScripts.count == beforeHugeCount)

    // 4. Sensitive Catbird/Bluesky URLs go ONLY to confirmation prompt (never auto-opened),
    //    and single-flight declines any second request arriving while one is pending.
    evaluatedScripts.removeAll()
    let oauthCallback = "https://catbird.blue/oauth/callback?code=evil"
    let bskyIntent = "https://bsky.app/intent/verify-email?code=123"

    bridge.handleMessage(
      body: ["protocol": "link", "kind": "open", "id": "oauth-1", "url": oauthCallback, "activated": true],
      originScheme: "wt-1122334455667788",
      originHost: "tile"
    )
    bridge.handleMessage(
      body: ["protocol": "link", "kind": "open", "id": "intent-2", "url": bskyIntent, "activated": true],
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
    bridge.handleMessage(
      body: ["protocol": "link", "kind": "open", "id": "intent-3", "url": bskyIntent, "activated": true],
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

    let deadline = Date().addingTimeInterval(15.0)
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
}
