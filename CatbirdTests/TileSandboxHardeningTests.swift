import Foundation
import Testing
import WebKit

@testable import Catbird

@Suite("TileSandboxHardeningTests", .serialized)
@MainActor
struct TileSandboxHardeningTests {
  private static let testScheme = "wt-a1b2c3d4e5f60718"

  private static func linkPayload(
    id: String,
    url: String,
    token: String? = nil,
    activated: Bool? = nil
  ) -> [String: Any] {
    var payload: [String: Any] = ["protocol": "link", "kind": "open", "id": id, "url": url]
    if let token { payload["token"] = token }
    if let activated { payload["activated"] = activated }
    return payload
  }

  @Test("Navigation policy cancels all subframe loads including about:blank, blob:, data:, and same-origin")
  func navigationPolicyCancelsAllSubframeLoads() throws {
    let blockedSubframeURLs = [
      try #require(URL(string: "about:blank")),
      try #require(URL(string: "blob:\(Self.testScheme)://tile/frame")),
      try #require(URL(string: "data:text/html,<script>new%20RTCPeerConnection()</script>")),
      try #require(URL(string: "\(Self.testScheme)://tile/subframe.html")),
      try #require(URL(string: "https://example.com/"))
    ]

    for url in blockedSubframeURLs {
      let decision = TileNavigationPolicyEvaluator.decide(
        url: url,
        shouldPerformDownload: false,
        isSubframe: true,
        isExpectedOrigin: url.scheme == Self.testScheme,
        navigationType: .other
      )
      #expect(decision == .cancel)
    }

    let mainOriginURL = try #require(URL(string: "\(Self.testScheme)://tile/"))
    let mainDecision = TileNavigationPolicyEvaluator.decide(
      url: mainOriginURL,
      shouldPerformDownload: false,
      isSubframe: false,
      isExpectedOrigin: true,
      navigationType: .other
    )
    #expect(mainDecision == .allow)

    let externalURL = try #require(URL(string: "https://example.com/article"))
    let linkDecision = TileNavigationPolicyEvaluator.decide(
      url: externalURL,
      shouldPerformDownload: false,
      isSubframe: false,
      isExpectedOrigin: false,
      navigationType: .linkActivated
    )
    #expect(linkDecision == .openExternalLink(externalURL))
  }

  @Test("CSP blocks frames and workers and omits ineffective webrtc directive")
  func cspBlocksFramesAndWorkers() {
    let csp = TileSecurityPolicy.contentSecurityPolicy
    #expect(csp.contains("frame-src 'none'"))
    #expect(csp.contains("worker-src 'none'"))
    #expect(!csp.contains("frame-src 'self'"))
    #expect(!csp.contains("worker-src 'self'"))
    #expect(!csp.contains("webrtc 'block'"))
  }

  @Test("Bridge drops non-main-frame messages and messages missing or forging the per-run token")
  func bridgeDropsSubframeAndUnauthenticatedMessages() {
    var evaluatedScripts: [String] = []
    var promptedLinks: [TilePendingLinkRequest] = []
    let bridge = TileProtocolBridge(
      expectedScheme: Self.testScheme,
      evaluateJS: { evaluatedScripts.append($0) }
    )
    bridge.onLinkRequest = { promptedLinks.append($0) }
    bridge.recordNativeUserInteraction()

    let validBody = Self.linkPayload(
      id: "subframe-1", url: "https://example.com/", token: bridge.bridgeToken, activated: true
    )
    bridge.handleMessage(body: validBody, originScheme: Self.testScheme, originHost: "tile", isMainFrame: false)

    let missingTokenBody = Self.linkPayload(id: "no-token", url: "https://example.com/", activated: true)
    bridge.handleMessage(body: missingTokenBody, originScheme: Self.testScheme, originHost: "tile")

    let wrongTokenBody = Self.linkPayload(
      id: "wrong-token", url: "https://example.com/", token: "0000000000000000", activated: true
    )
    bridge.handleMessage(body: wrongTokenBody, originScheme: Self.testScheme, originHost: "tile")

    #expect(promptedLinks.isEmpty)
    #expect(evaluatedScripts.isEmpty)
  }

  @Test("Forged tp-link with activated: true without recent native gesture returns opened=false with no alert")
  func forgedLinkWithoutNativeGestureIsRejected() {
    var clock = Date(timeIntervalSince1970: 1_700_000_000)
    var evaluatedScripts: [String] = []
    var promptedLinks: [TilePendingLinkRequest] = []

    let gate = TileLinkActivationGate(gestureWindow: 1.5, cancelCooldown: 3.0, now: { clock })
    let bridge = TileProtocolBridge(
      expectedScheme: Self.testScheme,
      linkActivationGate: gate,
      evaluateJS: { evaluatedScripts.append($0) }
    )
    bridge.onLinkRequest = { promptedLinks.append($0) }

    // 1. No native gesture -> rejected even with JS activated: true.
    let token = bridge.bridgeToken
    let forged = Self.linkPayload(id: "forged-1", url: "https://example.com/a", token: token, activated: true)
    bridge.handleMessage(body: forged, originScheme: Self.testScheme, originHost: "tile")
    #expect(promptedLinks.isEmpty)
    #expect(evaluatedScripts.last?.contains("\"opened\":false") == true)

    // 2. Stale native gesture (> 1.5s old) -> rejected.
    bridge.recordNativeUserInteraction()
    clock = clock.addingTimeInterval(1.6)
    let stale = Self.linkPayload(id: "stale-1", url: "https://example.com/b", token: token, activated: true)
    bridge.handleMessage(body: stale, originScheme: Self.testScheme, originHost: "tile")
    #expect(promptedLinks.isEmpty)
    #expect(evaluatedScripts.last?.contains("\"opened\":false") == true)

    // 3. Fresh native gesture authorizes one prompt; reusing it without a second tap fails.
    bridge.recordNativeUserInteraction()
    clock = clock.addingTimeInterval(0.2)
    let valid = Self.linkPayload(id: "valid-1", url: "https://example.com/c", token: token, activated: false)
    bridge.handleMessage(body: valid, originScheme: Self.testScheme, originHost: "tile")
    #expect(promptedLinks.count == 1)
    bridge.resolveLinkRequest(requestID: "valid-1", opened: true)

    clock = clock.addingTimeInterval(0.1)
    let reused = Self.linkPayload(id: "reused-1", url: "https://example.com/d", token: token, activated: true)
    bridge.handleMessage(body: reused, originScheme: Self.testScheme, originHost: "tile")
    #expect(promptedLinks.count == 1)
    #expect(evaluatedScripts.last?.contains("\"id\":\"reused-1\"") == true)
    #expect(evaluatedScripts.last?.contains("\"opened\":false") == true)
  }

  @Test("Cancelling a link alert enforces a cooldown until expiry plus a new native gesture")
  func postCancelCooldownRequiresExpiryAndNewGesture() throws {
    var clock = Date(timeIntervalSince1970: 1_700_000_000)
    var evaluatedScripts: [String] = []
    var promptedLinks: [TilePendingLinkRequest] = []

    let gate = TileLinkActivationGate(gestureWindow: 1.5, cancelCooldown: 3.0, now: { clock })
    let bridge = TileProtocolBridge(
      expectedScheme: Self.testScheme,
      linkActivationGate: gate,
      evaluateJS: { evaluatedScripts.append($0) }
    )
    bridge.onLinkRequest = { promptedLinks.append($0) }

    bridge.recordNativeUserInteraction()
    let first = Self.linkPayload(id: "first", url: "https://example.com/1", token: bridge.bridgeToken)
    bridge.handleMessage(body: first, originScheme: Self.testScheme, originHost: "tile")
    let firstPrompt = try #require(promptedLinks.first)
    bridge.resolvePendingLink(firstPrompt, opened: false)

    // Follow-up during cooldown (even with a new gesture) is rejected.
    clock = clock.addingTimeInterval(1.0)
    bridge.recordNativeUserInteraction()
    let during = Self.linkPayload(id: "during", url: "https://example.com/2", token: bridge.bridgeToken)
    bridge.handleMessage(body: during, originScheme: Self.testScheme, originHost: "tile")
    #expect(promptedLinks.count == 1)
    #expect(evaluatedScripts.last?.contains("\"opened\":false") == true)

    // Gesture recorded during cooldown cannot unlock a prompt after cooldown expires.
    clock = clock.addingTimeInterval(2.1)
    let preExpiry = Self.linkPayload(id: "pre-expiry", url: "https://example.com/3", token: bridge.bridgeToken)
    bridge.handleMessage(body: preExpiry, originScheme: Self.testScheme, originHost: "tile")
    #expect(promptedLinks.count == 1)
    #expect(evaluatedScripts.last?.contains("\"opened\":false") == true)

    // New gesture after cooldown expires succeeds.
    bridge.recordNativeUserInteraction()
    let after = Self.linkPayload(id: "after", url: "https://example.com/4", token: bridge.bridgeToken)
    bridge.handleMessage(body: after, originScheme: Self.testScheme, originHost: "tile")
    #expect(promptedLinks.count == 2)
  }

  @Test("Per-tile sliding-window rate limit caps rapid link prompts")
  func slidingWindowRateLimitCapsPrompts() {
    var clock = Date(timeIntervalSince1970: 1_700_000_000)
    var evaluatedScripts: [String] = []
    var promptedLinks: [TilePendingLinkRequest] = []

    let gate = TileLinkActivationGate(
      gestureWindow: 1.5,
      cancelCooldown: 3.0,
      rateLimitWindow: 30.0,
      maxPromptsPerWindow: 2,
      now: { clock }
    )
    let bridge = TileProtocolBridge(
      expectedScheme: Self.testScheme,
      linkActivationGate: gate,
      evaluateJS: { evaluatedScripts.append($0) }
    )
    bridge.onLinkRequest = { promptedLinks.append($0) }

    for index in 1...2 {
      bridge.recordNativeUserInteraction()
      let req = Self.linkPayload(id: "ok-\(index)", url: "https://example.com/\(index)", token: bridge.bridgeToken)
      bridge.handleMessage(body: req, originScheme: Self.testScheme, originHost: "tile")
      bridge.resolveLinkRequest(requestID: "ok-\(index)", opened: true)
      clock = clock.addingTimeInterval(1.0)
    }
    #expect(promptedLinks.count == 2)

    bridge.recordNativeUserInteraction()
    let capped = Self.linkPayload(id: "capped", url: "https://example.com/3", token: bridge.bridgeToken)
    bridge.handleMessage(body: capped, originScheme: Self.testScheme, originHost: "tile")
    #expect(promptedLinks.count == 2)
    #expect(evaluatedScripts.last?.contains("\"id\":\"capped\"") == true)
    #expect(evaluatedScripts.last?.contains("\"opened\":false") == true)

    clock = clock.addingTimeInterval(31.0)
    bridge.recordNativeUserInteraction()
    let recovered = Self.linkPayload(id: "recovered", url: "https://example.com/4", token: bridge.bridgeToken)
    bridge.handleMessage(body: recovered, originScheme: Self.testScheme, originHost: "tile")
    #expect(promptedLinks.count == 3)
  }

  @Test("Per-run bridge tokens are unique and legacy global symbol key is absent from runtime scripts")
  func bridgeTokenIsPerRunAndLegacySymbolRemoved() {
    let tokenA = TileSchemeGenerator.makeBridgeToken()
    let tokenB = TileSchemeGenerator.makeBridgeToken()
    #expect(tokenA.count == 64)
    #expect(tokenB.count == 64)
    #expect(tokenA != tokenB)

    let scripts = [
      TileRuntimeScripts.documentStartHardeningScript(fit: nil, bridgeToken: tokenA),
      TileRuntimeScripts.makeLinkProtocolModuleJS(bridgeToken: tokenA),
      TileRuntimeScripts.makeSizeProtocolModuleJS(bridgeToken: tokenA),
      TileRuntimeScripts.deliverLinkResultScript(id: "id-1", opened: true, bridgeToken: tokenA),
      TileRuntimeScripts.deliverSizeGrantScript(
        TileSizeGrantPayload(width: 320, height: 300, minWidth: 48, minHeight: 48),
        bridgeToken: tokenA
      )
    ]

    for script in scripts {
      #expect(!script.contains("blue.catbird.webtiles.bridge.v1"))
      #expect(script.contains(tokenA))
    }
  }

  @Test("VoiceOver and Switch Control open links without a touch, still rate limited")
  func assistiveActivationWaivesGestureButNotRateLimit() {
    var prompted: [TilePendingLinkRequest] = []
    var assistive = false
    let clock = Date(timeIntervalSince1970: 1_000_000)
    let bridge = TileProtocolBridge(
      expectedScheme: Self.testScheme,
      linkActivationGate: TileLinkActivationGate(maxPromptsPerWindow: 2, now: { clock }),
      activatesWithoutTouch: { assistive },
      evaluateJS: { _ in }
    )
    bridge.onLinkRequest = { prompted.append($0) }

    func open(_ id: String) {
      let body = Self.linkPayload(id: id, url: "https://example.com/\(id)", token: bridge.bridgeToken)
      bridge.handleMessage(body: body, originScheme: Self.testScheme, originHost: "tile")
      bridge.resolveLinkRequest(requestID: id, opened: true)
    }

    open("no-touch")
    #expect(prompted.isEmpty)

    assistive = true
    open("first")
    open("second")
    open("over-limit")
    #expect(prompted.count == 2)
  }
}
