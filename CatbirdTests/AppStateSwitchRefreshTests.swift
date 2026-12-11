import Foundation
@testable import Petrel
import SwiftData
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import Catbird

@Suite("AppState account switch refresh", .serialized)
@MainActor
struct AppStateSwitchRefreshTests {
  @Test("refreshAfterAccountSwitch clears transitioning state and starts post-switch work while chat load is pending")
  func refreshClearsTransitionAndStartsPostSwitchWorkWhileChatLoadIsPending() async throws {
    let harness = try SwitchRefreshHarness()
    defer { harness.tearDown() }

    let did = "did:plc:switchchat\(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: ""))"
    let account = try await harness.makeAccount(did: did)
    let server = account.server
    let state = account.appState

    server.holdListConvos(accountDID: did, unreadCount: 3)
    #expect(server.requests(forPath: "app.bsky.actor.getPreferences").isEmpty)

    await state.refreshAfterAccountSwitch()

    // Transition overlay clears immediately without waiting for chat.bsky.convo.listConvos.
    #expect(!state.isTransitioningAccounts)
    #expect(state.chatUnreadCount == 0)

    // Both runPostSwitchRefreshWork (getPreferences) and the deferred chat refresh (listConvos)
    // start while the chat request is still held open.
    try await waitUntil {
      !server.requests(forPath: "app.bsky.actor.getPreferences").isEmpty
        && !server.requests(forPath: "chat.bsky.convo.listConvos").isEmpty
    }
    #expect(server.pendingListConvosCount == 1)
    #expect(state.chatUnreadCount == 0)

    // Releasing the deferred chat response updates the unread badge once it finishes.
    server.releasePendingListConvos()
    try await waitUntil {
      state.chatUnreadCount == 3
    }
    #expect(state.chatUnreadCount == 3)
  }

  @Test("suspendForAccountSwitch cancels a pending background chat refresh and drains cleanly")
  func suspendCancelsPendingBackgroundChatRefresh() async throws {
    let harness = try SwitchRefreshHarness()
    defer { harness.tearDown() }

    let did = "did:plc:switchcancel\(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: ""))"
    let account = try await harness.makeAccount(did: did)
    let server = account.server
    let state = account.appState

    server.holdListConvos(accountDID: did, unreadCount: 4)

    await state.refreshAfterAccountSwitch()
    #expect(!state.isTransitioningAccounts)

    try await waitUntil {
      server.pendingListConvosCount == 1
    }

    let started = ContinuousClock.now
    try await state.suspendForAccountSwitch()
    let suspendDuration = ContinuousClock.now - started

    #expect(suspendDuration < .seconds(2), "suspendForAccountSwitch waited \(suspendDuration) for pending chat load")
    #expect(state.isAccountSwitchSuspended)
    #expect(server.cancelledListConvosCount >= 1)
    #expect(server.pendingListConvosCount == 0)
    #expect(state.chatUnreadCount == 0)
  }

  private func waitUntil(
    timeout: Duration = .seconds(2),
    condition: @MainActor () -> Bool
  ) async throws {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !condition() {
      guard ContinuousClock.now < deadline else {
        Issue.record("Timed out waiting for expected account-switch refresh state")
        return
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }
}

// MARK: - Test Harness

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
  let server: SwitchRefreshStubServer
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
      configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    )
  }

  func tearDown() {
    for account in accounts {
      account.server.releasePendingListConvos()
      account.appState.cleanup()
      SwitchRefreshStubProtocol.release(account.server)
    }
    accounts = []
  }

  func makeAccount(did: String) async throws -> SwitchRefreshAccount {
    let server = SwitchRefreshStubProtocol.makeServer()
    let client = try await ModerationStateNetworkHook.withProtocol(SwitchRefreshStubProtocol.self) {
      await ATProtoClient(baseURL: server.baseURL)
    }
    container.mainContext.insert(AppSettingsModel(accountDID: did))
    try container.mainContext.save()

    let appState = AppState(
      userDID: did,
      client: client,
      regulatoryChecker: SwitchRefreshNoAgePrompt()
    )
    appState.initializePreferencesManager(with: container.mainContext)
    appState.preferencesManager.updateClient(client)

    let account = SwitchRefreshAccount(did: did, server: server, client: client, appState: appState)
    accounts.append(account)

    await appState.ageAccess.refreshRequirements()
    return account
  }
}

// MARK: - Stub Server & URLProtocol

private final class SwitchRefreshStubServer: @unchecked Sendable {
  struct PendingDelivery: Sendable {
    let id: UUID
    let deliver: @Sendable () -> Void
  }

  private let lock = NSLock()
  private var _requests: [String] = []
  private var _holdListConvos = false
  private var _listConvosAccountDID = "did:plc:switchtest"
  private var _listConvosUnreadCount = 0
  private var _pendingListConvos: [PendingDelivery] = []
  private var _cancelledListConvosCount = 0

  let port: Int

  init(port: Int) {
    self.port = port
  }

  var baseURL: URL { URL(string: "https://127.0.0.1:\(port)")! }

  func holdListConvos(accountDID: String, unreadCount: Int) {
    lock.withLock {
      _holdListConvos = true
      _listConvosAccountDID = accountDID
      _listConvosUnreadCount = unreadCount
    }
  }

  var pendingListConvosCount: Int {
    lock.withLock { _pendingListConvos.count }
  }

  var cancelledListConvosCount: Int {
    lock.withLock { _cancelledListConvosCount }
  }

  func requests(forPath suffix: String) -> [String] {
    lock.withLock { _requests.filter { $0.hasSuffix(suffix) } }
  }

  func releasePendingListConvos() {
    let deliveries = lock.withLock { () -> [PendingDelivery] in
      let current = _pendingListConvos
      _pendingListConvos.removeAll()
      return current
    }
    guard !deliveries.isEmpty else { return }
    DispatchQueue.global().async {
      for delivery in deliveries {
        delivery.deliver()
      }
    }
  }

  fileprivate func recordRequest(path: String) {
    lock.withLock { _requests.append(path) }
  }

  fileprivate func shouldHold(path: String) -> Bool {
    lock.withLock { _holdListConvos && path.hasSuffix("chat.bsky.convo.listConvos") }
  }

  fileprivate func enqueuePendingListConvos(id: UUID, deliver: @escaping @Sendable () -> Void) {
    lock.withLock {
      _pendingListConvos.append(PendingDelivery(id: id, deliver: deliver))
    }
  }

  fileprivate func cancelPendingListConvos(id: UUID) {
    lock.withLock {
      let before = _pendingListConvos.count
      _pendingListConvos.removeAll { $0.id == id }
      if _pendingListConvos.count < before {
        _cancelledListConvosCount += 1
      }
    }
  }

  fileprivate func response(forPath path: String) -> (Int, Data) {
    lock.withLock {
      switch path {
      case "/xrpc/app.bsky.actor.getPreferences":
        let payload: [String: Any] = [
          "preferences": [
            ["$type": "app.bsky.actor.defs#adultContentPref", "enabled": false],
            [
              "$type": "app.bsky.actor.defs#savedFeedsPrefV2",
              "items": [
                ["id": "switchfollowing", "type": "timeline", "value": "following", "pinned": true]
              ]
            ]
          ]
        ]
        return (200, (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8))

      case "/xrpc/chat.bsky.convo.listConvos":
        let payload: [String: Any] = [
          "convos": [
            [
              "id": "convo-switch-test",
              "rev": "rev-1",
              "members": [
                ["did": _listConvosAccountDID, "handle": "switch.test"]
              ],
              "muted": false,
              "status": "accepted",
              "unreadCount": _listConvosUnreadCount
            ]
          ]
        ]
        return (200, (try? JSONSerialization.data(withJSONObject: payload)) ?? Data(#"{"convos":[]}"#.utf8))

      default:
        return (404, Data(#"{"error":"InvalidRequest","message":"stub not found"}"#.utf8))
      }
    }
  }
}

private final class SwitchRefreshStubProtocol: URLProtocol, @unchecked Sendable {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var servers: [Int: SwitchRefreshStubServer] = [:]
  nonisolated(unsafe) private static var nextPort = 45_000

  static func makeServer() -> SwitchRefreshStubServer {
    lock.withLock {
      nextPort += 1
      let server = SwitchRefreshStubServer(port: nextPort)
      servers[nextPort] = server
      return server
    }
  }

  static func release(_ server: SwitchRefreshStubServer) {
    lock.withLock { _ = servers.removeValue(forKey: server.port) }
  }

  override class func canInit(with request: URLRequest) -> Bool {
    ["http", "https"].contains(request.url?.scheme?.lowercased() ?? "")
  }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  private let deliveryLock = NSLock()
  private var isStopped = false
  private var pendingID: UUID?
  private var activeServer: SwitchRefreshStubServer?

  override func startLoading() {
    guard let url = request.url, url.host == "127.0.0.1", let port = url.port,
          let server = Self.lock.withLock({ Self.servers[port] })
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
      return
    }

    server.recordRequest(path: url.path)
    let (status, body) = server.response(forPath: url.path)
    guard let response = HTTPURLResponse(
      url: url,
      statusCode: status,
      httpVersion: nil,
      headerFields: ["Content-Type": "application/json"]
    ) else {
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }

    guard server.shouldHold(path: url.path) else {
      deliver(response: response, body: body)
      return
    }

    let id = UUID()
    deliveryLock.withLock {
      pendingID = id
      activeServer = server
    }
    server.enqueuePendingListConvos(id: id) { [self] in
      let shouldDeliver = deliveryLock.withLock { !isStopped }
      if shouldDeliver {
        deliver(response: response, body: body)
      }
    }
  }

  private func deliver(response: HTTPURLResponse, body: Data) {
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {
    let (id, server) = deliveryLock.withLock { () -> (UUID?, SwitchRefreshStubServer?) in
      isStopped = true
      let currentID = pendingID
      let currentServer = activeServer
      pendingID = nil
      activeServer = nil
      return (currentID, currentServer)
    }
    if let id, let server {
      server.cancelPendingListConvos(id: id)
    }
  }
}
