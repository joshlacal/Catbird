import OSLog
import SwiftUI
import WebKit
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - TileWebViewLoadState

enum TileWebViewLoadState: Equatable, Sendable {
  case loading
  case ready
  case failed(String)
}

// MARK: - TileWebView

/// Cross-platform hardened `WKWebView` host for running an isolated DASL Web Tile.
///
/// Enforces per-run ephemeral `wt-<nonce>://tile/` origin isolation, `.nonPersistent()` storage,
/// fail-closed `WKContentRuleList` egress blocking, document-start hardening, `tp-link` / `tp-size`
/// bridging, and strict `WKNavigationDelegate` / `WKUIDelegate` lockdowns.
struct TileWebView: View {
  let manifest: TileManifest
  let authorDID: String
  let pdsURL: URL
  let limits: TileSizeLimits
  let isScrollEnabled: Bool
  let resourceLoader: TileResourceLoader
  let capabilities: TileProtocolCapabilities
  let externalBridge: TileProtocolBridge?
  let onLinkRequest: ((TilePendingLinkRequest) -> Void)?
  let onSizeChange: ((TileSize) -> Void)?
  let onTitleChange: ((String) -> Void)?
  let onLoadStateChange: ((TileWebViewLoadState) -> Void)?
  let onBridgeReady: ((TileProtocolBridge) -> Void)?
  let onWebViewCreated: ((WKWebView) -> Void)?

  init(
    manifest: TileManifest,
    authorDID: String,
    pdsURL: URL,
    limits: TileSizeLimits = TileSizeLimits(),
    isScrollEnabled: Bool = false,
    resourceLoader: TileResourceLoader = .shared,
    capabilities: TileProtocolCapabilities = .standalone,
    bridge: TileProtocolBridge? = nil,
    onLinkRequest: ((TilePendingLinkRequest) -> Void)? = nil,
    onSizeChange: ((TileSize) -> Void)? = nil,
    onTitleChange: ((String) -> Void)? = nil,
    onLoadStateChange: ((TileWebViewLoadState) -> Void)? = nil,
    onBridgeReady: ((TileProtocolBridge) -> Void)? = nil,
    onWebViewCreated: ((WKWebView) -> Void)? = nil
  ) {
    self.manifest = manifest
    self.authorDID = authorDID
    self.pdsURL = pdsURL
    self.limits = limits
    self.isScrollEnabled = isScrollEnabled
    self.resourceLoader = resourceLoader
    self.capabilities = capabilities
    self.externalBridge = bridge
    self.onLinkRequest = onLinkRequest
    self.onSizeChange = onSizeChange
    self.onTitleChange = onTitleChange
    self.onLoadStateChange = onLoadStateChange
    self.onBridgeReady = onBridgeReady
    self.onWebViewCreated = onWebViewCreated
  }

  var body: some View {
    TilePlatformWebViewRepresentable(config: self)
  }
}

// MARK: - Platform Representable

#if os(iOS)
/// `WKWebView` subclass that automatically pauses media playback when detached from a window.
final class TileAutoPausingWKWebView: WKWebView {
  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window == nil {
      pauseAllMediaPlayback()
    }
  }
}

private struct TilePlatformWebViewRepresentable: UIViewRepresentable {
  let config: TileWebView

  func makeCoordinator() -> TileWebViewCoordinator {
    TileWebViewCoordinator(config: config)
  }

  func makeUIView(context: Context) -> WKWebView {
    let configuration = context.coordinator.makeConfiguration()
    configuration.allowsInlineMediaPlayback = true
    configuration.allowsPictureInPictureMediaPlayback = false
    configuration.allowsAirPlayForMediaPlayback = false
    configuration.mediaTypesRequiringUserActionForPlayback = .all

    let webView = TileAutoPausingWKWebView(frame: .zero, configuration: configuration)
    webView.navigationDelegate = context.coordinator
    webView.uiDelegate = context.coordinator
    webView.allowsLinkPreview = false
    webView.allowsBackForwardNavigationGestures = false
    webView.scrollView.bounces = false
    webView.scrollView.isScrollEnabled = config.isScrollEnabled

    context.coordinator.startLoading(webView: webView)
    return webView
  }

  func updateUIView(_ webView: WKWebView, context: Context) {
    if webView.scrollView.isScrollEnabled != config.isScrollEnabled {
      webView.scrollView.isScrollEnabled = config.isScrollEnabled
    }
    context.coordinator.update(from: config)
  }

  static func dismantleUIView(_ webView: WKWebView, coordinator: TileWebViewCoordinator) {
    coordinator.teardown(webView: webView)
  }
}
#elseif os(macOS)
private struct TilePlatformWebViewRepresentable: NSViewRepresentable {
  let config: TileWebView

  func makeCoordinator() -> TileWebViewCoordinator {
    TileWebViewCoordinator(config: config)
  }

  func makeNSView(context: Context) -> WKWebView {
    let configuration = context.coordinator.makeConfiguration()
    configuration.mediaTypesRequiringUserActionForPlayback = .all

    let webView = WKWebView(frame: .zero, configuration: configuration)
    webView.navigationDelegate = context.coordinator
    webView.uiDelegate = context.coordinator
    webView.allowsLinkPreview = false
    webView.allowsBackForwardNavigationGestures = false
    webView.allowsMagnification = false

    context.coordinator.startLoading(webView: webView)
    return webView
  }

  func updateNSView(_ webView: WKWebView, context: Context) {
    context.coordinator.update(from: config)
  }

  static func dismantleNSView(_ webView: WKWebView, coordinator: TileWebViewCoordinator) {
    coordinator.teardown(webView: webView)
  }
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
  private var titleObservation: NSKeyValueObservation?
  private var hasTornDown = false

  init(config: TileWebView) {
    let scheme = config.externalBridge?.expectedScheme ?? TileSchemeGenerator.makeEphemeralScheme()
    self.manifest = config.manifest
    self.transport = TileWKURLSchemeHandler(
      scheme: scheme,
      manifest: config.manifest,
      authorDID: config.authorDID,
      pdsURL: config.pdsURL,
      resourceLoader: config.resourceLoader,
      capabilities: config.capabilities
    )
    self.bridge = config.externalBridge ?? TileProtocolBridge(
      expectedScheme: scheme,
      sizing: config.manifest.sizing,
      limits: config.limits
    )
    self.lastLimits = config.limits
    self.onTitleChange = config.onTitleChange
    self.onLoadStateChange = config.onLoadStateChange
    self.onBridgeReady = config.onBridgeReady
    self.onWebViewCreated = config.onWebViewCreated
    super.init()

    self.bridge.onLinkRequest = config.onLinkRequest
    self.bridge.onSizeChange = config.onSizeChange
  }

  func makeConfiguration() -> WKWebViewConfiguration {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = true
    configuration.suppressesIncrementalRendering = false

    let hardeningScript = WKUserScript(
      source: TileRuntimeScripts.documentStartHardeningScript(fit: manifest.sizing?.fit),
      injectionTime: .atDocumentStart,
      forMainFrameOnly: false
    )
    configuration.userContentController.addUserScript(hardeningScript)
    configuration.userContentController.add(
      bridge.makeWeakHandler(),
      contentWorld: .page,
      name: TileRuntimeScripts.bridgeHandlerName
    )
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
        self.onLoadStateChange?(.failed(error.localizedDescription))
      }
    }
  }

  func update(from config: TileWebView) {
    onTitleChange = config.onTitleChange
    onLoadStateChange = config.onLoadStateChange
    onBridgeReady = config.onBridgeReady
    onWebViewCreated = config.onWebViewCreated
    bridge.onLinkRequest = config.onLinkRequest
    bridge.onSizeChange = config.onSizeChange
    if config.limits != lastLimits {
      lastLimits = config.limits
      bridge.updateHostLimits(config.limits)
    }
  }

  func teardown(webView: WKWebView) {
    guard !hasTornDown else { return }
    hasTornDown = true
    loadTask?.cancel(); loadTask = nil
    titleObservation?.invalidate(); titleObservation = nil
    webView.pauseAllMediaPlayback()
    webView.stopLoading()
    webView.navigationDelegate = nil
    webView.uiDelegate = nil
    let controller = webView.configuration.userContentController
    controller.removeScriptMessageHandler(forName: TileRuntimeScripts.bridgeHandlerName, contentWorld: .page)
    controller.removeAllUserScripts()
    controller.removeAllContentRuleLists()

    transport.teardown()
    bridge.teardown()

    let dataStore = webView.configuration.websiteDataStore
    dataStore.removeData(
      ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
      modifiedSince: .distantPast
    ) {}
  }

  // MARK: - WKNavigationDelegate

  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
  ) {
    guard let url = navigationAction.request.url else {
      decisionHandler(.cancel)
      return
    }

    if navigationAction.shouldPerformDownload {
      decisionHandler(.cancel)
      return
    }

    let scheme = url.scheme?.lowercased() ?? ""

    if transport.isExpectedOrigin(url) {
      decisionHandler(.allow)
      return
    }

    let isSubframe = navigationAction.targetFrame?.isMainFrame == false
    if isSubframe && (scheme == "blob" || scheme == "data" || url.absoluteString.lowercased() == "about:blank") {
      decisionHandler(.allow)
      return
    }

    if !isSubframe && navigationAction.navigationType == .linkActivated && (scheme == "http" || scheme == "https") {
      bridge.submitNavigationLinkRequest(url)
    }

    decisionHandler(.cancel)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard !hasTornDown else { return }
    onLoadStateChange?(.ready)
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    handleNavigationError(error)
  }

  func webView(
    _ webView: WKWebView,
    didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    handleNavigationError(error)
  }

  private func handleNavigationError(_ error: Error) {
    guard !hasTornDown else { return }
    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
      return
    }
    onLoadStateChange?(.failed(error.localizedDescription))
  }

  // MARK: - WKUIDelegate Lockdowns

  func webView(
    _ webView: WKWebView,
    createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction,
    windowFeatures: WKWindowFeatures
  ) -> WKWebView? { nil }

  func webView(
    _ webView: WKWebView,
    runJavaScriptAlertPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping () -> Void
  ) { completionHandler() }

  func webView(
    _ webView: WKWebView,
    runJavaScriptConfirmPanelWithMessage message: String,
    initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping (Bool) -> Void
  ) { completionHandler(false) }

  func webView(
    _ webView: WKWebView,
    runJavaScriptTextInputPanelWithPrompt prompt: String,
    defaultText: String?,
    initiatedByFrame frame: WKFrameInfo,
    completionHandler: @escaping (String?) -> Void
  ) { completionHandler(nil) }

  func webView(
    _ webView: WKWebView,
    requestMediaCapturePermissionFor origin: WKSecurityOrigin,
    initiatedByFrame frame: WKFrameInfo,
    type: WKMediaCaptureType,
    decisionHandler: @escaping (WKPermissionDecision) -> Void
  ) { decisionHandler(.deny) }
}
