import Foundation

// MARK: - TileSizeGrantPayload

/// Structured payload delivered from the native host to `/.well-known/web-tiles/size.js`.
struct TileSizeGrantPayload: Equatable, Sendable {
  let id: String?
  let answeredIDs: [String]
  let width: Int
  let height: Int
  let minWidth: Int
  let minHeight: Int
  let maxWidth: Int?
  let maxHeight: Int?

  init(
    id: String? = nil, answeredIDs: [String] = [],
    width: Int, height: Int, minWidth: Int, minHeight: Int,
    maxWidth: Int? = nil, maxHeight: Int? = nil
  ) {
    self.id = id; self.answeredIDs = answeredIDs
    self.width = width; self.height = height
    self.minWidth = minWidth; self.minHeight = minHeight
    self.maxWidth = maxWidth; self.maxHeight = maxHeight
  }
}

// MARK: - TileRuntimeScripts

/// JavaScript runtime sources for hardened Web Tile execution contexts,
/// `/.well-known/web-tiles/link.js` (`tp-link`), and `/.well-known/web-tiles/size.js` (`tp-size`).
enum TileRuntimeScripts {
  /// Name of the `WKScriptMessageHandler` registered on the tile's `WKUserContentController`.
  static let bridgeHandlerName = "catbirdTileBridge"

  /// Default timeout for `openLink(url)` waiting on host confirmation (30 seconds per `@dasl/tile-host`).
  static let defaultLinkRequestTimeoutMilliseconds = 30_000

  /// Default timeout for `requestSize(...)` waiting on a host size grant.
  static let defaultSizeRequestTimeoutMilliseconds = 15_000

  /// Shared pure helper embedded into the document-start click interceptor to classify
  /// `<a>`/`<area>` targets per `dasl.ing/tp-link.md`.
  static let extractExternalLinkURLFunctionJS = """
    function extractExternalLinkURL(event) {
      if (!event) { return null; }
      var el = null;
      if (typeof event.composedPath === 'function') {
        var path = event.composedPath();
        for (var i = 0; i < path.length; i++) {
          var node = path[i];
          if (node && node.nodeType === 1 && typeof node.tagName === 'string') {
            var tag = node.tagName.toLowerCase();
            if ((tag === 'a' || tag === 'area') && typeof node.hasAttribute === 'function' && node.hasAttribute('href')) { el = node; break; }
          }
        }
      }
      if (!el && event.target && event.target.nodeType === 1 && typeof event.target.closest === 'function') { el = event.target.closest('a[href], area[href]'); }
      if (!el || el.hasAttribute('download')) { return null; }
      var rawHref = el.getAttribute('href');
      if (!rawHref) { return null; }
      var trimmed = rawHref.trim();
      if (!trimmed || trimmed.charAt(0) === '#') { return null; }
      var resolved;
      try { resolved = new URL(rawHref, document.baseURI); } catch (_) { return null; }
      if (resolved.protocol === 'blob:' || resolved.protocol === 'data:' || resolved.origin === window.location.origin) { return null; }
      return resolved;
    }
    """

  /// Convenience overload resolving `TileFitMode` into `(fitWidth, fitHeight)`.
  static func documentStartHardeningScript(fit: TileFitMode?, bridgeToken: String) -> String {
    let dims = TileSizeResolver.fitDimensions(TileSizing(fit: fit))
    return documentStartHardeningScript(fitWidth: dims.width, fitHeight: dims.height, bridgeToken: bridgeToken)
  }

  /// Generates the document-start `WKUserScript` (`injectionTime: .atDocumentStart`,
  /// `forMainFrameOnly: false`) that hardens WebKit APIs, intercepts external anchor clicks,
  /// installs the internal host bridge channel, and optionally attaches a `ResizeObserver`
  /// for declarative `sizing.fit`.
  static func documentStartHardeningScript(fitWidth: Bool, fitHeight: Bool, bridgeToken: String) -> String {
    let fitW = fitWidth ? "true" : "false"
    let fitH = fitHeight ? "true" : "false"
    let escapedToken = escapedJSString(bridgeToken)
    return """
      (function () {
        'use strict';
        var BRIDGE_TOKEN = '\(escapedToken)';
        var BRIDGE_SYM = Symbol.for(BRIDGE_TOKEN);
        if (globalThis[BRIDGE_SYM]) { return; }
        \(hardeningPrimitivesAndLockdownJS)
        \(restrictedFeatureReportJS)
        \(hardeningActivationAndClicksJS)
        \(hardeningFitAndBridgeBusJS)
        if ((\(fitW) || \(fitH)) && window === window.top) { startFitContent({ width: \(fitW), height: \(fitH) }); }
      })();
      """
  }

  /// Parameterized generator for `/.well-known/web-tiles/link.js` (production uses `30_000` ms).
  static func makeLinkProtocolModuleJS(timeoutMs: Int = defaultLinkRequestTimeoutMilliseconds, bridgeToken: String)
    -> String
  {
    let clampedTimeout = max(1, timeoutMs)
    let escapedToken = escapedJSString(bridgeToken)
    return """
      const BRIDGE = globalThis[Symbol.for('\(escapedToken)')];
      const MAX_URL_LENGTH = 8192, REQUEST_TIMEOUT_MS = \(clampedTimeout), pending = new Map();
      let nextSeq = 0;
      if (BRIDGE && typeof BRIDGE.onLinkResult === 'function') {
        BRIDGE.onLinkResult((msg) => {
          if (!msg || typeof msg.id !== 'string') { return; }
          const entry = pending.get(msg.id);
          if (!entry) { return; }
          pending.delete(msg.id);
          BRIDGE.clearTimeout(entry.timer);
          entry.resolve({ opened: Boolean(msg.opened) });
        });
      }
      export function openLink(url) {
        if (typeof url !== 'string') { return Promise.reject(new TypeError('openLink requires an absolute URL string')); }
        let parsed;
        try { parsed = new URL(url); } catch (_) { return Promise.reject(new TypeError('openLink rejects relative or invalid URLs')); }
        if (parsed.protocol !== 'http:' && parsed.protocol !== 'https:') { return Promise.resolve({ opened: false }); }
        if (parsed.href.length > MAX_URL_LENGTH || !BRIDGE || typeof BRIDGE.post !== 'function') { return Promise.resolve({ opened: false }); }
        const activated = typeof BRIDGE.isUserActivated === 'function' ? Boolean(BRIDGE.isUserActivated()) : false;
        if (!activated) { return Promise.resolve({ opened: false }); }
        const id = 'tp-link-' + (++nextSeq) + '-' + Math.random().toString(36).slice(2, 10);
        return new Promise((resolve) => {
          const timer = BRIDGE.setTimeout(() => { if (pending.delete(id)) { resolve({ opened: false }); } }, REQUEST_TIMEOUT_MS);
          pending.set(id, { resolve, timer });
          if (!BRIDGE.post({ protocol: 'link', kind: 'open', id, url: parsed.href, activated: true })) {
            pending.delete(id);
            BRIDGE.clearTimeout(timer);
            resolve({ opened: false });
          }
        });
      }
      """
  }

  /// Parameterized generator for `/.well-known/web-tiles/size.js`.
  static func makeSizeProtocolModuleJS(timeoutMs: Int = defaultSizeRequestTimeoutMilliseconds, bridgeToken: String)
    -> String
  {
    let clampedTimeout = max(1, timeoutMs)
    let escapedToken = escapedJSString(bridgeToken)
    return """
      const BRIDGE = globalThis[Symbol.for('\(escapedToken)')];
      const REQUEST_TIMEOUT_MS = \(clampedTimeout), handlers = new Set(), pending = [];
      let nextSeq = 0;
      \(sizeProtocolHelpersAndGrantHandlerJS)
      \(sizeProtocolExportsJS)
      """
  }
}

// MARK: - Embedded JS Sections

private extension TileRuntimeScripts {
  static let hardeningPrimitivesAndLockdownJS = """
    var defineProp = Object.defineProperty, ownKeys = Object.keys, freeze = Object.freeze, DOMExceptionCtor = globalThis.DOMException, ResizeObserverCtor = globalThis.ResizeObserver, dateNow = Date.now;
    var nativeSetTimeout = globalThis.setTimeout.bind(globalThis), nativeClearTimeout = globalThis.clearTimeout.bind(globalThis);
    var capturedHandler = (globalThis.webkit && globalThis.webkit.messageHandlers && globalThis.webkit.messageHandlers['\(bridgeHandlerName)']) || null;
    var capturedPostMessage = (capturedHandler && typeof capturedHandler.postMessage === 'function') ? capturedHandler.postMessage.bind(capturedHandler) : null;
    var nativeUserActivationGetter = null;
    try {
      if (typeof UserActivation !== 'undefined' && UserActivation.prototype) {
        var uaDesc = Object.getOwnPropertyDescriptor(UserActivation.prototype, 'isActive');
        if (uaDesc && typeof uaDesc.get === 'function') { nativeUserActivationGetter = uaDesc.get; }
      }
    } catch (_) {}
    function postToHost(payload) {
      try {
        var wire = {};
        if (payload && typeof payload === 'object') {
          var keys = ownKeys(payload);
          for (var k = 0; k < keys.length; k++) { defineProp(wire, keys[k], { value: payload[keys[k]], enumerable: true, writable: true, configurable: true }); }
        }
        defineProp(wire, 'token', { value: BRIDGE_TOKEN, enumerable: true, writable: false, configurable: false });
        if (capturedPostMessage) { capturedPostMessage(wire); return true; }
        var live = globalThis.webkit && globalThis.webkit.messageHandlers && globalThis.webkit.messageHandlers['\(bridgeHandlerName)'];
        if (live && typeof live.postMessage === 'function') { live.postMessage(wire); return true; }
      } catch (_) {}
      return false;
    }
    function lockProperty(target, prop, value) {
      if (!target) { return; }
      try { defineProp(target, prop, { value: value, writable: false, configurable: false, enumerable: false }); }
      catch (_) { try { delete target[prop]; } catch (_) {} }
    }
    var rtcGlobals = ['RTCPeerConnection', 'webkitRTCPeerConnection', 'mozRTCPeerConnection', 'RTCDataChannel', 'RTCSessionDescription', 'RTCIceCandidate', 'RTCIceTransport'];
    for (var i = 0; i < rtcGlobals.length; i++) { lockProperty(globalThis, rtcGlobals[i], undefined); }
    var blockedSendBeacon = function sendBeacon() { return false; };
    try { if (typeof Navigator !== 'undefined' && Navigator.prototype) { lockProperty(Navigator.prototype, 'sendBeacon', blockedSendBeacon); lockProperty(Navigator.prototype, 'mediaDevices', undefined); lockProperty(Navigator.prototype, 'geolocation', undefined); } } catch (_) {}
    try { if (typeof navigator !== 'undefined' && navigator) { lockProperty(navigator, 'sendBeacon', blockedSendBeacon); lockProperty(navigator, 'mediaDevices', undefined); lockProperty(navigator, 'geolocation', undefined); } } catch (_) {}
    try {
      if (typeof XMLHttpRequest !== 'undefined' && XMLHttpRequest.prototype && typeof XMLHttpRequest.prototype.open === 'function') {
        var origXHROpen = XMLHttpRequest.prototype.open;
        var guardedXHROpen = function open(method, url, asyncFlag) {
          if (arguments.length >= 3 && asyncFlag !== undefined && !Boolean(asyncFlag)) {
            throw new DOMExceptionCtor('Synchronous XMLHttpRequest is disabled in Web Tiles', 'InvalidAccessError');
          }
          return origXHROpen.apply(this, arguments);
        };
        defineProp(XMLHttpRequest.prototype, 'open', { value: guardedXHROpen, writable: false, configurable: false });
      }
    } catch (_) {}
    var blockedWindowOpen = function open() { return null; };
    lockProperty(window, 'open', blockedWindowOpen);
    if (globalThis !== window) { lockProperty(globalThis, 'open', blockedWindowOpen); }
    """

  /// Reports, once, that the tile reached for a feature Lockdown Mode removed, so the
  /// host can say why part of the tile may be missing. Where the features exist, this
  /// changes nothing.
  static let restrictedFeatureReportJS = """
    var reportedRestriction = false;
    function reportRestriction() {
      if (reportedRestriction) { return; }
      reportedRestriction = postToHost({ protocol: 'restricted', kind: 'used' });
    }
    ['WebAssembly', 'indexedDB', 'AudioContext'].forEach(function (name) {
      if (typeof globalThis[name] !== 'undefined') { return; }
      try {
        defineProp(globalThis, name, {
          configurable: true, enumerable: false,
          get: function () { reportRestriction(); return undefined; },
          set: function (value) { defineProp(globalThis, name, { value: value, writable: true, configurable: true }); }
        });
      } catch (_) {}
    });
    try {
      var canvasProto = typeof HTMLCanvasElement !== 'undefined' ? HTMLCanvasElement.prototype : null;
      var nativeGetContext = canvasProto && canvasProto.getContext;
      if (nativeGetContext) {
        canvasProto.getContext = function getContext(type) {
          var context = nativeGetContext.apply(this, arguments);
          if (!context && /^(webgl2?|experimental-webgl)$/.test(String(type))) { reportRestriction(); }
          return context;
        };
      }
    } catch (_) {}
    """

  static let hardeningActivationAndClicksJS = """
    var lastTrustedInteractionAt = 0;
    var activationEvents = ['pointerdown', 'pointerup', 'mousedown', 'mouseup', 'click', 'keydown', 'touchend'];
    var recordTrustedInteraction = function (event) { if (event && event.isTrusted === true) { lastTrustedInteractionAt = dateNow(); } };
    for (var j = 0; j < activationEvents.length; j++) { window.addEventListener(activationEvents[j], recordTrustedInteraction, true); }
    function isUserActivated() {
      try {
        if (typeof navigator !== 'undefined' && navigator && navigator.userActivation) {
          var active = nativeUserActivationGetter ? Boolean(nativeUserActivationGetter.call(navigator.userActivation)) : Boolean(navigator.userActivation.isActive);
          if (active) { return true; }
        }
      } catch (_) {}
      return lastTrustedInteractionAt > 0 && (dateNow() - lastTrustedInteractionAt) <= 1500;
    }
    \(extractExternalLinkURLFunctionJS)
    document.addEventListener('click', function (event) {
      if (!event || event.isTrusted !== true || event.defaultPrevented || (typeof event.button === 'number' && event.button !== 0)) { return; }
      var externalURL = extractExternalLinkURL(event);
      if (!externalURL) { return; }
      event.preventDefault();
      if ((externalURL.protocol === 'http:' || externalURL.protocol === 'https:') && externalURL.href.length <= 8192) {
        postToHost({ protocol: 'link', kind: 'open', url: externalURL.href, activated: true });
      }
    }, false);
    """

  static let hardeningFitAndBridgeBusJS = """
    function startFitContent(options) {
      var fitW = Boolean(options && options.width), fitH = Boolean(options && options.height);
      if (!fitW && !fitH) { return function () {}; }
      var cancelled = false, observer = null, lastW = null, lastH = null;
      function measureAndSend() {
        if (cancelled || !document.documentElement) { return; }
        var root = document.documentElement, rect = root.getBoundingClientRect(), bodyRect = document.body ? document.body.getBoundingClientRect() : null;
        var payload = { protocol: 'size', kind: 'request' }, hasDim = false;
        if (fitW) {
          var measuredW = Math.ceil(Math.max(rect.width || 0, bodyRect ? (bodyRect.width || 0) : 0, root.scrollWidth || 0));
          if (measuredW > 0) { payload.width = measuredW; hasDim = true; }
        }
        if (fitH) {
          var baseH = rect.height > 0 ? rect.height : (root.scrollHeight || 0);
          var measuredH = Math.ceil(Math.max(baseH, root.scrollHeight > window.innerHeight ? root.scrollHeight : 0));
          if (measuredH > 0) { payload.height = measuredH; hasDim = true; }
        }
        if (!hasDim || (payload.width === lastW && payload.height === lastH)) { return; }
        lastW = payload.width !== undefined ? payload.width : null;
        lastH = payload.height !== undefined ? payload.height : null;
        postToHost(payload);
      }
      function attachObserver() {
        if (cancelled || !document.documentElement) { return; }
        measureAndSend();
        if (typeof ResizeObserverCtor === 'function') {
          observer = new ResizeObserverCtor(function () { measureAndSend(); });
          observer.observe(document.documentElement);
          if (document.body) { observer.observe(document.body); }
        }
      }
      var onDOMReady = function () { attachObserver(); };
      if (document.readyState === 'loading') { document.addEventListener('DOMContentLoaded', onDOMReady, { once: true }); }
      else { attachObserver(); }
      return function cancelFitContent() {
        cancelled = true;
        document.removeEventListener('DOMContentLoaded', onDOMReady);
        if (observer) { try { observer.disconnect(); } catch (_) {} observer = null; }
      };
    }
    var linkListeners = new Set(), sizeListeners = new Set();
    function deliverFromHost(message) {
      if (!message || typeof message !== 'object') { return; }
      if (message.protocol === 'link' && message.kind === 'result') { linkListeners.forEach(function (fn) { try { fn(message); } catch (_) {} }); }
      else if (message.protocol === 'size' && message.kind === 'grant') { sizeListeners.forEach(function (fn) { try { fn(message); } catch (_) {} }); }
    }
    var bridge = freeze({
      post: postToHost, isUserActivated: isUserActivated, setTimeout: nativeSetTimeout, clearTimeout: nativeClearTimeout, startFitContent: startFitContent,
      onLinkResult: function (fn) { if (typeof fn === 'function') { linkListeners.add(fn); } return function () { linkListeners.delete(fn); }; },
      onSizeGrant: function (fn) { if (typeof fn === 'function') { sizeListeners.add(fn); } return function () { sizeListeners.delete(fn); }; },
      deliverFromHost: deliverFromHost
    });
    defineProp(globalThis, BRIDGE_SYM, { value: bridge, writable: false, configurable: false, enumerable: false });
    """

  static let sizeProtocolHelpersAndGrantHandlerJS = """
    function normalizeLimits(raw) {
      const out = {};
      if (raw && typeof raw === 'object') {
        if (typeof raw.minWidth === 'number') { out.minWidth = raw.minWidth; }
        if (typeof raw.minHeight === 'number') { out.minHeight = raw.minHeight; }
        if (typeof raw.maxWidth === 'number') { out.maxWidth = raw.maxWidth; }
        if (typeof raw.maxHeight === 'number') { out.maxHeight = raw.maxHeight; }
      }
      return out;
    }
    function cloneGrant(msg) { return { width: msg.width, height: msg.height, limits: normalizeLimits(msg.limits) }; }
    if (BRIDGE && typeof BRIDGE.onSizeGrant === 'function') {
      BRIDGE.onSizeGrant((msg) => {
        if (!msg || typeof msg.width !== 'number' || typeof msg.height !== 'number') { return; }
        const answeredIDs = new Set();
        if (typeof msg.id === 'string' && msg.id.length > 0) { answeredIDs.add(msg.id); }
        if (Array.isArray(msg.ids)) {
          for (const candidate of msg.ids) { if (typeof candidate === 'string' && candidate.length > 0) { answeredIDs.add(candidate); } }
        }
        if (answeredIDs.size > 0 && pending.length > 0) {
          let highestMatchedIndex = -1;
          for (let i = 0; i < pending.length; i++) { if (answeredIDs.has(pending[i].id)) { highestMatchedIndex = i; } }
          if (highestMatchedIndex >= 0) {
            for (const entry of pending.splice(0, highestMatchedIndex + 1)) { BRIDGE.clearTimeout(entry.timer); entry.resolve(cloneGrant(msg)); }
          }
        }
        for (const handler of handlers) { try { handler(cloneGrant(msg)); } catch (_) {} }
      });
    }
    """

  static let sizeProtocolExportsJS = """
    export function requestSize(desired = {}) {
      if (!BRIDGE || typeof BRIDGE.post !== 'function') { return Promise.reject(new Error('Size protocol bridge unavailable')); }
      const id = 'tp-size-' + (++nextSeq) + '-' + Math.random().toString(36).slice(2, 10);
      const payload = { protocol: 'size', kind: 'request', id };
      if (desired && typeof desired === 'object') {
        if (typeof desired.width === 'number' && Number.isFinite(desired.width)) { payload.width = desired.width; }
        if (typeof desired.height === 'number' && Number.isFinite(desired.height)) { payload.height = desired.height; }
      }
      return new Promise((resolve, reject) => {
        const entry = { id, resolve, reject, timer: null };
        entry.timer = BRIDGE.setTimeout(() => {
          const idx = pending.indexOf(entry);
          if (idx >= 0) { pending.splice(idx, 1); }
          reject(new Error('Size request timed out'));
        }, REQUEST_TIMEOUT_MS);
        pending.push(entry);
        if (!BRIDGE.post(payload)) {
          const idx = pending.indexOf(entry);
          if (idx >= 0) { pending.splice(idx, 1); }
          BRIDGE.clearTimeout(entry.timer);
          reject(new Error('Size protocol bridge unavailable'));
        }
      });
    }
    export function addSizeHandler(handler) { if (typeof handler === 'function') { handlers.add(handler); } }
    export function removeSizeHandler(handler) { handlers.delete(handler); }
    export function listen() { if (BRIDGE && typeof BRIDGE.post === 'function') { BRIDGE.post({ protocol: 'size', kind: 'ready' }); } }
    export function fitContent(options) {
      if (!BRIDGE || typeof BRIDGE.startFitContent !== 'function') { return () => {}; }
      const resolved = (options === undefined || options === null) ? { width: false, height: true } : { width: Boolean(options.width), height: Boolean(options.height) };
      return BRIDGE.startFitContent(resolved);
    }
    """
}

// MARK: - Host-to-Tile Delivery Scripts

extension TileRuntimeScripts {
  /// Generates a safe JS evaluation snippet delivering a `tp-link` decision back into the tile.
  static func deliverLinkResultScript(id: String, opened: Bool, bridgeToken: String) -> String {
    let payload: [String: Any] = ["protocol": "link", "kind": "result", "id": id, "opened": opened]
    return makeDeliverFromHostScript(payload: payload, bridgeToken: bridgeToken)
  }

  /// Generates a safe JS evaluation snippet delivering a `tp-size` grant back into the tile.
  static func deliverSizeGrantScript(_ grant: TileSizeGrantPayload, bridgeToken: String) -> String {
    var limits: [String: Any] = ["minWidth": grant.minWidth, "minHeight": grant.minHeight]
    if let maxWidth = grant.maxWidth { limits["maxWidth"] = maxWidth }
    if let maxHeight = grant.maxHeight { limits["maxHeight"] = maxHeight }
    var payload: [String: Any] = ["protocol": "size", "kind": "grant", "width": grant.width, "height": grant.height, "limits": limits]
    if let id = grant.id { payload["id"] = id }
    if !grant.answeredIDs.isEmpty { payload["ids"] = grant.answeredIDs }
    return makeDeliverFromHostScript(payload: payload, bridgeToken: bridgeToken)
  }

  private static func escapedJSString(_ value: String) -> String {
    value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
      .replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\r")
      .replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
  }

  private static func makeDeliverFromHostScript(payload: [String: Any], bridgeToken: String) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: payload, options: []),
      let rawJSON = String(data: data, encoding: .utf8)
    else { return "" }
    let safeJSON = rawJSON.replacingOccurrences(of: "\u{2028}", with: "\\u2028")
      .replacingOccurrences(of: "\u{2029}", with: "\\u2029").replacingOccurrences(of: "</", with: "<\\/")
    let escapedToken = escapedJSString(bridgeToken)
    return "(function(){var b=globalThis[Symbol.for('\(escapedToken)')];"
      + "if(b&&typeof b.deliverFromHost==='function'){b.deliverFromHost(\(safeJSON));}})();"
  }
}
