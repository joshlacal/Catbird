import Foundation
import SwiftData
import Testing

@testable import Catbird
@testable import Petrel

#if canImport(UIKit)
  import UIKit
#endif

/// Suspends an account while the server is still answering its Bluesky message, through the real
/// `ChatManager` send path.
@Suite("Chat send during an account switch", .serialized)
@MainActor
struct ChatSendDuringAccountSwitchTests {
  private static let convoID = "convo-switch-send"

  @Test("A message the server accepts during the switch is delivered, not kept for Retry")
  func acceptedSendIsNotKeptForRetry() async throws {
    let outcome = try await sendWhileSwitching(status: 200)

    #expect(outcome.reportedDelivered)
    #expect(outcome.keptStates.isEmpty)
    #expect(outcome.requestCount == 1)
    #expect(!outcome.suspendedAccountGainedMessage)
  }

  @Test("A message the server rejects during the switch is kept as Not Delivered")
  func rejectedSendIsKept() async throws {
    let outcome = try await sendWhileSwitching(status: 400)

    #expect(!outcome.reportedDelivered)
    #expect(outcome.keptStates.count == 1)
    #expect(outcome.keptStates.allSatisfy { if case .failed = $0 { true } else { false } })
    #expect(outcome.requestCount == 1)
  }

  private struct Outcome {
    let reportedDelivered: Bool
    let keptStates: [PersistedPendingSendState]
    let requestCount: Int
    let suspendedAccountGainedMessage: Bool
  }

  private func sendWhileSwitching(status: Int) async throws -> Outcome {
    let did = "did:plc:switchsend\(UUID().uuidString.lowercased().prefix(8))"
    let namespace = "blue.catbird.test.switch-send.\(UUID().uuidString)"
    let directory = FileManager.default.temporaryDirectory.appending(path: namespace)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    HeldSendProtocol.reset(status: status, body: try Self.messageBody(senderDID: did))
    defer {
      HeldSendProtocol.release()
      try? FileManager.default.removeItem(at: directory)
      _ = KeychainManager.nukeAllKeychainItems(forNamespace: namespace)
    }

    let client = try await makeClient(did: did, namespace: namespace)
    let container = try ModelContainer(
      for: AppSettingsModel.self, Preferences.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
    TestSettingsStores.retain(container)
    container.mainContext.insert(AppSettingsModel(accountDID: did))
    let appState = AppState(
      userDID: did, client: client, regulatoryChecker: SwitchSendNoAgePrompt())
    defer { appState.cleanup() }
    appState.initializePreferencesManager(with: container.mainContext)
    appState.preferencesManager.updateClient(client)
    await appState.ageAccess.refreshRequirements()

    let store = ChatPendingSendStore(
      storageDirectory: directory, keychain: CountingChatPendingSendKeychain())
    let source = BlueskyConversationDataSource(
      chatManager: appState.chatManager, convoID: Self.convoID, currentUserDID: did,
      pendingSendStore: store)

    let send = Task { await source.sendMessage(text: "Sent just before switching", embed: nil) }
    for _ in 0..<500 where HeldSendProtocol.requestCount == 0 {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(HeldSendProtocol.requestCount == 1, "The message never reached the server")

    let suspension = Task { await appState.chatManager.suspendForAccountSwitch() }
    try await Task.sleep(for: .milliseconds(50))
    HeldSendProtocol.release()
    await suspension.value
    let delivered = await send.value
    await store.settleInterruptedSends(accountDID: did)

    let key = ChatPendingSendKey(accountDID: did, conversationID: Self.convoID)
    return Outcome(
      reportedDelivered: delivered,
      keptStates: store.blueskyPendingSends(for: key).map(\.state),
      requestCount: HeldSendProtocol.requestCount,
      suspendedAccountGainedMessage: appState.chatManager.originalMessagesMap[Self.convoID] != nil)
  }

  private func makeClient(did: String, namespace: String) async throws -> ATProtoClient {
    let storage = KeychainStorage(namespace: namespace)
    let server = try #require(URL(string: "https://127.0.0.1:43901"))
    try await storage.saveAccount(
      Account(did: did, handle: "switch-send.example", pdsURL: server), for: did)
    try await storage.saveGatewaySession("synthetic-session", for: did)
    try await storage.saveCurrentDID(did)
    let callback = try #require(URL(string: "https://client.example/oauth/callback"))
    let gateway = try GatewayConfiguration(
      gatewayURL: server, callbackURL: callback,
      permissionCallbackURL: callback.appending(path: "permission"))
    let client = try await ModerationStateNetworkHook.withProtocol(HeldSendProtocol.self) {
      try? await ATProtoClient(
        oauthConfig: OAuthConfiguration(
          clientId: "https://client.example/client-metadata.json",
          redirectUri: callback.absoluteString, scope: "atproto"),
        namespace: namespace, authMode: .gateway(gateway))
    }
    return try #require(client)
  }

  private static func messageBody(senderDID: String) throws -> Data {
    try JSONEncoder().encode(
      ChatBskyConvoDefs.MessageView(
        id: "server-message", rev: "rev-1", text: "Sent just before switching", facets: nil,
        embed: nil, reactions: nil, replyTo: nil,
        sender: ChatBskyConvoDefs.MessageViewSender(did: DID(didString: senderDID)),
        sentAt: ATProtocolDate(date: Date())))
  }
}

private struct SwitchSendNoAgePrompt: AgeRegulatoryChecking {
  func preflight() async -> PlatformAgeSignal {
    PlatformAgeSignal(
      requirement: .none, ageBand: nil, significantChangeConsentRequired: false)
  }

  #if canImport(UIKit)
    @MainActor
    func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
  #endif
}

/// Holds the answer to `sendMessage` until `release()`, and answers everything else at once.
private final class HeldSendProtocol: URLProtocol, @unchecked Sendable {
  private struct State {
    var status = 200
    var body = Data()
    var requestCount = 0
    var isReleased = false
    var held: [@Sendable () -> Void] = []
  }

  private static let lock = NSLock()
  nonisolated(unsafe) private static var state = State()

  static var requestCount: Int { lock.withLock { state.requestCount } }

  static func reset(status: Int, body: Data) {
    lock.withLock { state = State(status: status, body: body) }
  }

  static func release() {
    let held = lock.withLock { () -> [@Sendable () -> Void] in
      state.isReleased = true
      defer { state.held = [] }
      return state.held
    }
    for deliver in held { deliver() }
  }

  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard request.url?.path.hasSuffix("chat.bsky.convo.sendMessage") == true else {
      let isPreferences = request.url?.path.hasSuffix("getPreferences") == true
      answer(
        status: isPreferences ? 200 : 404,
        body: Data((isPreferences ? #"{"preferences":[]}"# : #"{"error":"NotStubbed"}"#).utf8))
      return
    }
    let deliver: @Sendable () -> Void = { [self] in
      let (status, body) = Self.lock.withLock { (Self.state.status, Self.state.body) }
      answer(status: status, body: status == 200 ? body : Data(#"{"error":"InvalidRequest"}"#.utf8))
    }
    let deliverNow = Self.lock.withLock { () -> Bool in
      Self.state.requestCount += 1
      if !Self.state.isReleased { Self.state.held.append(deliver) }
      return Self.state.isReleased
    }
    if deliverNow { deliver() }
  }

  override func stopLoading() {}

  private func answer(status: Int, body: Data) {
    guard let url = request.url,
      let response = HTTPURLResponse(
        url: url, statusCode: status, httpVersion: nil,
        headerFields: ["Content-Type": "application/json"])
    else { return }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    client?.urlProtocolDidFinishLoading(self)
  }
}
