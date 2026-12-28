import CoreFoundation
import Foundation
import SwiftData

@testable import Catbird
@testable import Petrel

#if canImport(UIKit)
  import UIKit
#endif

struct SwitchRefreshListConvosPayload: Encodable {
  let convos: [ChatBskyConvoDefs.ConvoView]
}

struct SwitchRefreshNoAgePrompt: AgeRegulatoryChecking {
  func preflight() async -> PlatformAgeSignal {
    PlatformAgeSignal(requirement: .none, ageBand: nil, significantChangeConsentRequired: false)
  }

  #if canImport(UIKit)
    @MainActor
    func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
  #endif
}

@MainActor
struct SwitchRefreshAccount {
  let did: String
  let server: SwitchRefreshServer
  let client: ATProtoClient
  let appState: AppState
}

@MainActor
final class SwitchRefreshHarness {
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
      account.server.releaseAllHeldRequests()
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

struct SwitchRefreshResponse {
  let status: Int
  let body: Data
  let hold: Bool
}

final class SwitchRefreshServer: @unchecked Sendable {
  fileprivate enum EnqueueOutcome {
    case held
    case notHeld
    case cancelled
  }

  private let lock = NSLock()
  private var requestPaths: [String] = []
  private var heldPaths: Set<String> = []
  private var pendingDeliveries: [String: [(id: UUID, deliver: @Sendable () -> Void)]] = [:]
  private var cancelledDeliveryIDs: Set<UUID> = []
  private var holdSignals: [String: AsyncStream<Void>.Continuation] = [:]
  private var activityListBody = Data(#"{"subscriptions":[]}"#.utf8)
  private var activityPutBody: Data?
  private var cancelledCounts: [String: Int] = [:]
  private var failGetPreferences = false
  private var listConvosBody = Data(#"{"convos":[]}"#.utf8)

  let port: Int

  init(port: Int) {
    self.port = port
  }

  var baseURL: URL { URL(string: "https://127.0.0.1:\(port)")! }

  var cancelledListConvosCount: Int {
    cancelledCount(for: "/xrpc/chat.bsky.convo.listConvos")
  }

  func cancelledCount(for path: String) -> Int {
    lock.withLock { cancelledCounts[path, default: 0] }
  }

  func requestCount(suffix: String) -> Int {
    lock.withLock { requestPaths.filter { $0.hasSuffix(suffix) }.count }
  }

  func setHoldListConvos(_ hold: Bool) {
    setHold(hold, for: "/xrpc/chat.bsky.convo.listConvos")
  }

  func setHoldGetPreferences(_ hold: Bool) {
    setHold(hold, for: "/xrpc/app.bsky.actor.getPreferences")
  }

  func setHoldListActivitySubscriptions(_ hold: Bool) {
    setHold(hold, for: "/xrpc/app.bsky.notification.listActivitySubscriptions")
  }

  func setFailGetPreferences(_ fail: Bool) {
    lock.withLock { failGetPreferences = fail }
  }

  func setActivityResponses(list: Data, put: Data? = nil) {
    lock.withLock {
      activityListBody = list
      activityPutBody = put
    }
  }

  func holdNextRequest(for path: String) -> AsyncStream<Void> {
    let (stream, signal) = AsyncStream<Void>.makeStream()
    setHold(true, for: path, signal: signal)
    return stream
  }

  func setHold(_ hold: Bool, for path: String, signal: AsyncStream<Void>.Continuation? = nil) {
    let previousSignal = lock.withLock { () -> AsyncStream<Void>.Continuation? in
      let previous = holdSignals.removeValue(forKey: path)
      holdSignals[path] = signal
      if hold {
        heldPaths.insert(path)
      } else {
        heldPaths.remove(path)
      }
      return previous
    }
    previousSignal?.finish()
  }

  func setListConvosPayload(userDID: String, unreadCount: Int) throws {
    let selfProfile = try ChatBskyActorDefs.ProfileViewBasic(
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
      members: [selfProfile, peer],
      lastMessage: nil,
      lastReaction: nil,
      muted: false,
      status: .accepted,
      unreadCount: unreadCount,
      kind: nil)
    let encoded = try JSONEncoder().encode(SwitchRefreshListConvosPayload(convos: [convo]))
    lock.withLock { listConvosBody = encoded }
  }

  func releaseListConvos() {
    release(path: "/xrpc/chat.bsky.convo.listConvos")
  }

  func releaseGetPreferences() {
    release(path: "/xrpc/app.bsky.actor.getPreferences")
  }

  func releaseListActivitySubscriptions() {
    release(path: "/xrpc/app.bsky.notification.listActivitySubscriptions")
  }

  func release(path: String) {
    let (deliveries, signal) = lock.withLock {
      () -> ([@Sendable () -> Void], AsyncStream<Void>.Continuation?) in
      heldPaths.remove(path)
      let signal = holdSignals.removeValue(forKey: path)
      let pending = (pendingDeliveries.removeValue(forKey: path) ?? []).map(\.deliver)
      return (pending, signal)
    }
    signal?.finish()
    for deliver in deliveries {
      deliver()
    }
  }

  func releaseAllHeldRequests() {
    let (deliveries, signals) = lock.withLock {
      () -> ([@Sendable () -> Void], [AsyncStream<Void>.Continuation]) in
      heldPaths.removeAll()
      let signals = Array(holdSignals.values)
      holdSignals.removeAll()
      let pending = pendingDeliveries.values.flatMap { $0.map(\.deliver) }
      pendingDeliveries.removeAll()
      return (pending, signals)
    }
    for signal in signals {
      signal.finish()
    }
    for deliver in deliveries {
      deliver()
    }
  }

  fileprivate func recordCancellation(for path: String) {
    lock.withLock { cancelledCounts[path, default: 0] += 1 }
  }

  fileprivate func cancelDelivery(id: UUID, for path: String) {
    lock.withLock {
      cancelledCounts[path, default: 0] += 1
      if var entries = pendingDeliveries[path],
        let index = entries.firstIndex(where: { $0.id == id })
      {
        entries.remove(at: index)
        if entries.isEmpty {
          pendingDeliveries.removeValue(forKey: path)
        } else {
          pendingDeliveries[path] = entries
        }
      } else {
        cancelledDeliveryIDs.insert(id)
      }
    }
  }

  fileprivate func respond(path: String) -> SwitchRefreshResponse {
    lock.withLock {
      requestPaths.append(path)
      let hold = heldPaths.contains(path)
      switch path {
      case "/xrpc/app.bsky.actor.getPreferences":
        if failGetPreferences {
          return SwitchRefreshResponse(status: 500, body: Self.errorBody, hold: hold)
        }
        return SwitchRefreshResponse(status: 200, body: Self.preferencesBody, hold: hold)
      case "/xrpc/chat.bsky.convo.listConvos":
        return SwitchRefreshResponse(status: 200, body: listConvosBody, hold: hold)
      case "/xrpc/app.bsky.notification.listActivitySubscriptions":
        return SwitchRefreshResponse(status: 200, body: activityListBody, hold: hold)
      case "/xrpc/app.bsky.notification.putActivitySubscription":
        guard let activityPutBody else {
          return SwitchRefreshResponse(status: 404, body: Self.errorBody, hold: false)
        }
        return SwitchRefreshResponse(status: 200, body: activityPutBody, hold: hold)
      default:
        return SwitchRefreshResponse(status: 404, body: Self.errorBody, hold: false)
      }
    }
  }

  fileprivate func enqueueDelivery(
    id: UUID, for path: String, delivery: @escaping @Sendable () -> Void
  ) -> EnqueueOutcome {
    let (outcome, signal) = lock.withLock { () -> (EnqueueOutcome, AsyncStream<Void>.Continuation?) in
      if cancelledDeliveryIDs.remove(id) != nil {
        return (.cancelled, nil)
      }
      guard heldPaths.contains(path) else { return (.notHeld, nil) }
      pendingDeliveries[path, default: []].append((id: id, deliver: delivery))
      let signal = holdSignals.removeValue(forKey: path)
      return (.held, signal)
    }
    if let signal {
      signal.yield(())
      signal.finish()
    }
    return outcome
  }

  private static let preferencesBody: Data = {
    let payload: [String: Any] = [
      "preferences": [
        ["$type": "app.bsky.actor.defs#adultContentPref", "enabled": false],
        [
          "$type": "app.bsky.actor.defs#savedFeedsPrefV2",
          "items": [["id": "switchfollowing", "type": "timeline", "value": "following", "pinned": true]]
        ]
      ]
    ]
    return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data(#"{"preferences":[]}"#.utf8)
  }()

  private static let errorBody = Data(#"{"error":"InvalidRequest","message":"not stubbed"}"#.utf8)
}

final class SwitchRefreshProtocol: URLProtocol, @unchecked Sendable {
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

  static override func canInit(with request: URLRequest) -> Bool {
    ["http", "https"].contains(request.url?.scheme?.lowercased() ?? "")
  }

  static override func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  private let deliveryLock = NSLock()
  private var isStopped = false
  private var pendingPath: String?
  private var pendingServer: SwitchRefreshServer?
  private var pendingID: UUID?

  override func startLoading() {
    guard let url = request.url, url.host == "127.0.0.1", let port = url.port,
      let server = Self.lock.withLock({ Self.servers[port] })
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
      return
    }

    let result = server.respond(path: url.path)
    guard
      let response = HTTPURLResponse(
        url: url, statusCode: result.status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }

    guard result.hold else {
      guard deliveryLock.withLock({ !isStopped }) else { return }
      deliver(response: response, body: result.body)
      return
    }

    let deliveryID = UUID()
    let alreadyStopped = deliveryLock.withLock { () -> Bool in
      if isStopped { return true }
      pendingPath = url.path
      pendingServer = server
      pendingID = deliveryID
      return false
    }
    if alreadyStopped {
      server.recordCancellation(for: url.path)
      return
    }

    // Answer later on this loader thread's run loop, where URLProtocol expects its callbacks.
    nonisolated(unsafe) let runLoop = CFRunLoopGetCurrent()
    let deliverOnRunLoop: @Sendable () -> Void = { [self] in
      CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
        let shouldDeliver = self.deliveryLock.withLock { () -> Bool in
          self.pendingPath = nil
          self.pendingServer = nil
          self.pendingID = nil
          return !self.isStopped
        }
        if shouldDeliver {
          self.deliver(response: response, body: result.body)
        }
      }
      CFRunLoopWakeUp(runLoop)
    }

    switch server.enqueueDelivery(id: deliveryID, for: url.path, delivery: deliverOnRunLoop) {
    case .held, .cancelled:
      break
    case .notHeld:
      let shouldDeliver = deliveryLock.withLock { () -> Bool in
        pendingPath = nil
        pendingServer = nil
        pendingID = nil
        return !isStopped
      }
      if shouldDeliver {
        deliver(response: response, body: result.body)
      }
    }
  }

  private func deliver(response: HTTPURLResponse, body: Data) {
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {
    let cancelled = deliveryLock.withLock { () -> (SwitchRefreshServer, String, UUID)? in
      guard !isStopped else { return nil }
      isStopped = true
      guard let server = pendingServer, let path = pendingPath, let id = pendingID else {
        return nil
      }
      pendingServer = nil
      pendingPath = nil
      pendingID = nil
      return (server, path, id)
    }
    if let (server, path, id) = cancelled {
      server.cancelDelivery(id: id, for: path)
    }
  }
}
