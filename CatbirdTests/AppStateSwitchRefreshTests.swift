import Foundation
@testable import Petrel
import SwiftData
import Testing
#if canImport(UIKit)
import UIKit
#endif

@testable import Catbird

/// Verifies that `AppState.refreshAfterAccountSwitch()` moves chat conversation loading off the
/// account-switch critical path so `isTransitioningAccounts` clears and `runPostSwitchRefreshWork()`
/// begins without waiting for `chat.bsky.convo.listConvos`, while suspension cancels and drains the
/// background chat refresh cleanly.
@Suite("AppState switch refresh sequencing", .serialized)
@MainActor
struct AppStateSwitchRefreshTests {
  @Test("refreshAfterAccountSwitch clears transition state and starts post-switch work while chat load is pending")
  func refreshAfterAccountSwitchDoesNotBlockOnChatLoad() async throws {
    let harness = try SwitchRefreshHarness()
    defer { harness.tearDown() }

    let did = SwitchRefreshHarness.uniqueDID("switchchat")
    let account = try await harness.makeAccount(did: did)
    let server = account.server
    let state = account.appState

    try server.setListConvosPayload(userDID: did, unreadCount: 2)
    server.setHoldListConvos(true)

    await state.refreshAfterAccountSwitch()

    // Transition overlay must already be cleared even while chat.bsky.convo.listConvos is held.
    #expect(!state.isTransitioningAccounts)
    #expect(state.chatUnreadCount == 0)

    // Both runPostSwitchRefreshWork (getPreferences) and the deferred chat load (listConvos)
    // should start concurrently in the background while listConvos is still pending.
    for _ in 0..<200 where server.requestCount(suffix: "app.bsky.actor.getPreferences") == 0
      || server.requestCount(suffix: "chat.bsky.convo.listConvos") == 0
    {
      try await Task.sleep(for: .milliseconds(10))
    }

    #expect(server.requestCount(suffix: "app.bsky.actor.getPreferences") >= 1)
    #expect(server.requestCount(suffix: "chat.bsky.convo.listConvos") == 1)
    #expect(!state.isTransitioningAccounts)
    #expect(state.chatUnreadCount == 0)

    // Releasing the chat response completes the background task and updates the unread badge.
    server.releaseListConvos()

    for _ in 0..<200 where state.chatUnreadCount != 2 {
      try await Task.sleep(for: .milliseconds(10))
    }

    #expect(state.chatUnreadCount == 2)
  }

  @Test("suspendForAccountSwitch cancels an in-flight background chat refresh and discards unread updates")
  func suspendForAccountSwitchCancelsPendingChatRefresh() async throws {
    let harness = try SwitchRefreshHarness()
    defer { harness.tearDown() }

    let did = SwitchRefreshHarness.uniqueDID("switchcancel")
    let account = try await harness.makeAccount(did: did)
    let server = account.server
    let state = account.appState

    try server.setListConvosPayload(userDID: did, unreadCount: 3)
    server.setHoldListConvos(true)

    await state.refreshAfterAccountSwitch()
    #expect(!state.isTransitioningAccounts)

    // Wait for the deferred chat load to reach the stub server and stay pending.
    for _ in 0..<200 where server.requestCount(suffix: "chat.bsky.convo.listConvos") == 0 {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(server.requestCount(suffix: "chat.bsky.convo.listConvos") == 1)

    // Suspending the account must cancel the background chat task so drain finishes well under
    // AccountServiceWork's 2-second drain timeout.
    let started = ContinuousClock.now
    try await state.suspendForAccountSwitch()
    let elapsed = ContinuousClock.now - started

    #expect(state.isAccountSwitchSuspended)
    #expect(elapsed < .seconds(2), "suspendForAccountSwitch waited \(elapsed) for held listConvos")
    #expect(server.cancelledListConvosCount >= 1)

    // Releasing any late server work must not mutate the suspended account's unread badge.
    server.releaseListConvos()
    try await Task.sleep(for: .milliseconds(50))
    #expect(state.chatUnreadCount == 0)
  }
}

// MARK: - Test Harness

private struct SwitchRefreshListConvosPayload: Encodable {
  let convos: [ChatBskyConvoDefs.ConvoView]
}

private struct SwitchRefreshNoAgePrompt: AgeRegulatoryChecking {
  func preflight() async -> PlatformAgeSignal {
    PlatformAgeSignal(requirement: .none, ageBand: nil, significantChangeConsentRequired: false)
  }

  #if canImport(UIKit)
  @MainActor
  func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
  #endif
}

@MainActor
private struct SwitchRefreshAccount {
  let did: String
  let server: SwitchRefreshServer
  let client: ATProtoClient
  let appState: AppState
}

@MainActor
private final class SwitchRefreshHarness {
  let container: ModelContainer
  private var accounts: [SwitchRefreshAccount] = []

  init() throws {
    container = try ModelContainer(
      for: AppSettingsModel.self, Preferences.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
    TestSettingsStores.retain(container)
  }

  static func uniqueDID(_ name: String) -> String {
    "did:plc:\(name)\(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: ""))"
  }

  func tearDown() {
    for account in accounts {
      account.server.releaseListConvos()
      account.appState.cleanup()
      SwitchRefreshProtocol.release(account.server)
    }
    accounts = []
  }

  func makeAccount(did: String) async throws -> SwitchRefreshAccount {
    let server = SwitchRefreshProtocol.makeServer()
    let client = try await ModerationStateNetworkHook.withProtocol(SwitchRefreshProtocol.self) {
      await ATProtoClient(baseURL: server.baseURL)
    }
    container.mainContext.insert(AppSettingsModel(accountDID: did))
    try container.mainContext.save()
    let appState = AppState(userDID: did, client: client, regulatoryChecker: SwitchRefreshNoAgePrompt())
    appState.initializePreferencesManager(with: container.mainContext)
    appState.preferencesManager.updateClient(client)
    let account = SwitchRefreshAccount(did: did, server: server, client: client, appState: appState)
    accounts.append(account)
    await appState.ageAccess.refreshRequirements()
    return account
  }
}

private final class SwitchRefreshServer: @unchecked Sendable {
  private let lock = NSLock()
  private var _requestPaths: [String] = []
  private var _holdListConvos = false
  private var _pendingListConvosDeliveries: [@Sendable () -> Void] = []
  private var _cancelledListConvosCount = 0
  private var _listConvosBody = Data(#"{"convos":[]}"#.utf8)

  let port: Int

  init(port: Int) {
    self.port = port
  }

  var baseURL: URL { URL(string: "https://127.0.0.1:\(port)")! }

  var cancelledListConvosCount: Int {
    lock.withLock { _cancelledListConvosCount }
  }

  func requestCount(suffix: String) -> Int {
    lock.withLock { _requestPaths.filter { $0.hasSuffix(suffix) }.count }
  }

  func setHoldListConvos(_ hold: Bool) {
    lock.withLock { _holdListConvos = hold }
  }

  func setListConvosPayload(userDID: String, unreadCount: Int) throws {
    let me = try ChatBskyActorDefs.ProfileViewBasic(
      did: DID(didString: userDID),
      handle: Handle(handleString: "me.switch.test"),
      displayName: "Me",
      avatar: nil, associated: nil, viewer: nil, labels: nil, createdAt: nil,
      chatDisabled: nil, verification: nil, kind: nil)
    let peer = try ChatBskyActorDefs.ProfileViewBasic(
      did: DID(didString: "did:plc:switchpeer1234567890"),
      handle: Handle(handleString: "peer.switch.test"),
      displayName: "Peer",
      avatar: nil, associated: nil, viewer: nil, labels: nil, createdAt: nil,
      chatDisabled: nil, verification: nil, kind: nil)
    let convo = ChatBskyConvoDefs.ConvoView(
      id: "switch-convo-1",
      rev: "rev-1",
      members: [me, peer],
      lastMessage: nil,
      lastReaction: nil,
      muted: false,
      status: .accepted,
      unreadCount: unreadCount,
      kind: nil)
    let encoded = try JSONEncoder().encode(SwitchRefreshListConvosPayload(convos: [convo]))
    lock.withLock { _listConvosBody = encoded }
  }

  func releaseListConvos() {
    let deliveries = lock.withLock { () -> [@Sendable () -> Void] in
      _holdListConvos = false
      let pending = _pendingListConvosDeliveries
      _pendingListConvosDeliveries.removeAll()
      return pending
    }
    for deliver in deliveries {
      DispatchQueue.global().async(execute: deliver)
    }
  }

  fileprivate func recordListConvosCancellation() {
    lock.withLock { _cancelledListConvosCount += 1 }
  }

  fileprivate func respond(path: String) -> (status: Int, body: Data, hold: Bool) {
    lock.withLock {
      _requestPaths.append(path)
      switch path {
      case "/xrpc/app.bsky.actor.getPreferences":
        return (200, Self.preferencesBody, false)
      case "/xrpc/chat.bsky.convo.listConvos":
        return (200, _listConvosBody, _holdListConvos)
      default:
        return (404, Self.errorBody, false)
      }
    }
  }

  fileprivate func enqueueListConvosDelivery(_ delivery: @escaping @Sendable () -> Void) -> Bool {
    lock.withLock {
      guard _holdListConvos else { return false }
      _pendingListConvosDeliveries.append(delivery)
      return true
    }
  }

  private static let preferencesBody: Data = {
    let payload: [String: Any] = [
      "preferences": [
        ["$type": "app.bsky.actor.defs#adultContentPref", "enabled": false],
        [
          "$type": "app.bsky.actor.defs#savedFeedsPrefV2",
          "items": [["id": "switchfollowing", "type": "timeline", "value": "following", "pinned": true]],
        ],
      ]
    ]
    return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data(#"{"preferences":[]}"#.utf8)
  }()

  private static let errorBody = Data(#"{"error":"InvalidRequest","message":"not stubbed"}"#.utf8)
}

private final class SwitchRefreshProtocol: URLProtocol, @unchecked Sendable {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var servers: [Int: SwitchRefreshServer] = [:]
  nonisolated(unsafe) private static var nextPort = 42_000

  static func makeServer() -> SwitchRefreshServer {
    lock.withLock {
      nextPort += 1
      let server = SwitchRefreshServer(port: nextPort)
      servers[nextPort] = server
      return server
    }
  }

  static func release(_ server: SwitchRefreshServer) {
    lock.withLock { _ = servers.removeValue(forKey: server.port) }
  }

  override class func canInit(with request: URLRequest) -> Bool {
    ["http", "https"].contains(request.url?.scheme?.lowercased() ?? "")
  }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  private let deliveryLock = NSLock()
  private var isStopped = false
  private var isPendingListConvos = false
  private var pendingServer: SwitchRefreshServer?

  override func startLoading() {
    guard let url = request.url, url.host == "127.0.0.1", let port = url.port,
      let server = Self.lock.withLock({ Self.servers[port] })
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
      return
    }

    let (status, body, hold) = server.respond(path: url.path)
    guard let response = HTTPURLResponse(
      url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }

    guard hold else {
      deliver(response: response, body: body)
      return
    }

    deliveryLock.withLock {
      isPendingListConvos = true
      pendingServer = server
    }

    let deliverNow: @Sendable () -> Void = { [self] in
      let shouldDeliver = deliveryLock.withLock { () -> Bool in
        isPendingListConvos = false
        pendingServer = nil
        return !isStopped
      }
      if shouldDeliver {
        deliver(response: response, body: body)
      }
    }

    if !server.enqueueListConvosDelivery(deliverNow) {
      deliverNow()
    }
  }

  private func deliver(response: HTTPURLResponse, body: Data) {
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {
    let serverToNotify = deliveryLock.withLock { () -> SwitchRefreshServer? in
      let server = (!isStopped && isPendingListConvos) ? pendingServer : nil
      isStopped = true
      isPendingListConvos = false
      pendingServer = nil
      return server
    }
    serverToNotify?.recordListConvosCancellation()
  }
}
