import Foundation
import Petrel

@testable import Catbird

@MainActor
final class HubSuspendedResponse<Value: Sendable> {
  private var continuation: CheckedContinuation<Value, Error>?
  var isSuspended: Bool { continuation != nil }

  func suspend() async throws -> Value {
    try await withCheckedThrowingContinuation { continuation = $0 }
  }

  func resume(returning value: Value) {
    let pending = continuation
    continuation = nil
    pending?.resume(returning: value)
  }
}

@MainActor
final class HubTestNotificationService {
  let accountDID: String
  var snapshot = NotificationPreferences()
  var heldSave: HubSuspendedResponse<AppBskyNotificationDefs.Preferences?>?

  init(accountDID: String) {
    self.accountDID = accountDID
  }

  var operations: NotificationPreferencesService {
    var service = NotificationPreferencesService(
      authenticatedDID: { [self] _ in self.accountDID },
      fetch: { [self] _ in self.snapshot.toServerPreferences() },
      save: { [self] _, patch in
        if let held = self.heldSave {
          self.heldSave = nil
          let saved = try await held.suspend()
          if let saved { self.snapshot = NotificationPreferences(serverPreferences: saved) }
          return saved
        }
        if let value = patch.filterSuspectedSpam { self.snapshot.filterSuspectedSpam = value }
        return self.snapshot.toServerPreferences()
      },
      unreadCount: { _ in 0 }
    )
    service.setServiceDID = { _, _, _ in }
    return service
  }
}

final class HubDelayedPutServer: @unchecked Sendable {
  private let lock = NSLock()
  private var preferenceItems: [[String: Any]] = [
    ["$type": "app.bsky.actor.defs#adultContentPref", "enabled": false]
  ]
  private var holdNextPut = false
  private var heldPut: (@Sendable () -> Void)?
  let port: Int

  init(port: Int) { self.port = port }
  var baseURL: URL { URL(string: "https://127.0.0.1:\(port)")! }

  func holdNextPutPreferences() { lock.withLock { holdNextPut = true } }
  var hasHeldPutPreferences: Bool { lock.withLock { heldPut != nil } }

  func releaseHeldPutPreferences() {
    let deliver = lock.withLock { () -> (@Sendable () -> Void)? in
      let pending = heldPut
      heldPut = nil
      return pending
    }
    deliver?()
  }

  func takeHoldIfArmed() -> Bool {
    lock.withLock {
      guard holdNextPut else { return false }
      holdNextPut = false
      return true
    }
  }

  func storeHeldPut(_ deliver: @escaping @Sendable () -> Void) {
    lock.withLock { heldPut = deliver }
  }

  func commitPut(body: Data?) -> Data {
    lock.withLock {
      let sent = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
      preferenceItems = (sent?["preferences"] as? [[String: Any]]) ?? preferenceItems
      return Data("{}".utf8)
    }
  }

  func preferencesData() -> Data {
    lock.withLock { (try? JSONSerialization.data(withJSONObject: ["preferences": preferenceItems])) ?? Data() }
  }

  func servicesData(dids: [String]) -> Data {
    let views: [[String: Any]] = dids.map { did in
      [
        "$type": "app.bsky.labeler.defs#labelerViewDetailed",
        "uri": "at://\(did)/app.bsky.labeler.service/self",
        "cid": CID.fromDAGCBOR(Data("hub-put-\(did)".utf8)).string,
        "creator": ["did": did, "handle": "labeler.test", "displayName": "Test Labeler"],
        "policies": ["labelValues": []],
        "indexedAt": "2026-01-01T00:00:00.000Z"
      ]
    }
    return (try? JSONSerialization.data(withJSONObject: ["views": views])) ?? Data()
  }
}

final class HubDelayedPutProtocol: URLProtocol, @unchecked Sendable {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var servers: [Int: HubDelayedPutServer] = [:]
  nonisolated(unsafe) private static var nextPort = 43_000

  static func makeServer() -> HubDelayedPutServer {
    lock.withLock {
      nextPort += 1
      let server = HubDelayedPutServer(port: nextPort)
      servers[nextPort] = server
      return server
    }
  }

  static func release(_ server: HubDelayedPutServer) {
    lock.withLock { _ = servers.removeValue(forKey: server.port) }
  }

  override static func canInit(with request: URLRequest) -> Bool {
    ["http", "https"].contains(request.url?.scheme?.lowercased() ?? "")
  }

  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, url.host == "127.0.0.1", let port = url.port,
      let server = Self.lock.withLock({ Self.servers[port] })
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
      return
    }
    let method = (request.httpMethod ?? "GET").uppercased()
    if method == "POST", url.path == "/xrpc/app.bsky.actor.putPreferences", server.takeHoldIfArmed() {
      let body = Self.readBody(of: request)
      server.storeHeldPut { [self] in
        let responseBody = server.commitPut(body: body)
        DispatchQueue.global().async { [self] in deliver(url: url, status: 200, body: responseBody) }
      }
      return
    }
    let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    let dids = queryItems.filter { $0.name == "dids" }.compactMap(\.value)
    switch (method, url.path) {
    case ("GET", "/xrpc/app.bsky.actor.getPreferences"):
      deliver(url: url, status: 200, body: server.preferencesData())
    case ("POST", "/xrpc/app.bsky.actor.putPreferences"):
      deliver(url: url, status: 200, body: server.commitPut(body: Self.readBody(of: request)))
    case ("GET", "/xrpc/app.bsky.labeler.getServices"):
      deliver(url: url, status: 200, body: server.servicesData(dids: dids))
    default:
      deliver(url: url, status: 404, body: Data("{}".utf8))
    }
  }

  override func stopLoading() {}

  private func deliver(url: URL, status: Int, body: Data) {
    let response = HTTPURLResponse(
      url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"]
    )
    guard let response else { return }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    client?.urlProtocolDidFinishLoading(self)
  }

  private static func readBody(of request: URLRequest) -> Data? {
    if let body = request.httpBody { return body }
    guard let stream = request.httpBodyStream else { return nil }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4_096)
    while stream.hasBytesAvailable {
      let count = stream.read(&buffer, maxLength: buffer.count)
      if count <= 0 { break }
      data.append(buffer, count: count)
    }
    return data
  }
}
