import Foundation
import Testing
import WebKit
#if os(iOS)
import UIKit
#endif
@testable import Catbird

@Suite("TileWebKitSmokeTests", .serialized)
@MainActor
struct TileWebKitSmokeTests {

  // MARK: - Helpers

  private static let hardeningUserScriptSource = """
    (function () {
      'use strict';
      const rtcProps = [
        'RTCPeerConnection',
        'webkitRTCPeerConnection',
        'mozRTCPeerConnection',
        'RTCDataChannel',
        'RTCSessionDescription',
        'RTCIceCandidate',
        'RTCIceTransport'
      ];
      for (const prop of rtcProps) {
        try {
          Object.defineProperty(globalThis, prop, {
            value: undefined,
            writable: false,
            configurable: false
          });
        } catch (_) {
          try { delete globalThis[prop]; } catch (_) {}
        }
      }
      try {
        Object.defineProperty(window, 'open', {
          value: function () { return null; },
          writable: false,
          configurable: false
        });
      } catch (_) {
        window.open = function () { return null; };
      }
    })();
    """

  private struct MockResource {
    let contentType: String
    let data: Data
  }

  @MainActor
  private final class InMemoryTileSchemeTransport: NSObject, WKURLSchemeHandler, TileRuntimeTransport {
    let scheme: String
    private let resources: [String: MockResource]
    private let includeCSP: Bool
    private(set) var requestedPaths: [String] = []
    private(set) var isTornDown = false

    init(
      scheme: String = TileSchemeGenerator.makeEphemeralScheme(),
      resources: [String: MockResource],
      includeCSP: Bool = true
    ) {
      self.scheme = scheme
      self.resources = resources
      self.includeCSP = includeCSP
      super.init()
    }

    func attach(to configuration: WKWebViewConfiguration) {
      configuration.setURLSchemeHandler(self, forURLScheme: scheme)
    }

    func teardown() {
      isTornDown = true
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
      guard !isTornDown, let url = urlSchemeTask.request.url else {
        return
      }

      guard url.scheme?.lowercased() == scheme.lowercased(), url.host?.lowercased() == "tile" else {
        let forbidden = HTTPURLResponse(
          url: url,
          statusCode: 403,
          httpVersion: "HTTP/1.1",
          headerFields: ["Content-Type": "text/plain; charset=utf-8"]
        )!
        urlSchemeTask.didReceive(forbidden)
        urlSchemeTask.didReceive(Data("Forbidden".utf8))
        urlSchemeTask.didFinish()
        return
      }

      // Foundation URL.path strips ?query and #fragment automatically.
      let rawPath = url.path
      let normalizedPath = rawPath.isEmpty ? "/" : rawPath
      requestedPaths.append(normalizedPath)

      var headers: [String: String] = [
        "Connection-Allowlist": "(response-origin)",
        "Referrer-Policy": "no-referrer",
        "X-Content-Type-Options": "nosniff",
        "X-DNS-Prefetch-Control": "off",
        "Cross-Origin-Opener-Policy": "same-origin",
        "Cross-Origin-Resource-Policy": "cross-origin",
        "Origin-Agent-Cluster": "?1",
      ]
      if includeCSP {
        headers["Content-Security-Policy"] = TileSecurityPolicy.contentSecurityPolicy
      }

      guard let resource = resources[normalizedPath] else {
        headers["Content-Type"] = "text/plain; charset=utf-8"
        let notFound = HTTPURLResponse(
          url: url,
          statusCode: 404,
          httpVersion: "HTTP/1.1",
          headerFields: headers
        )!
        urlSchemeTask.didReceive(notFound)
        urlSchemeTask.didReceive(Data("Not Found".utf8))
        urlSchemeTask.didFinish()
        return
      }

      headers["Content-Type"] = resource.contentType
      headers["Content-Length"] = "\(resource.data.count)"

      let response = HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: "HTTP/1.1",
        headerFields: headers
      )!
      urlSchemeTask.didReceive(response)
      urlSchemeTask.didReceive(resource.data)
      urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
      // Responses above complete synchronously; nothing in flight to cancel.
    }
  }

  @MainActor
  private final class NavigationWaiter: NSObject, WKNavigationDelegate, WKUIDelegate {
    private let expectedScheme: String
    private var continuation: CheckedContinuation<Void, Error>?

    init(expectedScheme: String) {
      self.expectedScheme = expectedScheme
      super.init()
    }

    func waitForFinish(timeoutSeconds: UInt64 = 60) async throws {
      try await withCheckedThrowingContinuation { continuation in
        self.continuation = continuation
        Task { @MainActor [weak self] in
          try? await Task.sleep(nanoseconds: timeoutSeconds * 1_000_000_000)
          guard let self, let pending = self.continuation else { return }
          self.continuation = nil
          pending.resume(throwing: SmokeTestError.navigationTimeout)
        }
      }
    }

    func webView(
      _ webView: WKWebView,
      decidePolicyFor navigationAction: WKNavigationAction,
      decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
      guard let url = navigationAction.request.url else {
        decisionHandler(.cancel)
        return
      }
      if url.scheme?.lowercased() == expectedScheme.lowercased(), url.host?.lowercased() == "tile" {
        decisionHandler(.allow)
      } else {
        decisionHandler(.cancel)
      }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
      guard let pending = continuation else { return }
      continuation = nil
      pending.resume(returning: ())
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
      guard let pending = continuation else { return }
      continuation = nil
      pending.resume(throwing: error)
    }

    func webView(
      _ webView: WKWebView,
      didFailProvisionalNavigation navigation: WKNavigation!,
      withError error: Error
    ) {
      guard let pending = continuation else { return }
      continuation = nil
      pending.resume(throwing: error)
    }

    func webView(
      _ webView: WKWebView,
      createWebViewWith configuration: WKWebViewConfiguration,
      for navigationAction: WKNavigationAction,
      windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
      nil
    }
  }

  private enum SmokeTestError: Error, CustomStringConvertible {
    case navigationTimeout
    case unexpectedJavaScriptResult(String)

    var description: String {
      switch self {
      case .navigationTimeout:
        return "WKWebView navigation timed out"
      case .unexpectedJavaScriptResult(let detail):
        return "Unexpected JS result: \(detail)"
      }
    }
  }

  private func makeHardenedWebView(
    transport: InMemoryTileSchemeTransport
  ) async throws -> (webView: WKWebView, waiter: NavigationWaiter, cleanup: () -> Void) {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = true
    configuration.applyTileIsolation()

    let ruleList = try await TileContentRuleListStore.shared.compiledRuleList()
    configuration.userContentController.add(ruleList)

    let hardeningScript = WKUserScript(
      source: Self.hardeningUserScriptSource,
      injectionTime: .atDocumentStart,
      forMainFrameOnly: false
    )
    configuration.userContentController.addUserScript(hardeningScript)

    transport.attach(to: configuration)

    let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 240), configuration: configuration)
    let waiter = NavigationWaiter(expectedScheme: transport.scheme)
    webView.navigationDelegate = waiter
    webView.uiDelegate = waiter

    #if os(iOS)
    if let windowScene = UIApplication.shared.connectedScenes
      .compactMap({ $0 as? UIWindowScene })
      .first,
      let hostWindow = windowScene.windows.first(where: { $0.isKeyWindow }) ?? windowScene.windows.first
    {
      webView.isHidden = true
      hostWindow.addSubview(webView)
    }
    #endif

    let cleanup: () -> Void = { @MainActor in
      webView.stopLoading()
      webView.navigationDelegate = nil
      webView.uiDelegate = nil
      webView.configuration.userContentController.removeAllContentRuleLists()
      webView.configuration.userContentController.removeAllUserScripts()
      transport.teardown()
      #if os(iOS)
      webView.removeFromSuperview()
      #endif
    }

    return (webView, waiter, cleanup)
  }

  // MARK: - Unit Checks for Generator & Rule List Store

  @Test("TileSchemeGenerator produces unique wt-<16 lowercase hex> schemes")
  func testEphemeralSchemeFormatAndUniqueness() {
    let first = TileSchemeGenerator.makeEphemeralScheme()
    let second = TileSchemeGenerator.makeEphemeralScheme()

    #expect(first != second)
    #expect(first.hasPrefix("wt-"))
    #expect(first.count == 19)

    let hexSuffix = String(first.dropFirst(3))
    let allowedHex = CharacterSet(charactersIn: "0123456789abcdef")
    #expect(hexSuffix.count == 16)
    #expect(hexSuffix.unicodeScalars.allSatisfy { allowedHex.contains($0) })
  }

  @Test("TileContentRuleListStore compiles and caches egress kill-switch rule list")
  func testContentRuleListCompilationAndCaching() async throws {
    #expect(TileContentRuleListStore.identifier == "blue.catbird.webtiles.egress-block.v1")
    #expect(TileContentRuleListStore.rulesJSON.contains("^https?://.*"))
    #expect(TileContentRuleListStore.rulesJSON.contains("^wss?://.*"))

    let first = try await TileContentRuleListStore.shared.compiledRuleList()
    let second = try await TileContentRuleListStore.shared.compiledRuleList()

    #expect(first.identifier == TileContentRuleListStore.identifier)
    #expect(first === second)
  }

  // MARK: - Step 0 Go/No-Go WebKit Custom-Scheme Smoke Gate

  @Test("Custom scheme supports ES modules, dynamic import and query-stripped fetch; Worker and WASM are off")
  func testCustomSchemeSupportsESModulesFetchWorkerAndWasm() async throws {
    let html = """
      <!doctype html>
      <html>
      <head><meta charset="utf-8"><title>Tile Smoke</title></head>
      <body>
      <script>
        window.__smokeErrors = [];
        window.addEventListener('error', (e) => {
          window.__smokeErrors.push('error:' + (e.message || String(e)));
        });
        window.addEventListener('unhandledrejection', (e) => {
          window.__smokeErrors.push('rejection:' + String(e.reason));
        });
        window.__smokeReady = new Promise((resolve) => {
          window.__resolveSmoke = resolve;
        });
      </script>
      <script type="module">
        const report = {
          moduleExecuted: true,
          origin: window.location.origin,
          isSecureContext: window.isSecureContext,
          importPassed: false,
          importError: null,
          fetchPassed: false,
          fetchError: null,
          workerPassed: false,
          workerError: null,
          wasmPassed: false,
          wasmError: null
        };

        try {
          const sizeMod = await import('/.well-known/web-tiles/size.js');
          report.importPassed = sizeMod.smokeMarker === 'tp-size-ready';
          if (!report.importPassed) {
            report.importError = 'Unexpected marker: ' + String(sizeMod.smokeMarker);
          }
        } catch (err) {
          report.importError = String(err);
        }

        try {
          const resp = await fetch('/data.json?v=1');
          const json = await resp.json();
          report.fetchPassed = resp.ok && json.ok === true && json.kind === 'query-stripped';
          if (!report.fetchPassed) {
            report.fetchError = 'status=' + resp.status + ' body=' + JSON.stringify(json);
          }
        } catch (err) {
          report.fetchError = String(err);
        }

        try {
          const reply = await new Promise((resolve, reject) => {
            const timer = setTimeout(() => reject(new Error('worker timeout')), 5000);
            const worker = new Worker('/worker.js');
            worker.onmessage = (event) => {
              clearTimeout(timer);
              worker.terminate();
              resolve(event.data);
            };
            worker.onerror = (event) => {
              clearTimeout(timer);
              worker.terminate();
              reject(new Error(event.message || 'worker error'));
            };
            worker.postMessage('ping');
          });
          report.workerPassed = reply === 'pong:ping';
          if (!report.workerPassed) {
            report.workerError = 'Unexpected worker reply: ' + String(reply);
          }
        } catch (err) {
          report.workerError = String(err);
        }

        try {
          const minimalWasm = new Uint8Array([0x00, 0x61, 0x73, 0x6d, 0x01, 0x00, 0x00, 0x00]);
          const instantiated = await WebAssembly.instantiate(minimalWasm);
          report.wasmPassed = instantiated && instantiated.instance instanceof WebAssembly.Instance;
          if (!report.wasmPassed) {
            report.wasmError = 'Missing WebAssembly.Instance';
          }
        } catch (err) {
          report.wasmError = String(err);
        }

        window.__resolveSmoke(report);
      </script>
      </body>
      </html>
      """

    let resources: [String: MockResource] = [
      "/": MockResource(contentType: "text/html; charset=utf-8", data: Data(html.utf8)),
      "/.well-known/web-tiles/size.js": MockResource(
        contentType: "text/javascript; charset=utf-8",
        data: Data("export const smokeMarker = 'tp-size-ready';\n".utf8)
      ),
      "/data.json": MockResource(
        contentType: "application/json; charset=utf-8",
        data: Data(#"{"ok":true,"kind":"query-stripped"}"#.utf8)
      ),
      "/worker.js": MockResource(
        contentType: "text/javascript; charset=utf-8",
        data: Data("self.onmessage = (e) => { self.postMessage('pong:' + e.data); };\n".utf8)
      ),
    ]

    let transport = InMemoryTileSchemeTransport(resources: resources, includeCSP: true)
    #expect(transport.origin == "\(transport.scheme)://tile")
    #expect(transport.rootURL.absoluteString == "\(transport.scheme)://tile/")

    let (webView, waiter, cleanup) = try await makeHardenedWebView(transport: transport)
    defer { cleanup() }

    webView.load(URLRequest(url: transport.rootURL))
    try await waiter.waitForFinish()

    let rawResult = try await webView.callAsyncJavaScript(
      """
      const payload = await Promise.race([
        window.__smokeReady,
        new Promise((resolve) => setTimeout(() => resolve({
          timedOut: true,
          moduleExecuted: false,
          errors: window.__smokeErrors || []
        }), 8000))
      ]);
      return JSON.stringify(payload);
      """,
      arguments: [:],
      in: nil,
      contentWorld: .page
    )

    guard
      let jsonString = rawResult as? String,
      let jsonData = jsonString.data(using: .utf8),
      let report = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
    else {
      throw SmokeTestError.unexpectedJavaScriptResult(String(describing: rawResult))
    }

    print("[TileWebKitSmokeTests] capability report: \(jsonString)")

    let timedOut = (report["timedOut"] as? Bool) ?? false
    let moduleExecuted = (report["moduleExecuted"] as? Bool) ?? false
    let importPassed = (report["importPassed"] as? Bool) ?? false
    let fetchPassed = (report["fetchPassed"] as? Bool) ?? false
    let workerPassed = (report["workerPassed"] as? Bool) ?? false
    let workerError = (report["workerError"] as? String) ?? ""
    let wasmPassed = (report["wasmPassed"] as? Bool) ?? false

    #expect(!timedOut, "Module smoke timed out: \(report)")
    #expect(moduleExecuted, "<script type=module> did not execute: \(report)")
    #expect(importPassed, "Dynamic import('/.well-known/web-tiles/size.js') failed: \(report)")
    #expect(fetchPassed, "fetch('/data.json?v=1') failed: \(report)")
    #expect(!workerPassed, "new Worker('/worker.js') should be blocked by worker-src 'none': \(report)")
    #expect(
      !workerError.isEmpty && !workerError.contains("worker timeout"),
      "new Worker('/worker.js') should fail via CSP rather than timing out: \(report)"
    )
    // Lockdown Mode, which keeps tiles off the network, removes WebAssembly with WebRTC.
    #expect(!wasmPassed, "WebAssembly should be unavailable in a tile: \(report)")
    #expect(
      ((report["wasmError"] as? String) ?? "").contains("WebAssembly"),
      "WebAssembly.instantiate should fail because WebAssembly is gone: \(report)"
    )
    #expect(transport.requestedPaths.contains("/data.json"))
  }

  @Test("Hardened custom-scheme WebView blocks external fetch, WebSocket, WebRTC, and window.open")
  func testCustomSchemeBlocksExternalFetchWebSocketWebRTCAndPopups() async throws {
    let html = """
      <!doctype html>
      <html>
      <head><meta charset="utf-8"><title>Tile Containment</title></head>
      <body><p>Containment</p></body>
      </html>
      """

    let resources: [String: MockResource] = [
      "/": MockResource(contentType: "text/html; charset=utf-8", data: Data(html.utf8)),
    ]

    let transport = InMemoryTileSchemeTransport(resources: resources, includeCSP: true)
    let (webView, waiter, cleanup) = try await makeHardenedWebView(transport: transport)
    defer { cleanup() }

    webView.load(URLRequest(url: transport.rootURL))
    try await waiter.waitForFinish()

    let rawResult = try await webView.callAsyncJavaScript(
      """
      const result = {
        fetchBlocked: false,
        fetchDetail: null,
        wsBlocked: false,
        wsOpened: false,
        wsDetail: null,
        webrtcUndefined: typeof RTCPeerConnection === 'undefined',
        windowOpenIsNull: false
      };

      try {
        await Promise.race([
          fetch('https://example.com/'),
          new Promise((_, reject) => setTimeout(() => reject(new Error('fetch-timeout')), 5000))
        ]);
        result.fetchBlocked = false;
        result.fetchDetail = 'resolved';
      } catch (err) {
        const detail = String(err);
        result.fetchDetail = detail;
        result.fetchBlocked = !detail.includes('fetch-timeout');
      }

      const wsOutcome = await new Promise((resolve) => {
        let opened = false;
        let settled = false;
        const finish = (value) => {
          if (!settled) {
            settled = true;
            resolve(value);
          }
        };
        const timer = setTimeout(() => finish({ blocked: false, opened, detail: 'ws-timeout' }), 5000);
        try {
          const ws = new WebSocket('wss://example.com/');
          ws.onopen = () => {
            opened = true;
            clearTimeout(timer);
            try { ws.close(); } catch (_) {}
            finish({ blocked: false, opened: true, detail: 'opened' });
          };
          ws.onerror = () => {
            clearTimeout(timer);
            finish({ blocked: !opened, opened, detail: 'error' });
          };
          ws.onclose = () => {
            clearTimeout(timer);
            finish({ blocked: !opened, opened, detail: 'close' });
          };
        } catch (err) {
          clearTimeout(timer);
          finish({ blocked: true, opened: false, detail: 'sync-throw:' + String(err) });
        }
      });
      result.wsBlocked = wsOutcome.blocked;
      result.wsOpened = wsOutcome.opened;
      result.wsDetail = wsOutcome.detail;

      result.windowOpenIsNull = window.open('https://example.com/') === null;

      return JSON.stringify(result);
      """,
      arguments: [:],
      in: nil,
      contentWorld: .page
    )

    guard
      let jsonString = rawResult as? String,
      let jsonData = jsonString.data(using: .utf8),
      let report = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
    else {
      throw SmokeTestError.unexpectedJavaScriptResult(String(describing: rawResult))
    }

    print("[TileWebKitSmokeTests] containment report: \(jsonString)")

    #expect((report["fetchBlocked"] as? Bool) == true, "External fetch was not blocked: \(report)")
    #expect((report["wsOpened"] as? Bool) == false, "External WebSocket opened: \(report)")
    #expect((report["wsBlocked"] as? Bool) == true, "External WebSocket was not blocked: \(report)")
    #expect((report["webrtcUndefined"] as? Bool) == true, "RTCPeerConnection was not stripped: \(report)")
    #expect((report["windowOpenIsNull"] as? Bool) == true, "window.open did not return null: \(report)")
  }

  @Test("WKContentRuleList independently blocks external HTTPS and WSS even without CSP")
  func testContentRuleListIndependentlyBlocksExternalEgress() async throws {
    let html = """
      <!doctype html>
      <html>
      <head><meta charset="utf-8"><title>RuleList Only</title></head>
      <body><p>RuleList</p></body>
      </html>
      """

    let resources: [String: MockResource] = [
      "/": MockResource(contentType: "text/html; charset=utf-8", data: Data(html.utf8)),
    ]

    let transport = InMemoryTileSchemeTransport(resources: resources, includeCSP: false)
    let (webView, waiter, cleanup) = try await makeHardenedWebView(transport: transport)
    defer { cleanup() }

    webView.load(URLRequest(url: transport.rootURL))
    try await waiter.waitForFinish()

    let rawResult = try await webView.callAsyncJavaScript(
      """
      const result = {
        fetchBlocked: false,
        fetchDetail: null,
        wsBlocked: false,
        wsOpened: false,
        wsDetail: null
      };

      try {
        await Promise.race([
          fetch('https://example.com/'),
          new Promise((_, reject) => setTimeout(() => reject(new Error('fetch-timeout')), 5000))
        ]);
        result.fetchBlocked = false;
        result.fetchDetail = 'resolved';
      } catch (err) {
        const detail = String(err);
        result.fetchDetail = detail;
        result.fetchBlocked = !detail.includes('fetch-timeout');
      }

      const wsOutcome = await new Promise((resolve) => {
        let opened = false;
        let settled = false;
        const finish = (value) => {
          if (!settled) {
            settled = true;
            resolve(value);
          }
        };
        const timer = setTimeout(() => finish({ blocked: false, opened, detail: 'ws-timeout' }), 5000);
        try {
          const ws = new WebSocket('wss://example.com/');
          ws.onopen = () => {
            opened = true;
            clearTimeout(timer);
            try { ws.close(); } catch (_) {}
            finish({ blocked: false, opened: true, detail: 'opened' });
          };
          ws.onerror = () => {
            clearTimeout(timer);
            finish({ blocked: !opened, opened, detail: 'error' });
          };
          ws.onclose = () => {
            clearTimeout(timer);
            finish({ blocked: !opened, opened, detail: 'close' });
          };
        } catch (err) {
          clearTimeout(timer);
          finish({ blocked: true, opened: false, detail: 'sync-throw:' + String(err) });
        }
      });
      result.wsBlocked = wsOutcome.blocked;
      result.wsOpened = wsOutcome.opened;
      result.wsDetail = wsOutcome.detail;

      return JSON.stringify(result);
      """,
      arguments: [:],
      in: nil,
      contentWorld: .page
    )

    guard
      let jsonString = rawResult as? String,
      let jsonData = jsonString.data(using: .utf8),
      let report = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
    else {
      throw SmokeTestError.unexpectedJavaScriptResult(String(describing: rawResult))
    }

    print("[TileWebKitSmokeTests] rule-list-only report: \(jsonString)")

    #expect((report["fetchBlocked"] as? Bool) == true, "WKContentRuleList did not block HTTPS fetch: \(report)")
    #expect((report["wsOpened"] as? Bool) == false, "WKContentRuleList allowed WSS open: \(report)")
    #expect((report["wsBlocked"] as? Bool) == true, "WKContentRuleList did not block WSS: \(report)")
  }
}
