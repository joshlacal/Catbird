#if os(iOS)
  import Foundation
  import Petrel
  import SwiftUI
  import Testing
  import UIKit
  import WebKit

  @testable import Catbird

  /// WebRTC is not governed by the tile's Content Security Policy, so these tests look for
  /// real packets at a STUN listener on loopback. Nothing here leaves the device.
  @Suite("Tile network isolation", .serialized)
  @MainActor
  struct TileNetworkIsolationTests {
    private static let authorDID = "did:plc:tiletestauthor1234567890"
    private static let pdsURL = URL(string: "https://pds.example.com")!

    @Test("Every tile web view is created in Lockdown Mode")
    func tileWebViewsUseLockdownMode() {
      let webView = TileAutoPausingWKWebView(frame: .zero, configuration: WKWebViewConfiguration())
      #expect(webView.configuration.defaultWebpagePreferences.isLockdownModeEnabled)
      #expect(!WKWebViewConfiguration().defaultWebpagePreferences.isLockdownModeEnabled)
    }

    @Test("Without isolation a subframe reaches the listener, so the probe can see a leak")
    func controlProbeDetectsALeak() async throws {
      let stun = try LoopbackSTUNListener()
      defer { stun.close() }

      let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 320))
      let window = try attach(webView)
      defer { webView.removeFromSuperview() }
      _ = window
      webView.loadHTMLString(Self.probePage(port: stun.port), baseURL: URL(string: "https://tile.invalid/"))

      let report = try await probeReport(in: webView)
      #expect(report["srcdoc"] == "live", "\(report)")
      #expect(await stun.waitForPacket(seconds: 10), "The listener never saw the control packet")
    }

    @Test("No frame of a tile can reach the network over WebRTC, before or after navigation")
    func tileFramesCannotReachTheNetwork() async throws {
      let stun = try LoopbackSTUNListener()
      defer { stun.close() }

      let tile = try await TileUnderTest.load(
        pages: ["/": Self.probePage(port: stun.port), "/second": Self.probePage(port: stun.port)])
      defer { tile.remove() }
      let webView = tile.webView
      #expect(webView.configuration.defaultWebpagePreferences.isLockdownModeEnabled)

      func expectBlocked(_ stage: String) async throws {
        let report = try await probeReport(in: webView)
        #expect(report.count >= 11, "\(stage): \(report)")
        for (vector, result) in report {
          #expect(result == "blocked", "\(stage): \(vector) is \(result)")
        }
      }

      try await expectBlocked("first load")

      _ = try await webView.evaluateJavaScript("window.__probe = null; location.reload(); true")
      try await Task.sleep(for: .seconds(1))
      try await expectBlocked("reload")

      _ = try await webView.evaluateJavaScript("location.href = '/second'; true")
      try await Task.sleep(for: .seconds(1))
      #expect(webView.url?.path == "/second")
      try await expectBlocked("navigation")

      #expect(await stun.waitForPacket(seconds: 3) == false, "A tile reached the listener")
    }

    @Test("A tile that needs a removed feature is reported; ordinary features still work")
    func restrictedFeatureIsReported() async throws {
      let page = """
        <!doctype html><html><body><script>
        localStorage.setItem('k', 'v');
        window.__probe = {
          canvas2d: String(!!document.createElement('canvas').getContext('2d')),
          storage: localStorage.getItem('k'),
          before: 'clean'
        };
        window.useRestricted = function () {
          return [typeof WebAssembly, typeof indexedDB, typeof AudioContext,
            String(document.createElement('canvas').getContext('webgl'))].join();
        };
        </script></body></html>
        """
      var reports = 0
      let tile = try await TileUnderTest.load(pages: ["/": page], onRestrictedFeature: { reports += 1 })
      defer { tile.remove() }

      let report = try await probeReport(in: tile.webView)
      #expect(report["canvas2d"] == "true")
      #expect(report["storage"] == "v")
      try await Task.sleep(for: .milliseconds(300))
      #expect(reports == 0, "An ordinary tile must not be flagged")

      let used = try await tile.webView.evaluateJavaScript("useRestricted()") as? String
      #expect(used == "undefined,undefined,undefined,null")
      let deadline = Date().addingTimeInterval(5)
      while reports == 0 && Date() < deadline {
        try await Task.sleep(for: .milliseconds(50))
      }
      #expect(reports == 1)
    }

    // MARK: - Helpers

    private func attach(_ view: UIView) throws -> UIWindow {
      let window = try #require(
        UIApplication.shared.connectedScenes
          .compactMap { $0 as? UIWindowScene }
          .flatMap(\.windows)
          .first)
      window.addSubview(view)
      view.alpha = 0.02
      return window
    }

    private func probeReport(in webView: WKWebView) async throws -> [String: String] {
      let deadline = Date().addingTimeInterval(30)
      while Date() < deadline {
        if let report = try? await webView.evaluateJavaScript("window.__probe") as? [String: String] {
          return report
        }
        try await Task.sleep(for: .milliseconds(100))
      }
      Issue.record("The probe page never reported")
      return [:]
    }

    /// Tries to open a peer connection from the page and from every kind of subframe,
    /// reading each window synchronously, before any navigation can be cancelled.
    private static func probePage(port: UInt16) -> String {
      """
      <!doctype html><html><body><script>
      (function () { var results = {}, keep = [];
        function attempt(name, get) {
          try {
            var w = get();
            if (typeof w.RTCPeerConnection !== 'function') { results[name] = 'blocked'; return; }
            var pc = new w.RTCPeerConnection({ iceServers: [{ urls: 'stun:127.0.0.1:\(port)' }] });
            keep.push(pc);
            pc.createDataChannel('x');
            pc.createOffer().then(function (offer) { return pc.setLocalDescription(offer); });
            results[name] = 'live';
          } catch (_) { results[name] = 'blocked'; }
        }
        function frame(setup, doc) {
          var d = doc || document, f = d.createElement('iframe');
          setup(f);
          (d.body || d.documentElement).appendChild(f);
          return f;
        }
        attempt('main', function () { return window; });
        attempt('blank', function () { return frame(function () {}).contentWindow; });
        attempt('aboutBlank', function () { return frame(function (f) { f.src = 'about:blank'; }).contentWindow; });
        attempt('srcdoc', function () { return frame(function (f) { f.srcdoc = '<p>x</p>'; }).contentWindow; });
        attempt('data', function () { return frame(function (f) { f.src = 'data:text/html,x'; }).contentWindow; });
        attempt('blob', function () {
          var url = URL.createObjectURL(new Blob(['<p>x</p>'], { type: 'text/html' }));
          return frame(function (f) { f.src = url; }).contentWindow;
        });
        attempt('sameOrigin', function () { return frame(function (f) { f.src = '/second'; }).contentWindow; });
        attempt('nested', function () {
          var outer = frame(function () {}).contentWindow.document;
          return frame(function (f) { f.srcdoc = '<p>x</p>'; }, outer).contentWindow;
        });
        attempt('nestedInSrcdoc', function () {
          var outer = frame(function (f) { f.srcdoc = '<p>x</p>'; }).contentWindow.document;
          return frame(function (f) { f.src = 'data:text/html,y'; }, outer).contentWindow;
        });
        attempt('windowIndex', function () { return window[window.length - 1]; });
        function finish(worker) { results.worker = worker; window.__probe = results; }
        try {
          var source = "postMessage(typeof RTCPeerConnection === 'function' ? 'live' : 'blocked')";
          var worker = new Worker(URL.createObjectURL(new Blob([source], { type: 'text/javascript' })));
          worker.onmessage = function (event) { finish(event.data); };
          worker.onerror = function () { finish('blocked'); };
          setTimeout(function () { if (!window.__probe) { finish('blocked'); } }, 2000);
        } catch (_) { finish('blocked'); }
      })();
      </script></body></html>
      """
    }

    /// A real `TileWebView`, hosted and loaded from in-memory blobs.
    @MainActor
    private struct TileUnderTest {
      let webView: WKWebView
      let host: UIViewController

      func remove() { host.view.removeFromSuperview() }

      static func load(
        pages: [String: String],
        onRestrictedFeature: @escaping () -> Void = {}
      ) async throws -> TileUnderTest {
        var blobs: [String: Data] = [:]
        var resources: [String: TileResource] = [:]
        for (path, html) in pages {
          let data = Data(html.utf8)
          let cid = CID.fromBlob(data).string
          blobs[cid] = data
          resources[path] = TileResource(
            src: TileResourceSource(
              type: "blob", ref: TileResourceRef(link: cid), size: data.count,
              mimeType: "text/html; charset=utf-8"),
            contentType: "text/html; charset=utf-8", headers: [:])
        }
        let payloads = blobs
        let loader = TileResourceLoader(
          cacheDirectory: FileManager.default.temporaryDirectory
            .appendingPathComponent("tile-isolation-\(UUID().uuidString)", isDirectory: true),
          fetcher: { url in
            guard
              let cid = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "cid" })?.value,
              let payload = payloads[cid]
            else { throw TileResourceError.fetchFailed(statusCode: 404) }
            return payload
          })

        var created: WKWebView?
        var ready = false
        let view = TileWebView(
          manifest: TileManifest(name: "Isolation", sizing: nil, resources: resources),
          authorDID: TileNetworkIsolationTests.authorDID,
          pdsURL: TileNetworkIsolationTests.pdsURL,
          resourceLoader: loader,
          onRestrictedFeature: onRestrictedFeature,
          onLoadStateChange: { if $0 == .ready { ready = true } },
          onWebViewCreated: { created = $0 })
        let host = UIHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 320, height: 360)
        let window = try #require(
          UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first)
        host.view.alpha = 0.02
        window.addSubview(host.view)
        host.view.layoutIfNeeded()

        let deadline = Date().addingTimeInterval(30)
        while !ready && Date() < deadline {
          try await Task.sleep(for: .milliseconds(50))
        }
        #expect(ready, "The tile never loaded")
        return TileUnderTest(webView: try #require(created), host: host)
      }
    }
  }

  /// Counts datagrams on an ephemeral loopback port.
  private final class LoopbackSTUNListener: @unchecked Sendable {
    let port: UInt16
    private let descriptor: Int32

    init() throws {
      let socketHandle = socket(AF_INET, SOCK_DGRAM, 0)
      descriptor = socketHandle
      var address = sockaddr_in()
      address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
      address.sin_family = sa_family_t(AF_INET)
      address.sin_addr.s_addr = inet_addr("127.0.0.1")
      let size = socklen_t(MemoryLayout<sockaddr_in>.size)
      let bound = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socketHandle, $0, size) }
      }
      guard socketHandle >= 0, bound == 0 else { throw POSIXError(.EADDRNOTAVAIL) }
      var length = size
      _ = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socketHandle, $0, &length) }
      }
      port = UInt16(bigEndian: address.sin_port)
    }

    /// True once a datagram arrives; false if none does in time.
    func waitForPacket(seconds: Int) async -> Bool {
      let descriptor = descriptor
      return await Task.detached {
        var poller = pollfd(socketHandle: descriptor, events: Int16(POLLIN), revents: 0)
        return poll(&poller, 1, Int32(seconds * 1000)) > 0
      }.value
    }

    func close() {
      Darwin.close(descriptor)
    }
  }
#endif
