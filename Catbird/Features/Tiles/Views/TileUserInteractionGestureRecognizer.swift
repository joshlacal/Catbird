import CoreGraphics
import Foundation
import WebKit

#if os(iOS)
  import UIKit.UIGestureRecognizerSubclass
#elseif os(macOS)
  import AppKit
#endif

// MARK: - Tile network isolation

extension WKWebViewConfiguration {
  /// Turns on WebKit's Lockdown Mode, the only public setting that removes WebRTC from
  /// every frame. Document-start scripts cannot: a subframe whose navigation is pending
  /// or cancelled exposes an unscripted window with a working `RTCPeerConnection`.
  ///
  /// Lockdown Mode also removes WebAssembly, WebGL, IndexedDB and Web Audio from tiles.
  /// Only tile web views use this.
  func applyTileIsolation() {
    defaultWebpagePreferences.isLockdownModeEnabled = true
  }
}

// MARK: - TileViewportZoomCalculator

/// Computes viewport/transform scale factors to fit fixed-width desktop tiles inside narrower
/// viewports without shrinking responsive tiles or disturbing 1.0x CSS border/flex layout.
enum TileViewportZoomCalculator {
  static let defaultMinZoom: CGFloat = 0.35
  static let maxTargetViewportWidth = 16_384

  static func targetZoom(
    currentZoom: CGFloat,
    viewportWidth: CGFloat,
    contentWidth: CGFloat,
    minZoom: CGFloat = defaultMinZoom
  ) -> CGFloat? {
    guard
      currentZoom.isFinite, currentZoom > 0, viewportWidth.isFinite, viewportWidth > 2,
      contentWidth.isFinite, contentWidth > 0, minZoom.isFinite, minZoom > 0, minZoom <= 1.0,
      contentWidth > viewportWidth + 1
    else { return nil }
    let rawNext = currentZoom * ((viewportWidth - 2) / contentWidth)
    guard rawNext.isFinite else { return nil }
    let clamped = max(minZoom, min(1.0, rawNext))
    return abs(clamped - currentZoom) > 0.01 ? clamped : nil
  }

  static func clampedTargetViewportWidth(contentWidth: CGFloat, boundsWidth: CGFloat) -> Int? {
    guard contentWidth.isFinite, contentWidth > 0, boundsWidth.isFinite, boundsWidth > 0 else {
      return nil
    }
    let clamped = min(CGFloat(maxTargetViewportWidth), max(ceil(contentWidth), ceil(boundsWidth)))
    return clamped.isFinite && clamped >= 1 ? min(maxTargetViewportWidth, max(1, Int(clamped))) : nil
  }

  static func scalePlan(
    currentZoom: CGFloat,
    boundsWidth: CGFloat,
    viewportWidth: CGFloat,
    contentWidth: CGFloat,
    minZoom: CGFloat = defaultMinZoom
  ) -> (zoom: CGFloat, targetViewportWidth: Int)? {
    guard
      viewportWidth.isFinite, viewportWidth > 2, contentWidth.isFinite,
      contentWidth > viewportWidth + 1, boundsWidth.isFinite, boundsWidth > 2,
      let zoom = targetZoom(
        currentZoom: currentZoom,
        viewportWidth: min(viewportWidth, boundsWidth),
        contentWidth: contentWidth,
        minZoom: minZoom
      ),
      let targetWidth = clampedTargetViewportWidth(
        contentWidth: contentWidth,
        boundsWidth: boundsWidth
      )
    else { return nil }
    return (zoom: zoom, targetViewportWidth: targetWidth)
  }
}

// MARK: - TileNavigationDecision

/// Policy decision for `WKNavigationDelegate.webView(_:decidePolicyFor:decisionHandler:)`.
enum TileNavigationDecision: Equatable {
  case allow
  case cancel
  case openExternalLink(URL)
}

/// Evaluates navigation actions for sandboxed Web Tiles.
/// Cancels all non-main-frame navigations (`about:blank`, `blob:`, `data:`, and same-origin iframes)
/// so untrusted tiles cannot create fresh realms to bypass JavaScript egress lockdown.
enum TileNavigationPolicyEvaluator {
  static func decide(
    url: URL?,
    shouldPerformDownload: Bool,
    isSubframe: Bool,
    isExpectedOrigin: Bool,
    navigationType: WKNavigationType
  ) -> TileNavigationDecision {
    guard let url, !shouldPerformDownload, !isSubframe else {
      return .cancel
    }
    if isExpectedOrigin {
      return .allow
    }
    let scheme = url.scheme?.lowercased() ?? ""
    if navigationType == .linkActivated, scheme == "http" || scheme == "https" {
      return .openExternalLink(url)
    }
    return .cancel
  }
}

#if os(iOS)
  // MARK: - TileUserInteractionGestureRecognizer

  /// Passive gesture recognizer that observes genuine UIKit touch and hardware-key interactions
  /// on a tile's `WKWebView` without delaying, cancelling, or interfering with scrolling or taps.
  final class TileUserInteractionGestureRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var onUserInteraction: (() -> Void)?

    init(onUserInteraction: (() -> Void)? = nil) {
      self.onUserInteraction = onUserInteraction
      super.init(target: nil, action: nil)
      cancelsTouchesInView = false
      delaysTouchesBegan = false
      delaysTouchesEnded = false
      delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
      super.touchesBegan(touches, with: event)
      onUserInteraction?()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
      super.touchesEnded(touches, with: event)
      onUserInteraction?()
      state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
      super.touchesCancelled(touches, with: event)
      state = .failed
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
      super.pressesBegan(presses, with: event)
      onUserInteraction?()
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) {
      super.pressesEnded(presses, with: event)
      onUserInteraction?()
      state = .failed
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) {
      super.pressesCancelled(presses, with: event)
      state = .failed
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      true
    }
  }

  /// `WKWebView` subclass pausing media when detached, tracking native interactions, and reporting width changes.
  final class TileAutoPausingWKWebView: WKWebView, TileBoundsNotifyingWebView {
    var onBoundsWidthChange: ((CGFloat) -> Void)?
    var onUserInteraction: (() -> Void)?
    private var lastReportedBoundsWidth: CGFloat = 0

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
      configuration.applyTileIsolation()
      super.init(frame: frame, configuration: configuration)
      let recognizer = TileUserInteractionGestureRecognizer { [weak self] in
        self?.onUserInteraction?()
      }
      addGestureRecognizer(recognizer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil {
        pauseAllMediaPlayback()
      }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      let width = bounds.width
      if abs(width - lastReportedBoundsWidth) > 1 {
        lastReportedBoundsWidth = width
        onBoundsWidthChange?(width)
      }
    }
  }
#elseif os(macOS)
  final class TileBoundsObservingWKWebView: WKWebView, TileBoundsNotifyingWebView {
    var onBoundsWidthChange: ((CGFloat) -> Void)?
    var onUserInteraction: (() -> Void)?
    private var lastReportedBoundsWidth: CGFloat = 0

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
      configuration.applyTileIsolation()
      super.init(frame: frame, configuration: configuration)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    override func mouseDown(with event: NSEvent) {
      onUserInteraction?()
      super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
      onUserInteraction?()
      super.mouseUp(with: event)
    }

    override func keyDown(with event: NSEvent) {
      onUserInteraction?()
      super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
      onUserInteraction?()
      super.keyUp(with: event)
    }

    override func layout() {
      super.layout()
      let width = bounds.width
      if abs(width - lastReportedBoundsWidth) > 1 {
        lastReportedBoundsWidth = width
        onBoundsWidthChange?(width)
      }
    }
  }
#endif

@MainActor
protocol TileBoundsNotifyingWebView: AnyObject {
  var onBoundsWidthChange: ((CGFloat) -> Void)? { get set }
  var onUserInteraction: (() -> Void)? { get set }
}
