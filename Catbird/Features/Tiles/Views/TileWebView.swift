import OSLog
import SwiftUI
import WebKit
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - TileViewportZoomCalculator

/// Computes viewport/transform scale factors to fit fixed-width desktop tiles inside narrower
/// viewports without shrinking responsive tiles or disturbing 1.0x CSS border/flex layout.
enum TileViewportZoomCalculator {
  static let defaultMinZoom: CGFloat = 0.35
  static let maxTargetViewportWidth = 16_384

  static func targetZoom(currentZoom: CGFloat, viewportWidth: CGFloat, contentWidth: CGFloat, minZoom: CGFloat = defaultMinZoom) -> CGFloat? {
    guard currentZoom.isFinite, currentZoom > 0, viewportWidth.isFinite, viewportWidth > 2,
          contentWidth.isFinite, contentWidth > 0, minZoom.isFinite, minZoom > 0, minZoom <= 1.0,
          contentWidth > viewportWidth + 1 else { return nil }
    let rawNext = currentZoom * ((viewportWidth - 2) / contentWidth)
    guard rawNext.isFinite else { return nil }
    let clamped = max(minZoom, min(1.0, rawNext))
    return abs(clamped - currentZoom) > 0.01 ? clamped : nil
  }

  static func clampedTargetViewportWidth(contentWidth: CGFloat, boundsWidth: CGFloat) -> Int? {
    guard contentWidth.isFinite, contentWidth > 0, boundsWidth.isFinite, boundsWidth > 0 else { return nil }
    let clamped = min(CGFloat(maxTargetViewportWidth), max(ceil(contentWidth), ceil(boundsWidth)))
    return clamped.isFinite && clamped >= 1 ? min(maxTargetViewportWidth, max(1, Int(clamped))) : nil
  }

  static func scalePlan(currentZoom: CGFloat, boundsWidth: CGFloat, viewportWidth: CGFloat, contentWidth: CGFloat, minZoom: CGFloat = defaultMinZoom) -> (zoom: CGFloat, targetViewportWidth: Int)? {
    guard viewportWidth.isFinite, viewportWidth > 2, contentWidth.isFinite, contentWidth > viewportWidth + 1, boundsWidth.isFinite, boundsWidth > 2,
          let zoom = targetZoom(currentZoom: currentZoom, viewportWidth: min(viewportWidth, boundsWidth), contentWidth: contentWidth, minZoom: minZoom),
          let targetWidth = clampedTargetViewportWidth(contentWidth: contentWidth, boundsWidth: boundsWidth)
    else { return nil }
    return (zoom: zoom, targetViewportWidth: targetWidth)
  }
}

enum TileWebViewLoadState: Equatable, Sendable { case loading, ready, failed(String) }

/// Cross-platform hardened `WKWebView` host for running an isolated DASL Web Tile.
/// Enforces per-run ephemeral `wt-<nonce>://tile/` origin isolation, `.nonPersistent()` storage,
/// fail-closed `WKContentRuleList` egress blocking, document-start hardening, `tp-link`/`tp-size`,
/// and strict `WKNavigationDelegate`/`WKUIDelegate` lockdowns.
struct TileWebView: View {
  let manifest: TileManifest
  let authorDID: String
  let pdsURL: URL
  var limits = TileSizeLimits()
  var isScrollEnabled = false
  var resourceLoader: TileResourceLoader = .shared
  var capabilities: TileProtocolCapabilities = .standalone
  var bridge: TileProtocolBridge?
  var onLinkRequest: ((TilePendingLinkRequest) -> Void)?
  var onSizeChange: ((TileSize) -> Void)?
  var onTitleChange: ((String) -> Void)?
  var onLoadStateChange: ((TileWebViewLoadState) -> Void)?
  var onBridgeReady: ((TileProtocolBridge) -> Void)?
  var onWebViewCreated: ((WKWebView) -> Void)?
  var body: some View { TilePlatformWebViewRepresentable(config: self) }
}

// MARK: - Platform Representable

@MainActor
private protocol TileBoundsNotifyingWebView: AnyObject {
  var onBoundsWidthChange: ((CGFloat) -> Void)? { get set }
}

#if os(iOS)
/// `WKWebView` subclass that pauses media playback when detached and reports width changes.
final class TileAutoPausingWKWebView: WKWebView, TileBoundsNotifyingWebView {
  var onBoundsWidthChange: ((CGFloat) -> Void)?
  private var lastReportedBoundsWidth: CGFloat = 0

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil { pauseAllMediaPlayback() }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let width = bounds.width
    if abs(width - lastReportedBoundsWidth) > 1 { lastReportedBoundsWidth = width; onBoundsWidthChange?(width) }
  }
}

private struct TilePlatformWebViewRepresentable: UIViewRepresentable {
  let config: TileWebView
  func makeCoordinator() -> TileWebViewCoordinator { TileWebViewCoordinator(config: config) }

  func makeUIView(context: Context) -> WKWebView {
    let configuration = context.coordinator.makeConfiguration()
    configuration.allowsInlineMediaPlayback = true
    configuration.allowsPictureInPictureMediaPlayback = false
    configuration.allowsAirPlayForMediaPlayback = false
    configuration.mediaTypesRequiringUserActionForPlayback = .all
    let webView = TileAutoPausingWKWebView(frame: .zero, configuration: configuration)
    webView.navigationDelegate = context.coordinator; webView.uiDelegate = context.coordinator
    webView.allowsLinkPreview = false; webView.allowsBackForwardNavigationGestures = false
    webView.scrollView.bounces = false; webView.scrollView.isScrollEnabled = config.isScrollEnabled
    webView.onBoundsWidthChange = { [weak coordinator = context.coordinator, weak webView] _ in
      guard let coordinator, let webView else { return }
      coordinator.handleBoundsWidthChange(webView: webView)
    }
    context.coordinator.startLoading(webView: webView)
    return webView
  }

  func updateUIView(_ webView: WKWebView, context: Context) {
    if webView.scrollView.isScrollEnabled != config.isScrollEnabled { webView.scrollView.isScrollEnabled = config.isScrollEnabled }
    context.coordinator.update(from: config)
    context.coordinator.handleBoundsWidthChange(webView: webView)
  }

  static func dismantleUIView(_ webView: WKWebView, coordinator: TileWebViewCoordinator) { coordinator.teardown(webView: webView) }
}
#elseif os(macOS)
private final class TileBoundsObservingWKWebView: WKWebView, TileBoundsNotifyingWebView {
  var onBoundsWidthChange: ((CGFloat) -> Void)?
  private var lastReportedBoundsWidth: CGFloat = 0

  override func layout() {
    super.layout()
    let width = bounds.width
    if abs(width - lastReportedBoundsWidth) > 1 { lastReportedBoundsWidth = width; onBoundsWidthChange?(width) }
  }
}

private struct TilePlatformWebViewRepresentable: NSViewRepresentable {
  let config: TileWebView
  func makeCoordinator() -> TileWebViewCoordinator { TileWebViewCoordinator(config: config) }

  func makeNSView(context: Context) -> WKWebView {
    let configuration = context.coordinator.makeConfiguration()
    configuration.mediaTypesRequiringUserActionForPlayback = .all
    let webView = TileBoundsObservingWKWebView(frame: .zero, configuration: configuration)
    webView.navigationDelegate = context.coordinator; webView.uiDelegate = context.coordinator
    webView.allowsLinkPreview = false; webView.allowsBackForwardNavigationGestures = false; webView.allowsMagnification = false
    webView.onBoundsWidthChange = { [weak coordinator = context.coordinator, weak webView] _ in
      guard let coordinator, let webView else { return }
      coordinator.handleBoundsWidthChange(webView: webView)
    }
    context.coordinator.startLoading(webView: webView)
    return webView
  }

  func updateNSView(_ webView: WKWebView, context: Context) {
    context.coordinator.update(from: config)
    context.coordinator.handleBoundsWidthChange(webView: webView)
  }

  static func dismantleNSView(_ webView: WKWebView, coordinator: TileWebViewCoordinator) { coordinator.teardown(webView: webView) }
}
#endif

// MARK: - TileWebViewCoordinator

@MainActor
final class TileWebViewCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
  let transport: TileWKURLSchemeHandler
  let bridge: TileProtocolBridge

  private let manifest: TileManifest
  private let tileLogger = Logger(subsystem: "blue.catbird", category: "TileWebView")
  private var onTitleChange: ((String) -> Void)?
  private var onLoadStateChange: ((TileWebViewLoadState) -> Void)?
  private var onBridgeReady: ((TileProtocolBridge) -> Void)?
  private var onWebViewCreated: ((WKWebView) -> Void)?
  private var lastLimits: TileSizeLimits
  private var loadTask: Task<Void, Never>?
  private var overflowFitTask: Task<Void, Never>?
  private var titleObservation: NSKeyValueObservation?
  private var hasFinishedNavigation = false
  private var lastMeasuredBoundsWidth: CGFloat = 0
  private var appliedOverflowZoom: CGFloat = 1.0
  private var hasTornDown = false

  init(config: TileWebView) {
    let scheme = config.bridge?.expectedScheme ?? TileSchemeGenerator.makeEphemeralScheme()
    self.manifest = config.manifest
    self.transport = TileWKURLSchemeHandler(scheme: scheme, manifest: config.manifest, authorDID: config.authorDID, pdsURL: config.pdsURL, resourceLoader: config.resourceLoader, capabilities: config.capabilities)
    self.bridge = config.bridge ?? TileProtocolBridge(expectedScheme: scheme, sizing: config.manifest.sizing, limits: config.limits)
    self.lastLimits = config.limits
    self.onTitleChange = config.onTitleChange; self.onLoadStateChange = config.onLoadStateChange
    self.onBridgeReady = config.onBridgeReady; self.onWebViewCreated = config.onWebViewCreated
    super.init()
    self.bridge.onLinkRequest = config.onLinkRequest; self.bridge.onSizeChange = config.onSizeChange
  }

  func makeConfiguration() -> WKWebViewConfiguration {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = true
    configuration.suppressesIncrementalRendering = false
    let hardeningScript = WKUserScript(source: TileRuntimeScripts.documentStartHardeningScript(fit: manifest.sizing?.fit), injectionTime: .atDocumentStart, forMainFrameOnly: false)
    configuration.userContentController.addUserScript(hardeningScript)
    configuration.userContentController.add(bridge.makeWeakHandler(), contentWorld: .page, name: TileRuntimeScripts.bridgeHandlerName)
    transport.attach(to: configuration)
    return configuration
  }

  func startLoading(webView: WKWebView) {
    bridge.attach(to: webView)
    titleObservation = webView.observe(\.title, options: [.new]) { [weak self] observed, _ in
      Task { @MainActor [weak self] in
        guard let self, !self.hasTornDown, let title = observed.title, !title.isEmpty else { return }
        self.onTitleChange?(title)
      }
    }
    // Deliver callbacks asynchronously outside makeUIView/makeNSView so SwiftUI `@State` writes stick.
    loadTask = Task { @MainActor [weak self, weak webView] in
      guard let self, let webView, !Task.isCancelled, !self.hasTornDown else { return }
      self.onBridgeReady?(self.bridge)
      self.onWebViewCreated?(webView)
      self.onLoadStateChange?(.loading)
      do {
        let ruleList = try await TileContentRuleListStore.shared.compiledRuleList()
        guard !Task.isCancelled, !self.hasTornDown else { return }
        webView.configuration.userContentController.add(ruleList)
        webView.load(URLRequest(url: self.transport.rootURL))
      } catch {
        guard !Task.isCancelled, !self.hasTornDown else { return }
        self.tileLogger.error("Failed compiling tile egress rule list: \(error.localizedDescription, privacy: .public)")
        let message = UserFacingError.message(
          for: error,
          action: String(localized: "load this tile", comment: "Action phrase when a web tile fails to initialize")
        ) ?? String(localized: "Couldn’t load this tile. Try again.", comment: "Fallback error when a web tile fails to initialize")
        self.onLoadStateChange?(.failed(message))
      }
    }
  }

  func update(from config: TileWebView) {
    onTitleChange = config.onTitleChange; onLoadStateChange = config.onLoadStateChange
    onBridgeReady = config.onBridgeReady; onWebViewCreated = config.onWebViewCreated
    bridge.onLinkRequest = config.onLinkRequest; bridge.onSizeChange = config.onSizeChange
    if config.limits != lastLimits { lastLimits = config.limits; bridge.updateHostLimits(config.limits) }
  }

  func handleBoundsWidthChange(webView: WKWebView) {
    guard !hasTornDown, hasFinishedNavigation else { return }
    let width = webView.bounds.width
    guard width.isFinite, width > 2, abs(width - lastMeasuredBoundsWidth) > 1 else { return }
    scheduleOverflowFitMeasurement(webView: webView, resetZoomFirst: abs(appliedOverflowZoom - 1.0) > 0.001)
  }

  func teardown(webView: WKWebView) {
    guard !hasTornDown else { return }
    hasTornDown = true
    loadTask?.cancel(); loadTask = nil
    overflowFitTask?.cancel(); overflowFitTask = nil
    hasFinishedNavigation = false; lastMeasuredBoundsWidth = 0; appliedOverflowZoom = 1.0
    titleObservation?.invalidate(); titleObservation = nil
    (webView as? any TileBoundsNotifyingWebView)?.onBoundsWidthChange = nil
    webView.pauseAllMediaPlayback(); webView.stopLoading()
    webView.navigationDelegate = nil; webView.uiDelegate = nil
    let controller = webView.configuration.userContentController
    controller.removeScriptMessageHandler(forName: TileRuntimeScripts.bridgeHandlerName, contentWorld: .page)
    controller.removeAllUserScripts(); controller.removeAllContentRuleLists()
    transport.teardown(); bridge.teardown()
    webView.configuration.websiteDataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
  }

  // MARK: - WKNavigationDelegate & WKUIDelegate

  func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
    guard let url = navigationAction.request.url, !navigationAction.shouldPerformDownload else { decisionHandler(.cancel); return }
    let scheme = url.scheme?.lowercased() ?? ""
    if transport.isExpectedOrigin(url) { decisionHandler(.allow); return }
    let isSubframe = navigationAction.targetFrame?.isMainFrame == false
    if isSubframe && (scheme == "blob" || scheme == "data" || url.absoluteString.lowercased() == "about:blank") { decisionHandler(.allow); return }
    if !isSubframe && navigationAction.navigationType == .linkActivated && (scheme == "http" || scheme == "https") {
      bridge.submitNavigationLinkRequest(url)
    }
    decisionHandler(.cancel)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard !hasTornDown else { return }
    hasFinishedNavigation = true
    appliedOverflowZoom = 1.0
    onLoadStateChange?(.ready)
    scheduleOverflowFitMeasurement(webView: webView, resetZoomFirst: false)
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { handleNavigationError(error) }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { handleNavigationError(error) }

  private func handleNavigationError(_ error: Error) {
    guard !hasTornDown else { return }
    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
    tileLogger.error("Tile navigation failed: \(error.localizedDescription, privacy: .public)")
    let message = UserFacingError.message(
      for: error,
      action: String(localized: "load this tile", comment: "Action phrase when a web tile fails to load")
    ) ?? String(localized: "Couldn’t load this tile. Try again.", comment: "Fallback error when a web tile fails to load")
    onLoadStateChange?(.failed(message))
  }

  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
  func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) { completionHandler() }
  func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) { completionHandler(false) }
  func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) { completionHandler(nil) }
  func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) { decisionHandler(.deny) }
}

// MARK: - Horizontal Overflow Auto-Fit

private extension TileWebViewCoordinator {
  func scheduleOverflowFitMeasurement(webView: WKWebView, resetZoomFirst: Bool) {
    guard !hasTornDown else { return }
    let boundsWidth = webView.bounds.width
    guard boundsWidth.isFinite, boundsWidth > 2 else { return }
    lastMeasuredBoundsWidth = boundsWidth
    overflowFitTask?.cancel()
    overflowFitTask = Task { @MainActor [weak self, weak webView] in
      guard let self, let webView, !Task.isCancelled, !self.hasTornDown else { return }
      if resetZoomFirst {
        await self.resetOverflowScale(in: webView)
        try? await Task.sleep(for: .milliseconds(40))
        guard !Task.isCancelled, !self.hasTornDown, abs(webView.bounds.width - boundsWidth) <= 1 else { return }
      }
      guard let metrics = await self.measureViewportOverflow(in: webView, expectedViewport: boundsWidth) else { return }
      guard !Task.isCancelled, !self.hasTornDown, abs(webView.bounds.width - boundsWidth) <= 1 else { return }
      if let plan = TileViewportZoomCalculator.scalePlan(currentZoom: self.appliedOverflowZoom, boundsWidth: boundsWidth, viewportWidth: metrics.viewportWidth, contentWidth: metrics.contentWidth) {
        await self.applyOverflowScale(plan.zoom, targetViewportWidth: plan.targetViewportWidth, in: webView)
      }
    }
  }

  func applyOverflowScale(_ scale: CGFloat, targetViewportWidth: Int, in webView: WKWebView) async {
    appliedOverflowZoom = scale
    let scaleStr = String(format: "%.4f", Double(scale))
    _ = try? await webView.callAsyncJavaScript(Self.applyScaleScript, arguments: ["targetWidth": targetViewportWidth, "scale": scaleStr], in: nil, contentWorld: .defaultClient)
  }

  func resetOverflowScale(in webView: WKWebView) async {
    appliedOverflowZoom = 1.0
    _ = try? await webView.callAsyncJavaScript(Self.resetScaleScript, arguments: [:], in: nil, contentWorld: .defaultClient)
    #if os(iOS)
    if abs(webView.scrollView.zoomScale - 1.0) > 0.001 { webView.scrollView.setZoomScale(1.0, animated: false) }
    #endif
  }

  func measureViewportOverflow(in webView: WKWebView, expectedViewport: CGFloat) async -> (viewportWidth: CGFloat, contentWidth: CGFloat)? {
    guard
      let raw = try? await webView.callAsyncJavaScript(Self.overflowMeasurementScript, arguments: ["expectedViewport": Double(expectedViewport)], in: nil, contentWorld: .defaultClient),
      let values = raw as? [NSNumber], values.count == 2
    else { return nil }
    let viewportWidth = CGFloat(values[0].doubleValue), contentWidth = CGFloat(values[1].doubleValue)
    guard viewportWidth.isFinite, viewportWidth > 0, contentWidth.isFinite, contentWidth > 0 else { return nil }
    return (viewportWidth: viewportWidth, contentWidth: contentWidth)
  }

  #if os(iOS)
  // Scale fixed-width tiles via viewport scale (keeping CSS layout at 1.0x so exact flex/border grids never wrap).
  static let applyScaleScript = """
    let m = document.querySelector('meta[name="viewport"]');
    if (globalThis.__cbOrigVP === undefined) { globalThis.__cbOrigVP = m ? (m.getAttribute('content') || '') : null; }
    if (!m) { m = document.createElement('meta'); m.name = 'viewport'; (document.head || document.documentElement).appendChild(m); }
    m.setAttribute('content', 'width=' + targetWidth + ', initial-scale=' + scale + ', minimum-scale=' + scale + ', maximum-scale=' + scale);
    """
  static let resetScaleScript = """
    const m = document.querySelector('meta[name="viewport"]');
    if (globalThis.__cbOrigVP === null) { if (m) { m.remove(); } }
    else if (typeof globalThis.__cbOrigVP === 'string' && m) { m.setAttribute('content', globalThis.__cbOrigVP); }
    """
  #else
  static let applyScaleScript = """
    const el = document.documentElement; if (!el) { return; }
    if (globalThis.__cbOrigStyle === undefined) { globalThis.__cbOrigStyle = { w: el.style.width, t: el.style.transform, o: el.style.transformOrigin }; }
    el.style.width = targetWidth + 'px'; el.style.transform = 'scale(' + scale + ')'; el.style.transformOrigin = '0 0';
    """
  static let resetScaleScript = """
    const el = document.documentElement, orig = globalThis.__cbOrigStyle;
    if (el && orig) { el.style.width = orig.w; el.style.transform = orig.t; el.style.transformOrigin = orig.o; }
    """
  #endif

  static let overflowMeasurementScript = """
    await new Promise((r) => { let d = false; const f = () => { if (!d) { d = true; clearTimeout(t); r(); } }; const t = setTimeout(f, 60); if (typeof requestAnimationFrame === 'function') { requestAnimationFrame(() => requestAnimationFrame(f)); } });
    const docEl = document.documentElement, body = document.body, expected = Number(expectedViewport) || 0;
    const innerW = Number(window.innerWidth) || 0, clientW = docEl ? Number(docEl.clientWidth) || 0 : 0;
    const viewportWidth = (clientW > innerW && expected > 0 && Math.abs(clientW - expected) <= 2) ? clientW : (innerW || clientW);
    let contentWidth = docEl ? Math.ceil(Number(docEl.scrollWidth) || 0) : 0;
    if (body) {
      const style = getComputedStyle(body), overflowX = style ? style.overflowX : '', rect = body.getBoundingClientRect();
      const marginLeft = Math.max(0, parseFloat(style ? style.marginLeft : '0') || 0), parsedMarginRight = parseFloat(style ? style.marginRight : '0') || 0;
      const marginRight = (rect.right >= viewportWidth - 64) ? Math.max(0, parsedMarginRight) : Math.max(0, Math.min(parsedMarginRight, marginLeft));
      contentWidth = Math.max(contentWidth, Math.ceil((Number(rect.right) || 0) + marginRight));
      if (overflowX !== 'hidden' && overflowX !== 'clip') {
        const bL = Math.max(0, parseFloat(style ? style.borderLeftWidth : '0') || 0), bR = Math.max(0, parseFloat(style ? style.borderRightWidth : '0') || 0);
        const bodyScrollWidth = Math.ceil(Number(body.scrollWidth) || 0);
        contentWidth = Math.max(contentWidth, bodyScrollWidth, Math.ceil(Math.max(0, Number(rect.left) || 0) + bL + bodyScrollWidth + bR + marginRight));
      }
    }
    return [viewportWidth, contentWidth];
    """
}
