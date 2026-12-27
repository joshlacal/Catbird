import CatbirdMLS
import CatbirdMLSCore
import CatbirdNetGuard
import Foundation
import Petrel
import Testing
import UserNotifications

@testable import Catbird

private final class NetGuardCallerStubProtocol: URLProtocol, @unchecked Sendable {
  enum ResponsePlan: Sendable {
    case body(status: Int = 200, headers: [String: String] = [:], data: Data)
    case redirect(status: Int = 302, location: String)
  }

  private struct State {
    var routes: [String: ResponsePlan] = [:]
    var requests: [URLRequest] = []
  }

  private static let lock = NSLock()
  nonisolated(unsafe) private static var state = State()

  static func reset() {
    lock.withLock { state = State() }
  }

  static func install(urlPrefix: String, plan: ResponsePlan) {
    lock.withLock { state.routes[urlPrefix] = plan }
  }

  static func recordedRequests() -> [URLRequest] {
    lock.withLock { state.requests }
  }

  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    let urlString = url.absoluteString
    let plan = Self.lock.withLock { () -> ResponsePlan? in
      Self.state.requests.append(request)
      if let exact = Self.state.routes[urlString] {
        return exact
      }
      return Self.state.routes
        .sorted { $0.key.count > $1.key.count }
        .first { urlString.hasPrefix($0.key) }?.value
    }
    switch plan {
    case .body(let status, let extraHeaders, let data)?:
      var headers = extraHeaders
      if headers["Content-Length"] == nil {
        headers["Content-Length"] = String(data.count)
      }
      let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
    case .redirect(let status, let target)?:
      let response = HTTPURLResponse(
        url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Location": target]
      )!
      var next = URLRequest(url: URL(string: target)!)
      next.httpMethod = request.httpMethod
      if let auth = request.value(forHTTPHeaderField: "Authorization") {
        next.setValue(auth, forHTTPHeaderField: "Authorization")
      }
      client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
      // A refused redirect ends with the 3xx itself, as it does against a real server.
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocolDidFinishLoading(self)
    case nil:
      client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
    }
  }

  override func stopLoading() {}
}

private struct ProgressRecordingVideoClient: VideoMultipartHTTPClient {
  let reportedBytes: [Int64]
  let responseData: Data
  let statusCode: Int

  func perform(
    _ request: URLRequest,
    fileURL: URL?,
    onProgress: (@Sendable (Int64) -> Void)?
  ) async throws -> (Data, HTTPURLResponse) {
    for bytes in reportedBytes {
      onProgress?(bytes)
    }
    let response = HTTPURLResponse(
      url: request.url ?? URL(string: "https://video.bsky.app/xrpc/app.bsky.video.uploadVideo")!,
      statusCode: statusCode,
      httpVersion: "HTTP/1.1",
      headerFields: nil
    )!
    return (responseData, response)
  }
}

private func makeNetGuardStubSession(
  resolvedIP: String = "93.184.216.34",
  peerIP: String = "93.184.216.34"
) -> NetGuardBoundedSession {
  let guards = NetGuardSessionGuards(
    resolver: .sync { _ in
      if let ipv4 = NetGuardIPv4Address(resolvedIP) { return [.v4(ipv4)] }
      return []
    },
    peerObserver: { _ in [NetGuardPeerObservation(isProxyConnection: false, remoteAddress: peerIP)] },
    metricsTimeout: 0.5
  )
  return NetGuardBoundedSession(
    configuration: .ephemeral,
    protocolClasses: [NetGuardCallerStubProtocol.self],
    guards: guards
  )
}

@Suite("NetGuard and video upload callers", .serialized)
struct NetGuardCallersTests {
  // MARK: - MediaUploadManager.sendLegacyVideo

  @Test("MediaUploadManager legacy video upload refuses redirects and bounds responses")
  @MainActor
  func mediaUploadLegacyVideoRefusesRedirectsAndBoundsResponse() async throws {
    NetGuardCallerStubProtocol.reset()
    let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-vid-\(UUID().uuidString).mp4")
    try Data(repeating: 0x11, count: 100).write(to: tempFile)
    defer { try? FileManager.default.removeItem(at: tempFile) }

    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    let stubHTTP = URLSessionVideoHTTPClient(configuration: {
      let config = URLSessionConfiguration.ephemeral
      config.protocolClasses = [NetGuardCallerStubProtocol.self]
      return config
    })
    let manager = MediaUploadManager(client: client, videoHTTPClient: stubHTTP)
    let uploadID = UUID()
    manager.beginLegacyUploadForTesting(uploadID: uploadID)

    NetGuardCallerStubProtocol.install(
      urlPrefix: "https://video.bsky.app/xrpc/app.bsky.video.uploadVideo",
      plan: .redirect(location: "https://evil.example/steal-token")
    )
    let uploadURL = URL(string: "https://video.bsky.app/xrpc/app.bsky.video.uploadVideo?did=did:plc:a")!
    var redirectReq = URLRequest(url: uploadURL)
    redirectReq.httpMethod = "POST"
    redirectReq.setValue("Bearer legacy-upload-token", forHTTPHeaderField: "Authorization")

    let (_, redirectResponse) = try await manager.performLegacyVideoUpload(
      request: redirectReq, fileURL: tempFile, byteCount: 100, uploadID: uploadID
    )
    #expect(redirectResponse.statusCode == 302)
    #expect(!NetGuardCallerStubProtocol.recordedRequests().contains { $0.url?.host == "evil.example" })

    NetGuardCallerStubProtocol.reset()
    NetGuardCallerStubProtocol.install(
      urlPrefix: "https://video.bsky.app/xrpc/app.bsky.video.uploadVideo",
      plan: .body(data: Data(repeating: 0x22, count: 4 * 1_024 * 1_024 + 1))
    )
    let oversized = await #expect(throws: VideoUploadError.self) {
      _ = try await manager.performLegacyVideoUpload(
        request: redirectReq, fileURL: tempFile, byteCount: 100, uploadID: uploadID
      )
    }
    if case .uploadFailed = oversized {
    } else {
      Issue.record("Expected uploadFailed, got \(String(describing: oversized))")
    }
  }

  @Test("MediaUploadManager legacy video upload updates videoUploadProgress")
  @MainActor
  func mediaUploadLegacyVideoUpdatesProgress() async throws {
    let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-prog-\(UUID().uuidString).mp4")
    try Data(repeating: 0x11, count: 100).write(to: tempFile)
    defer { try? FileManager.default.removeItem(at: tempFile) }

    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    let progressClient = ProgressRecordingVideoClient(
      reportedBytes: [25, 75, 100],
      responseData: Data("{}".utf8),
      statusCode: 200
    )
    let manager = MediaUploadManager(client: client, videoHTTPClient: progressClient)
    let uploadID = UUID()
    manager.beginLegacyUploadForTesting(uploadID: uploadID)
    var request = URLRequest(url: URL(string: "https://video.bsky.app/xrpc/app.bsky.video.uploadVideo?did=did:plc:a")!)
    request.httpMethod = "POST"
    _ = try await manager.performLegacyVideoUpload(
      request: request, fileURL: tempFile, byteCount: 100, uploadID: uploadID
    )
    await Task.yield()
    await Task.yield()
    #expect(manager.videoUploadProgress == 1.0)
  }

  // MARK: - AppState.makeSecondaryAccountGatewayTransport

  @Test("Secondary gateway transport refuses redirects and bounds responses")
  func secondaryGatewayTransportRefusesRedirectsAndBoundsResponses() async throws {
    NetGuardCallerStubProtocol.reset()
    NetGuardCallerStubProtocol.install(
      urlPrefix: "https://gateway.catbird.example/xrpc/blue.catbird.mlsChat.retireDevice",
      plan: .redirect(location: "https://attacker.example/collect")
    )

    let context = AppState.SecondaryAccountGatewayContext(
      bearerToken: "secondary-secret-token",
      gatewayOrigin: URL(string: "https://gateway.catbird.example")!,
      homeDsEndpoint: URL(string: "https://ds.catbird.example")!,
      homeDsDid: "did:web:ds.catbird.example",
      deviceId: "device-1"
    )
    let transport = AppState.makeSecondaryAccountGatewayTransport(
      context: context,
      boundedSessionFactory: { makeNetGuardStubSession() }
    )
    let request = PlatformHttpRequest(
      method: "POST",
      url: "https://gateway.catbird.example/xrpc/blue.catbird.mlsChat.retireDevice",
      headers: [],
      body: Data("{}".utf8)
    )

    let redirectOutcome = try await Task.detached {
      try transport.executeHttp(request: request)
    }.value
    #expect(redirectOutcome.status == 302)
    #expect(!NetGuardCallerStubProtocol.recordedRequests().contains { $0.url?.host == "attacker.example" })

    NetGuardCallerStubProtocol.reset()
    NetGuardCallerStubProtocol.install(
      urlPrefix: "https://gateway.catbird.example/xrpc/blue.catbird.mlsChat.retireDevice",
      plan: .body(data: Data(repeating: 0x33, count: 2 * 1_024 * 1_024 + 1))
    )
    // The transport reports failures as a synthetic error response, not by throwing.
    let oversized = try await Task.detached {
      try transport.executeHttp(request: request)
    }.value
    #expect(oversized.status == 503)
    #expect(oversized.body.count < 1_024)
  }

  @Test("Secondary gateway transport blocks private IP origins")
  func secondaryGatewayTransportBlocksPrivateIP() async throws {
    NetGuardCallerStubProtocol.reset()
    let privateContext = AppState.SecondaryAccountGatewayContext(
      bearerToken: "secondary-secret-token",
      gatewayOrigin: URL(string: "https://127.0.0.1")!,
      homeDsEndpoint: URL(string: "https://ds.catbird.example")!,
      homeDsDid: "did:web:ds.catbird.example",
      deviceId: "device-1"
    )
    let privateTransport = AppState.makeSecondaryAccountGatewayTransport(
      context: privateContext,
      boundedSessionFactory: { makeNetGuardStubSession(resolvedIP: "127.0.0.1", peerIP: "127.0.0.1") }
    )
    let privateReq = PlatformHttpRequest(
      method: "POST",
      url: "https://127.0.0.1/xrpc/blue.catbird.mlsChat.retireDevice",
      headers: [],
      body: Data()
    )
    let refused = try await Task.detached {
      try privateTransport.executeHttp(request: privateReq)
    }.value
    #expect(refused.status == 503)
    #expect(NetGuardCallerStubProtocol.recordedRequests().isEmpty)
  }

  @Test("Secondary gateway transport honors first-party DNS exemption")
  func secondaryGatewayTransportExemptsFirstPartyDNS() async throws {
    NetGuardCallerStubProtocol.reset()
    NetGuardCallerStubProtocol.install(
      urlPrefix: "https://gateway.catbird.example/xrpc/blue.catbird.mlsChat.retireDevice",
      plan: .body(status: 200, data: Data("{\"ok\":true}".utf8))
    )
    let firstPartyContext = AppState.SecondaryAccountGatewayContext(
      bearerToken: "secondary-secret-token",
      gatewayOrigin: URL(string: "https://gateway.catbird.example")!,
      homeDsEndpoint: URL(string: "https://ds.catbird.example")!,
      homeDsDid: "did:web:ds.catbird.example",
      deviceId: "device-1"
    )
    let firstPartyTransport = AppState.makeSecondaryAccountGatewayTransport(
      context: firstPartyContext,
      boundedSessionFactory: { makeNetGuardStubSession(resolvedIP: "10.0.0.2", peerIP: "10.0.0.2") }
    )
    let firstPartyReq = PlatformHttpRequest(
      method: "POST",
      url: "https://gateway.catbird.example/xrpc/blue.catbird.mlsChat.retireDevice",
      headers: [],
      body: Data()
    )
    let response = try await Task.detached {
      try firstPartyTransport.executeHttp(request: firstPartyReq)
    }.value
    #expect(response.status == 200)
  }

  // MARK: - NotificationImageAttachment

  @Test("NotificationImageAttachment enforces NetGuard DNS and connected-peer validation")
  func notificationImageAttachmentEnforcesDNSAndPeerChecks() async {
    let validJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
    let avatarURL = "https://cdn.bsky.app/img/avatar/plain/did:plc:alice/bafy@jpeg"

    NetGuardCallerStubProtocol.reset()
    NetGuardCallerStubProtocol.install(urlPrefix: avatarURL, plan: .body(data: validJPEG))
    let publicSession = makeNetGuardStubSession()
    defer { publicSession.invalidateAndCancel() }
    #expect(await NotificationImageAttachment.downloadData(from: avatarURL, session: publicSession) == validJPEG)

    NetGuardCallerStubProtocol.reset()
    NetGuardCallerStubProtocol.install(urlPrefix: avatarURL, plan: .body(data: validJPEG))
    let privateDNSSession = makeNetGuardStubSession(resolvedIP: "127.0.0.1", peerIP: "93.184.216.34")
    defer { privateDNSSession.invalidateAndCancel() }
    #expect(await NotificationImageAttachment.downloadData(from: avatarURL, session: privateDNSSession) == nil)
    #expect(NetGuardCallerStubProtocol.recordedRequests().isEmpty)

    let privatePeerSession = makeNetGuardStubSession(resolvedIP: "93.184.216.34", peerIP: "10.0.0.1")
    defer { privatePeerSession.invalidateAndCancel() }
    #expect(await NotificationImageAttachment.downloadData(from: avatarURL, session: privatePeerSession) == nil)
  }

  @Test("NotificationImageAttachment refuses redirects and aborts at 2 MiB avatar / 8 MiB attachment caps")
  func notificationImageAttachmentRefusesRedirectsAndCapsSize() async {
    let avatarURL = "https://cdn.bsky.app/img/avatar/plain/did:plc:alice/bafy@jpeg"
    let thumbURL = "https://cdn.bsky.app/img/feed_thumbnail/plain/did:plc:alice/bafy@jpeg"
    let publicSession = makeNetGuardStubSession()
    defer { publicSession.invalidateAndCancel() }

    NetGuardCallerStubProtocol.reset()
    NetGuardCallerStubProtocol.install(
      urlPrefix: avatarURL,
      plan: .redirect(location: "https://evil.example/avatar.jpg")
    )
    #expect(await NotificationImageAttachment.downloadData(from: avatarURL, session: publicSession) == nil)
    #expect(!NetGuardCallerStubProtocol.recordedRequests().contains { $0.url?.host == "evil.example" })

    NetGuardCallerStubProtocol.reset()
    var oversizeAvatar = Data([0xFF, 0xD8, 0xFF, 0xE0])
    oversizeAvatar.append(Data(count: NotificationImageAttachment.maxAvatarBytes))
    NetGuardCallerStubProtocol.install(urlPrefix: avatarURL, plan: .body(data: oversizeAvatar))
    #expect(await NotificationImageAttachment.downloadData(from: avatarURL, session: publicSession) == nil)

    NetGuardCallerStubProtocol.reset()
    var oversizeAttachment = Data([0xFF, 0xD8, 0xFF, 0xE0])
    oversizeAttachment.append(Data(count: NotificationImageAttachment.maxBytes))
    NetGuardCallerStubProtocol.install(urlPrefix: thumbURL, plan: .body(data: oversizeAttachment))
    let content = UNMutableNotificationContent()
    await NotificationImageAttachment.attach(to: content, userInfo: ["imageUrl": thumbURL], session: publicSession)
    #expect(content.attachments.isEmpty)
  }
}
