import CoreFoundation
import Foundation
import WebKit
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - TileProtocolCapabilities

/// Declares which optional DASL Web Tiles host protocols are exposed in this context.
struct TileProtocolCapabilities: Equatable, Sendable {
  var supportsData: Bool = false

  /// Standalone feed, thread, quote, and chat embed mode (`tp-data` returns HTTP 404).
  static let standalone = TileProtocolCapabilities(supportsData: false)
}

// MARK: - TilePendingLinkRequest

/// Pending `tp-link` confirmation request presented natively outside the WebView.
struct TilePendingLinkRequest: Identifiable, Equatable, Sendable {
  let id: String
  let url: URL
  let requestID: String?
}

// MARK: - TileExternalLinkOpener

/// Opens confirmed `tp-link` URLs strictly in the system browser, bypassing `URLHandler`
/// so untrusted tiles can never invoke Catbird OAuth callbacks or `ExternalURLIntent` routes.
enum TileExternalLinkOpener {
  static let maxURLLength = 8192

  /// Validates that `url` is an absolute `http:` or `https:` URL within length limits.
  static func isAllowedExternalURL(_ url: URL) -> Bool {
    guard
      let scheme = url.scheme?.lowercased(),
      scheme == "http" || scheme == "https",
      let host = url.host, !host.isEmpty
    else {
      return false
    }
    let raw = url.absoluteString
    guard raw.count <= maxURLLength else { return false }
    return !raw.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
  }

  /// Opens `url` directly in the system browser (never `URLHandler`).
  @MainActor
  static func openInSystemBrowser(
    _ url: URL,
    opener: (@MainActor (URL) async -> Bool)? = nil
  ) async -> Bool {
    guard isAllowedExternalURL(url) else { return false }
    if let opener {
      return await opener(url)
    }
    #if os(iOS)
    return await UIApplication.shared.open(url, options: [:])
    #elseif os(macOS)
    return NSWorkspace.shared.open(url)
    #else
    return false
    #endif
  }
}

// MARK: - WeakTileScriptMessageHandler

/// Weak proxy breaking the `WKUserContentController -> WKScriptMessageHandler` retain cycle.
final class WeakTileScriptMessageHandler: NSObject, WKScriptMessageHandler {
  private weak var delegate: (any WKScriptMessageHandler)?

  init(delegate: any WKScriptMessageHandler) {
    self.delegate = delegate
    super.init()
  }

  func userContentController(
    _ userContentController: WKUserContentController,
    didReceive message: WKScriptMessage
  ) {
    delegate?.userContentController(userContentController, didReceive: message)
  }
}

// MARK: - TileProtocolBridge

/// Validates and dispatches `tp-link` and `tp-size` bridge messages for a single tile run.
@MainActor
final class TileProtocolBridge: NSObject, WKScriptMessageHandler {
  nonisolated static let maxPayloadBytes = 4 * 1024 * 1024
  nonisolated static let maxURLLength = TileExternalLinkOpener.maxURLLength
  nonisolated static let maxRequestIDLength = 256
  nonisolated static let defaultLinkTimeout: Duration = .seconds(30)

  let expectedScheme: String
  let expectedHost: String
  let bridgeToken: String
  let sizeNegotiator: TileSizeNegotiator

  private(set) var pendingLinkRequest: TilePendingLinkRequest?

  var onLinkRequest: ((TilePendingLinkRequest) -> Void)?
  var onSizeChange: ((TileSize) -> Void)?
  var onRestrictedFeature: (() -> Void)?

  private weak var webView: WKWebView?
  private let evaluateJS: ((String) -> Void)?
  private let linkTimeoutDuration: Duration
  private var linkTimeoutTask: Task<Void, Never>?
  private var linkActivationGate: TileLinkActivationGate
  /// VoiceOver and Switch Control activate links without a touch the host can observe.
  private let activatesWithoutTouch: () -> Bool

  init(
    expectedScheme: String,
    expectedHost: String = "tile",
    bridgeToken: String = TileSchemeGenerator.makeBridgeToken(),
    sizing: TileSizing? = nil,
    limits: TileSizeLimits = TileSizeLimits(),
    initialFallbackSize: TileSize = TileSize(width: 320, height: 360),
    sizeCoalesceDuration: Duration = .milliseconds(150),
    linkTimeoutDuration: Duration = TileProtocolBridge.defaultLinkTimeout,
    linkActivationGate: TileLinkActivationGate = TileLinkActivationGate(),
    activatesWithoutTouch: @escaping () -> Bool = TileProtocolBridge.isAssistiveActivationRunning,
    evaluateJS: ((String) -> Void)? = nil
  ) {
    self.expectedScheme = expectedScheme
    self.expectedHost = expectedHost
    self.bridgeToken = bridgeToken
    self.linkTimeoutDuration = linkTimeoutDuration
    self.linkActivationGate = linkActivationGate
    self.activatesWithoutTouch = activatesWithoutTouch
    self.evaluateJS = evaluateJS
    self.sizeNegotiator = TileSizeNegotiator(
      sizing: sizing,
      limits: limits,
      initialFallback: initialFallbackSize,
      coalesceDuration: sizeCoalesceDuration
    )
    super.init()

    self.sizeNegotiator.onGrant = { [weak self] grant in
      guard let self else { return }
      self.onSizeChange?(grant.size)
      self.deliverSizeGrant(grant)
    }
  }

  func attach(to webView: WKWebView) {
    self.webView = webView
  }

  func makeWeakHandler() -> WeakTileScriptMessageHandler {
    WeakTileScriptMessageHandler(delegate: self)
  }

  func teardown() {
    linkTimeoutTask?.cancel()
    linkTimeoutTask = nil
    pendingLinkRequest = nil
    linkActivationGate.reset()
    sizeNegotiator.cancel()
    webView = nil
  }

  static func isAssistiveActivationRunning() -> Bool {
    #if os(iOS)
      return UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
    #elseif os(macOS)
      return NSWorkspace.shared.isVoiceOverEnabled || NSWorkspace.shared.isSwitchControlEnabled
    #else
      return false
    #endif
  }

  private func consumeLinkActivation() -> Bool {
    linkActivationGate.consumeGestureIfAllowed(requiringGesture: !activatesWithoutTouch())
  }

  /// Records a genuine native touch, pointer, or keyboard interaction on the host WebView.
  func recordNativeUserInteraction() {
    linkActivationGate.recordNativeGesture()
  }

  func updateHostLimits(_ limits: TileSizeLimits) {
    _ = sizeNegotiator.updateLimits(limits)
  }

  /// Resolves the active `tp-link` confirmation prompt and notifies the tile if it had a request ID.
  func resolveLinkRequest(requestID: String?, opened: Bool) {
    if let pending = pendingLinkRequest,
       pending.requestID == requestID || (requestID == nil && pending.requestID == nil) {
      linkTimeoutTask?.cancel()
      linkTimeoutTask = nil
      pendingLinkRequest = nil
    }
    if !opened { linkActivationGate.recordCancellation() }
    if let requestID {
      deliverLinkDecision(id: requestID, opened: opened)
    }
  }

  /// Resolves a specific pending link request by its unique prompt identifier.
  func resolvePendingLink(_ request: TilePendingLinkRequest, opened: Bool) {
    if pendingLinkRequest?.id == request.id {
      linkTimeoutTask?.cancel()
      linkTimeoutTask = nil
      pendingLinkRequest = nil
    }
    if !opened { linkActivationGate.recordCancellation() }
    if let requestID = request.requestID {
      deliverLinkDecision(id: requestID, opened: opened)
    }
  }

  /// Fallback entry point for main-frame `.linkActivated` navigations not intercepted in JS.
  func submitNavigationLinkRequest(_ url: URL) {
    guard TileExternalLinkOpener.isAllowedExternalURL(url) else { return }
    guard pendingLinkRequest == nil, consumeLinkActivation() else { return }
    enqueuePendingLink(url: url, requestID: nil)
  }

  // MARK: - WKScriptMessageHandler

  func userContentController(
    _ userContentController: WKUserContentController,
    didReceive message: WKScriptMessage
  ) {
    guard message.frameInfo.isMainFrame else { return }
    let origin = message.frameInfo.securityOrigin
    handleMessage(
      body: message.body,
      originScheme: origin.protocol,
      originHost: origin.host,
      isMainFrame: message.frameInfo.isMainFrame
    )
  }

  /// Testable message entry point enforcing main-frame, origin, token, payload size, and protocol contracts.
  func handleMessage(body: Any, originScheme: String, originHost: String, isMainFrame: Bool = true) {
    guard
      isMainFrame,
      originScheme.lowercased() == expectedScheme.lowercased(),
      originHost.lowercased() == expectedHost.lowercased()
    else {
      return
    }

    guard
      let dict = body as? [String: Any],
      JSONSerialization.isValidJSONObject(dict),
      let serialized = try? JSONSerialization.data(withJSONObject: dict, options: []),
      serialized.count <= Self.maxPayloadBytes,
      let token = dict["token"] as? String,
      token == bridgeToken
    else {
      return
    }

    guard
      let proto = dict["protocol"] as? String,
      let kind = dict["kind"] as? String
    else {
      return
    }

    switch proto {
    case "link":
      handleLinkMessage(kind: kind, dict: dict)
    case "size":
      handleSizeMessage(kind: kind, dict: dict)
    case "restricted":
      onRestrictedFeature?()
    default:
      break
    }
  }

  // MARK: - Protocol Dispatch

  private func handleLinkMessage(kind: String, dict: [String: Any]) {
    guard kind == "open" else { return }
    let requestID = sanitizedRequestID(dict["id"])

    guard
      let rawURL = dict["url"] as? String,
      let validatedURL = parseAllowedExternalURL(rawURL),
      pendingLinkRequest == nil,
      consumeLinkActivation()
    else {
      if let requestID { deliverLinkDecision(id: requestID, opened: false) }
      return
    }

    enqueuePendingLink(url: validatedURL, requestID: requestID)
  }

  private func handleSizeMessage(kind: String, dict: [String: Any]) {
    switch kind {
    case "ready":
      let grant = TileSizeGrant(
        size: sizeNegotiator.currentSize,
        limits: TileSizeResolver.effectiveLimits(sizeNegotiator.limits),
        answeredIDs: [],
        isThrottled: sizeNegotiator.isThrottled
      )
      deliverSizeGrant(grant)
    case "request":
      let requestID = sanitizedRequestID(dict["id"])
      let width = finiteDoubleValue(dict["width"])
      let height = finiteDoubleValue(dict["height"])
      sizeNegotiator.submitRequest(id: requestID, width: width, height: height)
    default:
      break
    }
  }

  private func enqueuePendingLink(url: URL, requestID: String?) {
    let pending = TilePendingLinkRequest(
      id: requestID ?? UUID().uuidString,
      url: url,
      requestID: requestID
    )
    pendingLinkRequest = pending

    linkTimeoutTask?.cancel()
    let timeout = linkTimeoutDuration
    let pendingID = pending.id
    linkTimeoutTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: timeout)
      guard !Task.isCancelled, let self, self.pendingLinkRequest?.id == pendingID else { return }
      self.pendingLinkRequest = nil
      self.linkTimeoutTask = nil
      if let reqID = pending.requestID {
        self.deliverLinkDecision(id: reqID, opened: false)
      }
    }

    onLinkRequest?(pending)
  }
}

// MARK: - Private Helpers

extension TileProtocolBridge {
  fileprivate func parseAllowedExternalURL(_ raw: String) -> URL? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard
      !trimmed.isEmpty,
      trimmed.count <= Self.maxURLLength,
      !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }),
      let components = URLComponents(string: trimmed),
      let scheme = components.scheme?.lowercased(),
      scheme == "http" || scheme == "https",
      let host = components.host, !host.isEmpty,
      let url = components.url,
      TileExternalLinkOpener.isAllowedExternalURL(url)
    else {
      return nil
    }
    return url
  }

  fileprivate func sanitizedRequestID(_ value: Any?) -> String? {
    guard
      let str = value as? String,
      !str.isEmpty,
      str.count <= Self.maxRequestIDLength,
      !str.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F })
    else {
      return nil
    }
    return str
  }

  fileprivate func finiteDoubleValue(_ value: Any?) -> Double? {
    guard let number = value as? NSNumber else { return nil }
    if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
    let doubleValue = number.doubleValue
    return doubleValue.isFinite ? doubleValue : nil
  }

  fileprivate func deliverLinkDecision(id: String, opened: Bool) {
    let script = TileRuntimeScripts.deliverLinkResultScript(id: id, opened: opened, bridgeToken: bridgeToken)
    deliver(script)
  }

  fileprivate func deliverSizeGrant(_ grant: TileSizeGrant) {
    let payload = TileSizeGrantPayload(
      id: grant.answeredIDs.last,
      answeredIDs: grant.answeredIDs,
      width: grant.size.width,
      height: grant.size.height,
      minWidth: grant.limits.minWidth,
      minHeight: grant.limits.minHeight,
      maxWidth: grant.limits.maxWidth,
      maxHeight: grant.limits.maxHeight
    )
    let script = TileRuntimeScripts.deliverSizeGrantScript(payload, bridgeToken: bridgeToken)
    deliver(script)
  }

  fileprivate func deliver(_ script: String) {
    guard !script.isEmpty else { return }
    if let evaluateJS {
      evaluateJS(script)
    } else {
      webView?.evaluateJavaScript(script, completionHandler: nil)
    }
  }
}
