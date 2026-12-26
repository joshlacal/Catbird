import Foundation
import Testing
import WebKit
#if os(iOS)
import UIKit
#endif
@testable import Catbird

@Suite("TileRuntimeScriptsTests", .serialized)
@MainActor
struct TileRuntimeScriptsTests {

  // MARK: - Helpers

  private struct MockResource {
    let contentType: String
    let data: Data
  }

  private struct CapturedBridgeMessage {
    let body: [String: Any]

    var protocolName: String? { body["protocol"] as? String }
    var kind: String? { body["kind"] as? String }
    var id: String? { body["id"] as? String }
    var url: String? { body["url"] as? String }
    var activated: Bool? { body["activated"] as? Bool }
    var width: Double? { (body["width"] as? NSNumber)?.doubleValue }
    var height: Double? { (body["height"] as? NSNumber)?.doubleValue }
  }

  @MainActor
  private final class ScriptBridgeRecorder: NSObject, WKScriptMessageHandler {
    private(set) var messages: [CapturedBridgeMessage] = []
    var onMessage: ((CapturedBridgeMessage) -> Void)?

    func userContentController(
      _ userContentController: WKUserContentController,
      didReceive message: WKScriptMessage
    ) {
      guard let dict = message.body as? [String: Any] else { return }
      let captured = CapturedBridgeMessage(body: dict)
      messages.append(captured)
      onMessage?(captured)
    }

    func waitForMessages(count targetCount: Int, timeoutSeconds: Double = 5.0) async -> Bool {
      let deadline = Date().addingTimeInterval(timeoutSeconds)
      while messages.count < targetCount && Date() < deadline {
        try? await Task.sleep(nanoseconds: 25_000_000)
      }
      return messages.count >= targetCount
    }

    /// Waits for a message matching `predicate`. Counting messages races with duplicate
    /// initial reports, which can arrive after the test has already taken its baseline.
    func waitForMessage(
      timeoutSeconds: Double = 5.0, where predicate: (CapturedBridgeMessage) -> Bool
    ) async -> Bool {
      let deadline = Date().addingTimeInterval(timeoutSeconds)
      while !messages.contains(where: predicate) && Date() < deadline {
        try? await Task.sleep(nanoseconds: 25_000_000)
      }
      return messages.contains(where: predicate)
    }
  }

  @MainActor
  private final class InMemoryScriptTransport: NSObject, WKURLSchemeHandler, TileRuntimeTransport {
    let scheme: String
    private let resources: [String: MockResource]
    private var isTornDown = false

    init(
      scheme: String = TileSchemeGenerator.makeEphemeralScheme(),
      resources: [String: MockResource]
    ) {
      self.scheme = scheme
      self.resources = resources
      super.init()
    }

    func attach(to configuration: WKWebViewConfiguration) {
      configuration.setURLSchemeHandler(self, forURLScheme: scheme)
    }

    func teardown() {
      isTornDown = true
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
      guard !isTornDown, let url = urlSchemeTask.request.url else { return }
      let rawPath = url.path
      let path = rawPath.isEmpty ? "/" : rawPath

      guard let resource = resources[path] else {
        let response = HTTPURLResponse(
          url: url,
          statusCode: 404,
          httpVersion: "HTTP/1.1",
          headerFields: ["Content-Type": "text/plain; charset=utf-8"]
        )!
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(Data("Not Found".utf8))
        urlSchemeTask.didFinish()
        return
      }

      let response = HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: "HTTP/1.1",
        headerFields: [
          "Content-Type": resource.contentType,
          "Content-Length": "\(resource.data.count)",
        ]
      )!
      urlSchemeTask.didReceive(response)
      urlSchemeTask.didReceive(resource.data)
      urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
  }

  @MainActor
  private final class NavigationWaiter: NSObject, WKNavigationDelegate, WKUIDelegate {
    private let expectedScheme: String
    private var continuation: CheckedContinuation<Void, Error>?

    init(expectedScheme: String) {
      self.expectedScheme = expectedScheme
      super.init()
    }

    func waitForFinish(timeoutSeconds: UInt64 = 15) async throws {
      try await withCheckedThrowingContinuation { continuation in
        self.continuation = continuation
        Task { @MainActor [weak self] in
          try? await Task.sleep(nanoseconds: timeoutSeconds * 1_000_000_000)
          guard let self, let pending = self.continuation else { return }
          self.continuation = nil
          pending.resume(throwing: ScriptTestError.navigationTimeout)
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

  private enum ScriptTestError: Error, CustomStringConvertible {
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

  private func makeTestWebView(
    html: String,
    extraResources: [String: MockResource] = [:],
    fitWidth: Bool = false,
    fitHeight: Bool = false,
    linkTimeoutMs: Int = TileRuntimeScripts.defaultLinkRequestTimeoutMilliseconds,
    bridgeToken: String = TileSchemeGenerator.makeBridgeToken()
  ) async throws -> (
    webView: WKWebView,
    recorder: ScriptBridgeRecorder,
    cleanup: () -> Void
  ) {
    var resources: [String: MockResource] = [
      "/": MockResource(contentType: "text/html; charset=utf-8", data: Data(html.utf8)),
      "/.well-known/web-tiles/link.js": MockResource(
        contentType: "text/javascript; charset=utf-8",
        data: Data(TileRuntimeScripts.makeLinkProtocolModuleJS(timeoutMs: linkTimeoutMs, bridgeToken: bridgeToken).utf8)
      ),
      "/.well-known/web-tiles/size.js": MockResource(
        contentType: "text/javascript; charset=utf-8",
        data: Data(TileRuntimeScripts.makeSizeProtocolModuleJS(bridgeToken: bridgeToken).utf8)
      ),
    ]
    for (path, resource) in extraResources {
      resources[path] = resource
    }

    let transport = InMemoryScriptTransport(resources: resources)
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = true

    let ruleList = try await TileContentRuleListStore.shared.compiledRuleList()
    configuration.userContentController.add(ruleList)

    let recorder = ScriptBridgeRecorder()
    configuration.userContentController.add(
      recorder,
      contentWorld: .page,
      name: TileRuntimeScripts.bridgeHandlerName
    )

    let hardeningScript = WKUserScript(
      source: TileRuntimeScripts.documentStartHardeningScript(
        fitWidth: fitWidth, fitHeight: fitHeight,
        bridgeToken: bridgeToken
      ),
      injectionTime: .atDocumentStart,
      forMainFrameOnly: false
    )
    configuration.userContentController.addUserScript(hardeningScript)

    transport.attach(to: configuration)

    let webView = WKWebView(
      frame: CGRect(x: 0, y: 0, width: 320, height: 240),
      configuration: configuration
    )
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

    webView.load(URLRequest(url: transport.rootURL))
    try await waiter.waitForFinish()

    let cleanup: () -> Void = { @MainActor in
      webView.stopLoading()
      webView.navigationDelegate = nil
      webView.uiDelegate = nil
      webView.configuration.userContentController.removeScriptMessageHandler(
        forName: TileRuntimeScripts.bridgeHandlerName,
        contentWorld: .page
      )
      webView.configuration.userContentController.removeAllContentRuleLists()
      webView.configuration.userContentController.removeAllUserScripts()
      transport.teardown()
      #if os(iOS)
      webView.removeFromSuperview()
      #endif
    }

    return (webView, recorder, cleanup)
  }

  private func evalJSON(_ body: String, in webView: WKWebView) async throws -> [String: Any] {
    let raw = try await webView.callAsyncJavaScript(
      """
      const __res = await (async () => {
      \(body)
      })();
      return JSON.stringify(__res);
      """,
      arguments: [:],
      in: nil,
      contentWorld: .page
    )
    guard
      let jsonString = raw as? String,
      let data = jsonString.data(using: .utf8),
      let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
      throw ScriptTestError.unexpectedJavaScriptResult(String(describing: raw))
    }
    return dict
  }

  // MARK: - Hardening Tests

  @Test("Document-start hardening strips WebRTC, sendBeacon, mediaDevices, sync XHR, and window.open")
  func testDocumentStartHardening() async throws {
    let html = "<!doctype html><html><body><p>Hardening</p></body></html>"
    let extra: [String: MockResource] = [
      "/data.json": MockResource(
        contentType: "application/json; charset=utf-8",
        data: Data(#"{"ok":true}"#.utf8)
      ),
    ]

    let (webView, _, cleanup) = try await makeTestWebView(html: html, extraResources: extra)
    defer { cleanup() }

    let report = try await evalJSON(
      """
      const rtcNames = [
        'RTCPeerConnection',
        'webkitRTCPeerConnection',
        'mozRTCPeerConnection',
        'RTCDataChannel',
        'RTCSessionDescription',
        'RTCIceCandidate',
        'RTCIceTransport'
      ];
      const allRTCUndefined = rtcNames.every((name) => typeof globalThis[name] === 'undefined');

      let rtcRedefineThrew = false;
      try {
        Object.defineProperty(globalThis, 'RTCPeerConnection', { value: function Fake() {} });
      } catch (_) {
        rtcRedefineThrew = true;
      }

      const sendBeaconResult = navigator.sendBeacon('https://example.com/beacon', 'payload');
      const mediaDevicesUndefined = typeof navigator.mediaDevices === 'undefined';
      const windowOpenResult = window.open('https://example.com/');

      let syncXHRErrorName = null;
      try {
        const xhr = new XMLHttpRequest();
        xhr.open('GET', '/data.json', false);
      } catch (err) {
        syncXHRErrorName = err && err.name ? err.name : String(err);
      }

      const asyncXHRBody = await new Promise((resolve, reject) => {
        const xhr = new XMLHttpRequest();
        xhr.open('GET', '/data.json', true);
        xhr.onload = () => resolve(xhr.responseText);
        xhr.onerror = () => reject(new Error('async xhr error'));
        xhr.send();
      });

      const defaultAsyncXHRBody = await new Promise((resolve, reject) => {
        const xhr = new XMLHttpRequest();
        xhr.open('GET', '/data.json');
        xhr.onload = () => resolve(xhr.responseText);
        xhr.onerror = () => reject(new Error('default async xhr error'));
        xhr.send();
      });

      return {
        allRTCUndefined,
        rtcRedefineThrew,
        sendBeaconResult,
        mediaDevicesUndefined,
        windowOpenIsNull: windowOpenResult === null,
        syncXHRErrorName,
        asyncXHRBody,
        defaultAsyncXHRBody
      };
      """,
      in: webView
    )

    #expect((report["allRTCUndefined"] as? Bool) == true, "WebRTC globals not stripped: \(report)")
    #expect((report["rtcRedefineThrew"] as? Bool) == true, "RTCPeerConnection should be non-configurable: \(report)")
    #expect((report["sendBeaconResult"] as? Bool) == false, "navigator.sendBeacon must return false: \(report)")
    #expect((report["mediaDevicesUndefined"] as? Bool) == true, "navigator.mediaDevices must be undefined: \(report)")
    #expect((report["windowOpenIsNull"] as? Bool) == true, "window.open must return null: \(report)")
    #expect((report["syncXHRErrorName"] as? String) == "InvalidAccessError", "Sync XHR must throw InvalidAccessError: \(report)")
    #expect((report["asyncXHRBody"] as? String) == #"{"ok":true}"#)
    #expect((report["defaultAsyncXHRBody"] as? String) == #"{"ok":true}"#)
  }

  // MARK: - External Anchor Click Interception Tests

  @Test("External click handler ignores untrusted events and classifies links per tp-link spec")
  func testExternalAnchorClickInterception() async throws {
    let html = """
      <!doctype html>
      <html>
      <body>
        <a id="ext" href="https://example.com/outside?x=1">External</a>
        <a id="ext-blank" href="https://example.com/blank" target="_blank">Blank</a>
        <a id="dl" href="https://example.com/file.zip" download>Download</a>
        <a id="same" href="/inside.html">Same origin</a>
        <a id="frag" href="#top">Fragment</a>
        <a id="blob" href="blob:https://example.com/1234">Blob</a>
        <a id="data" href="data:text/plain,hello">Data</a>
        <a id="cancelled" href="https://example.com/cancelled">Cancelled</a>
        <map name="m"><area id="area-ext" href="https://example.com/area"></map>
      </body>
      </html>
      """

    let (webView, recorder, cleanup) = try await makeTestWebView(html: html)
    defer { cleanup() }

    // 1. Untrusted click on external link MUST NOT post to native bridge.
    let untrustedReport = try await evalJSON(
      """
      const link = document.getElementById('ext');
      const evt = new MouseEvent('click', { bubbles: true, cancelable: true });
      link.dispatchEvent(evt);
      return { defaultPrevented: evt.defaultPrevented, isTrusted: evt.isTrusted };
      """,
      in: webView
    )
    #expect((untrustedReport["isTrusted"] as? Bool) == false)
    #expect((untrustedReport["defaultPrevented"] as? Bool) == false)
    try? await Task.sleep(nanoseconds: 100_000_000)
    #expect(recorder.messages.isEmpty, "Untrusted click must not post bridge message")

    // 2. Verify exact shared link-extraction function embedded in documentStartHardeningScript.
    let classifierReport = try await evalJSON(
      """
      \(TileRuntimeScripts.extractExternalLinkURLFunctionJS)
      const check = (id) => {
        const el = document.getElementById(id);
        const res = extractExternalLinkURL({ target: el, composedPath: () => [el] });
        return res ? res.href : null;
      };
      return {
        ext: check('ext'),
        extBlank: check('ext-blank'),
        dl: check('dl'),
        same: check('same'),
        frag: check('frag'),
        blob: check('blob'),
        data: check('data'),
        areaExt: check('area-ext')
      };
      """,
      in: webView
    )

    #expect((classifierReport["ext"] as? String) == "https://example.com/outside?x=1")
    #expect((classifierReport["extBlank"] as? String) == "https://example.com/blank")
    #expect((classifierReport["areaExt"] as? String) == "https://example.com/area")
    #expect(classifierReport["dl"] is NSNull)
    #expect(classifierReport["same"] is NSNull)
    #expect(classifierReport["frag"] is NSNull)
    #expect(classifierReport["blob"] is NSNull)
    #expect(classifierReport["data"] is NSNull)
  }

  // MARK: - tp-link Module Tests

  @Test("link.js rejects relative URLs, resolves {opened:false} for disallowed/unactivated calls, and handles host replies + timeout")
  func testLinkProtocolModule() async throws {
    #expect(TileRuntimeScripts.defaultLinkRequestTimeoutMilliseconds == 30_000)

    let html = "<!doctype html><html><body><button id='go'>Go</button></body></html>"
    let tok = TileSchemeGenerator.makeBridgeToken(); let (webView, recorder, cleanup) = try await makeTestWebView(
      html: html, linkTimeoutMs: 250,
      bridgeToken: tok
    )
    defer { cleanup() }

    // 1. Validation & unactivated call checks (executed asynchronously via setTimeout so userActivation is false).
    let validationReport = try await evalJSON(
      """
      const { openLink } = await import('/.well-known/web-tiles/link.js');

      let relativeErrorName = null;
      try {
        await openLink('/relative/path');
      } catch (err) {
        relativeErrorName = err.name;
      }

      let bareRelativeErrorName = null;
      try {
        await openLink('relative.html');
      } catch (err) {
        bareRelativeErrorName = err.name;
      }

      const jsScheme = await openLink('javascript:alert(1)');
      const dataScheme = await openLink('data:text/html,<h1>x</h1>');
      const fileScheme = await openLink('file:///etc/passwd');
      const oversized = await openLink('https://example.com/' + 'a'.repeat(8200));

      // Schedule outside any synchronous callAsyncJavaScript gesture scope to ensure unactivated.
      const unactivated = await new Promise((resolve) => {
        setTimeout(async () => {
          resolve(await openLink('https://example.com/unactivated'));
        }, 50);
      });

      return {
        relativeErrorName,
        bareRelativeErrorName,
        jsOpened: jsScheme.opened,
        dataOpened: dataScheme.opened,
        fileOpened: fileScheme.opened,
        oversizedOpened: oversized.opened,
        unactivatedOpened: unactivated.opened
      };
      """,
      in: webView
    )

    #expect((validationReport["relativeErrorName"] as? String) == "TypeError")
    #expect((validationReport["bareRelativeErrorName"] as? String) == "TypeError")
    #expect((validationReport["jsOpened"] as? Bool) == false)
    #expect((validationReport["dataOpened"] as? Bool) == false)
    #expect((validationReport["fileOpened"] as? Bool) == false)
    #expect((validationReport["oversizedOpened"] as? Bool) == false)
    #expect((validationReport["unactivatedOpened"] as? Bool) == false)
    #expect(recorder.messages.isEmpty, "Disallowed/unactivated openLink calls must not post to native bridge")

    // 2. Host reply & timeout handling when user activation is present.
    // Note: reply automatically to /accept with opened=true, /decline with opened=false, and ignore /timeout.
    recorder.onMessage = { [weak webView] msg in
      guard msg.protocolName == "link", msg.kind == "open", let id = msg.id, let url = msg.url else {
        return
      }
      if url.hasSuffix("/accept") {
        let js = TileRuntimeScripts.deliverLinkResultScript(id: id, opened: true, bridgeToken: tok)
        webView?.evaluateJavaScript(js, completionHandler: nil)
      } else if url.hasSuffix("/decline") {
        let js = TileRuntimeScripts.deliverLinkResultScript(id: id, opened: false, bridgeToken: tok)
        webView?.evaluateJavaScript(js, completionHandler: nil)
      }
      // /timeout intentionally receives no reply to test timeout resolution.
    }

    let acceptReport = try await evalJSON(
      """
      const { openLink } = await import('/.well-known/web-tiles/link.js');
      const res = await openLink('https://example.com/accept');
      return { opened: res.opened };
      """,
      in: webView
    )
    let declineReport = try await evalJSON(
      """
      const { openLink } = await import('/.well-known/web-tiles/link.js');
      const res = await openLink('https://example.com/decline');
      return { opened: res.opened };
      """,
      in: webView
    )
    let timeoutReport = try await evalJSON(
      """
      const { openLink } = await import('/.well-known/web-tiles/link.js');
      const res = await openLink('https://example.com/timeout');
      return { opened: res.opened };
      """,
      in: webView
    )

    // Verify every active request reached the bridge with expected shape.
    let linkMessages = recorder.messages.filter { $0.protocolName == "link" && $0.kind == "open" }
    #expect(linkMessages.count == 3, "Expected 3 activated link requests, got \(linkMessages.count)")
    #expect(linkMessages.allSatisfy { $0.id != nil && $0.activated == true })
    #expect((acceptReport["opened"] as? Bool) == true, "Accepted link should resolve opened=true: \(acceptReport)")
    #expect((declineReport["opened"] as? Bool) == false, "Declined link should resolve opened=false: \(declineReport)")
    #expect((timeoutReport["opened"] as? Bool) == false, "Timed-out link should resolve opened=false: \(timeoutReport)")
  }

  @Test("Host delivery scripts safely escape adversarial request IDs without JS injection")
  func testHostDeliveryEscapesAdversarialRequestIDs() async throws {
    let html = "<!doctype html><html><body><p>Escape</p></body></html>"
    let tok = TileSchemeGenerator.makeBridgeToken(); let (webView, _, cleanup) = try await makeTestWebView(html: html, bridgeToken: tok)
    defer { cleanup() }

    let hostileID = "x\"'\\\n</script>\u{2028}\u{2029});window.__pwned=true;//"
    let linkScript = TileRuntimeScripts.deliverLinkResultScript(id: hostileID, opened: true, bridgeToken: tok)
    let sizeScript = TileRuntimeScripts.deliverSizeGrantScript(
      TileSizeGrantPayload(
        id: hostileID,
        width: 320,
        height: 400,
        minWidth: 48,
        minHeight: 48,
        maxWidth: 320,
        maxHeight: 560
      ), bridgeToken: tok
    )

    let report = try await evalJSON(
      """
      const bridge = globalThis[Symbol.for('\(tok)')];
      const receivedIDs = [];
      bridge.onLinkResult((msg) => receivedIDs.push(msg.id));
      bridge.onSizeGrant((msg) => receivedIDs.push(msg.id));
      \(linkScript)
      \(sizeScript)
      return {
        pwned: Boolean(window.__pwned),
        count: receivedIDs.length,
        firstID: receivedIDs[0] || null,
        secondID: receivedIDs[1] || null
      };
      """,
      in: webView
    )

    #expect((report["pwned"] as? Bool) == false)
    #expect((report["count"] as? Int) == 2)
    #expect((report["firstID"] as? String) == hostileID)
    #expect((report["secondID"] as? String) == hostileID)
  }

  // MARK: - tp-size Module Tests

  @Test("size.js supports listen, add/removeSizeHandler, later-grant-resolves-earlier-ids, and fitContent")
  func testSizeProtocolModule() async throws {
    let html = """
      <!doctype html>
      <html>
      <body style="margin:0;padding:0;">
        <div id="box" style="width:300px;height:200px;"></div>
      </body>
      </html>
      """
    let tok = TileSchemeGenerator.makeBridgeToken()
    let (webView, recorder, cleanup) = try await makeTestWebView(html: html, bridgeToken: tok); defer { cleanup() }

    // Wire recorder to reply ONLY to the 3rd coalesced request (id matching req3) when 3 requests arrive.
    var seenSizeRequestIDs: [String] = []
    recorder.onMessage = { [weak webView] msg in
      guard msg.protocolName == "size" else { return }
      if msg.kind == "ready" {
        let js = TileRuntimeScripts.deliverSizeGrantScript(
          TileSizeGrantPayload(
            id: nil,
            width: 320,
            height: 360,
            minWidth: 320,
            minHeight: 48,
            maxWidth: 320,
            maxHeight: 560
          ), bridgeToken: tok
        )
        webView?.evaluateJavaScript(js, completionHandler: nil)
      } else if msg.kind == "request", let id = msg.id {
        seenSizeRequestIDs.append(id)
        if seenSizeRequestIDs.count == 3 {
          // Deliberately answer ONLY the 3rd request ID to verify earlier unanswered IDs resolve too.
          let js = TileRuntimeScripts.deliverSizeGrantScript(
            TileSizeGrantPayload(
              id: id,
              width: 320,
              height: 520,
              minWidth: 320,
              minHeight: 48,
              maxWidth: 320,
              maxHeight: 560
            ), bridgeToken: tok
          )
          webView?.evaluateJavaScript(js, completionHandler: nil)
        }
      }
    }

    let sizeReport = try await evalJSON(
      """
      const {
        requestSize,
        addSizeHandler,
        removeSizeHandler,
        listen,
        fitContent
      } = await import('/.well-known/web-tiles/size.js');

      const activeHandlerGrants = [];
      const removedHandlerGrants = [];

      const activeHandler = (grant) => activeHandlerGrants.push(grant);
      const removedHandler = (grant) => removedHandlerGrants.push(grant);

      addSizeHandler(activeHandler);
      addSizeHandler(removedHandler);
      removeSizeHandler(removedHandler);

      listen();

      // Wait briefly for the ready grant to fire activeHandler.
      await new Promise((r) => setTimeout(r, 150));
      const readyCount = activeHandlerGrants.length;

      // Issue 3 overlapping requests; host will answer ONLY the 3rd ID.
      const p1 = requestSize({ height: 400 });
      const p2 = requestSize({ height: 460 });
      const p3 = requestSize({ width: 320, height: 520 });
      const [g1, g2, g3] = await Promise.all([p1, p2, p3]);

      const afterCoalescedCount = activeHandlerGrants.length;

      // Exercise fitContent() default ({ height: true }) and cancellation.
      const cancelFit = fitContent();
      await new Promise((r) => setTimeout(r, 120));
      document.getElementById('box').style.height = '410px';
      await new Promise((r) => setTimeout(r, 150));
      cancelFit();
      document.getElementById('box').style.height = '750px';
      await new Promise((r) => setTimeout(r, 150));

      return {
        readyCount,
        removedCount: removedHandlerGrants.length,
        afterCoalescedCount,
        g1Height: g1.height,
        g2Height: g2.height,
        g3Height: g3.height,
        g1Width: g1.width,
        g1MinHeight: g1.limits.minHeight,
        g1MaxHeight: g1.limits.maxHeight
      };
      """,
      in: webView
    )

    #expect((sizeReport["readyCount"] as? Int) == 1, "listen() ready grant should fire activeHandler once: \(sizeReport)")
    #expect((sizeReport["removedCount"] as? Int) == 0, "removeSizeHandler must stop notifications: \(sizeReport)")
    #expect((sizeReport["afterCoalescedCount"] as? Int) == 2, "Coalesced grant should fire activeHandler once more: \(sizeReport)")
    #expect((sizeReport["g1Height"] as? Int) == 520, "Earlier request p1 must resolve with later grant: \(sizeReport)")
    #expect((sizeReport["g2Height"] as? Int) == 520, "Earlier request p2 must resolve with later grant: \(sizeReport)")
    #expect((sizeReport["g3Height"] as? Int) == 520, "Latest request p3 must resolve with grant: \(sizeReport)")
    #expect((sizeReport["g1Width"] as? Int) == 320)
    #expect((sizeReport["g1MinHeight"] as? Int) == 48)
    #expect((sizeReport["g1MaxHeight"] as? Int) == 560)

    let readyMessages = recorder.messages.filter { $0.protocolName == "size" && $0.kind == "ready" }
    #expect(readyMessages.count == 1)

    // fitContent posts un-ID'd size requests with height only (default { height: true }), and stops after cancel().
    let fitMessages = recorder.messages.filter { $0.protocolName == "size" && $0.kind == "request" && $0.id == nil }
    #expect(fitMessages.count >= 2, "Expected initial + resized fitContent requests, got \(fitMessages.count)")
    #expect(fitMessages.allSatisfy { $0.width == nil && $0.height != nil })
    #expect(fitMessages.contains { ($0.height ?? 0) >= 400 && ($0.height ?? 0) < 500 })
    #expect(!fitMessages.contains { ($0.height ?? 0) >= 700 }, "Cancelled fitContent must not report post-cancel height 750")
  }

  // MARK: - Declarative sizing.fit ResizeObserver Tests

  @Test("Document-start declarative sizing.fit attaches ResizeObserver after DOMContentLoaded")
  func testDeclarativeSizingFitResizeObserver() async throws {
    let html = """
      <!doctype html>
      <html>
      <body style="margin:0;padding:0;">
        <div id="content" style="width:280px;height:180px;"></div>
      </body>
      </html>
      """
    let (webView, recorder, cleanup) = try await makeTestWebView(
      html: html,
      fitWidth: false,
      fitHeight: true
    )
    defer { cleanup() }

    let gotInitial = await recorder.waitForMessages(count: 1, timeoutSeconds: 3.0)
    #expect(gotInitial, "Expected declarative sizing.fit initial ResizeObserver request")

    let initialFitMessages = recorder.messages.filter {
      $0.protocolName == "size" && $0.kind == "request" && $0.id == nil
    }
    #expect(!initialFitMessages.isEmpty)
    #expect(initialFitMessages.allSatisfy { $0.width == nil && $0.height != nil })

    _ = try await evalJSON(
      """
      document.getElementById('content').style.height = '440px';
      return { updated: true };
      """,
      in: webView
    )

    let gotResized = await recorder.waitForMessage(timeoutSeconds: 3.0) {
      $0.protocolName == "size" && $0.kind == "request" && $0.id == nil && ($0.height ?? 0) >= 440
    }
    #expect(gotResized, "Expected declarative sizing.fit to emit updated height after DOM resize")

    let updatedHeights = recorder.messages
      .filter { $0.protocolName == "size" && $0.kind == "request" && $0.id == nil }
      .compactMap { $0.height }
    #expect(updatedHeights.contains { $0 >= 440 }, "Expected height >= 440 in \(updatedHeights)")
  }
}
