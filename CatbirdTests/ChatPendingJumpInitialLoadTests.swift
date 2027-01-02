import CatbirdMLSCore
import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Chat pending jump initial load")
@MainActor
struct ChatPendingJumpInitialLoadTests {
  private let mlsConvoID = "22222222-2222-4222-8222-222222222222"
  private let blueskyConvoID = "convo-initial-load-jump"

  @Test("MLS jump set before first load finishes stays pending until initial page completes")
  func mlsJumpSetBeforeFirstLoadRemainsPendingUntilInitialLoadFinishes() async throws {
    let fixture = await makeMLSFixture()
    fixture.store.setPendingJump(for: fixture.scope, messageID: "msg-target", seq: 42)
    #expect(consumeMLSJump(fixture) == nil)

    fixture.controller.dataSource = fixture.dataSource
    #expect(!fixture.dataSource.hasCompletedInitialLoad)
    #expect(!fixture.dataSource.hasMoreMessages)
    #expect(consumeMLSJump(fixture) == nil)

    let loadTask = Task { await fixture.dataSource.loadMessages() }
    await fixture.gate.waitUntilPaused()
    #expect(!fixture.dataSource.hasCompletedInitialLoad)
    #expect(consumeMLSJump(fixture) == nil)

    fixture.gate.resume()
    await loadTask.value

    #expect(fixture.dataSource.hasCompletedInitialLoad)
    #expect(fixture.dataSource.hasMoreMessages)
    let consumed = try #require(consumeMLSJump(fixture))
    #expect(consumed.messageID == "msg-target")
    #expect(consumed.seq == 42)
    #expect(consumeMLSJump(fixture) == nil)
  }

  @Test("Bluesky jump set before first load finishes stays pending and pages older history")
  func blueskyJumpSetBeforeFirstLoadRemainsPendingAndPagesOlderHistory() async throws {
    let fixture = try await makeBlueskyFixture()
    fixture.store.setPendingJump(for: fixture.scope, messageID: "msg-older-target")
    #expect(!fixture.controller.isInitialized)
    #expect(fixture.dataSource.messageLoadState == .idle)
    #expect(consumeBlueskyJump(fixture) == nil)

    let loadTask = Task {
      await fixture.dataSource.loadMessages()
      fixture.controller.isInitialized = true
    }
    await fixture.gate.waitUntilPaused()
    #expect(fixture.dataSource.messageLoadState == .loading)
    #expect(consumeBlueskyJump(fixture) == nil)

    fixture.gate.resume()
    await loadTask.value

    #expect(fixture.controller.isInitialized)
    #expect(fixture.dataSource.messageLoadState == .loaded)
    #expect(fixture.dataSource.message(for: "msg-older-target") == nil)

    let consumed = try #require(consumeBlueskyJump(fixture))
    #expect(consumed.messageID == "msg-older-target")
    #expect(consumeBlueskyJump(fixture) == nil)

    let found = await fixture.dataSource.ensureMessageLoadedForJump(id: consumed.messageID, maxPages: 6)
    #expect(found)
    #expect(fixture.dataSource.message(for: "msg-older-target") != nil)
    #expect(fixture.pageLoader.requestCount == 2)
  }

  @Test("Bluesky jump paging stops immediately when scene or account guard fails after wait")
  func blueskyJumpPagingStopsWhenContextBecomesInvalid() async throws {
    let client = await ATProtoClient(baseURL: URL(string: "https://jump-cancel.invalid")!)
    let pages = [
      try makeBlueskyPage(id: "msg-page-1", cursor: "cursor-2"),
      try makeBlueskyPage(id: "msg-page-2", cursor: "cursor-3"),
      try makeBlueskyPage(id: "msg-page-3", cursor: nil)
    ]
    let pageLoader = BlueskyStubPageLoader(pages: pages)
    let chatManager = ChatManager(client: client) { _, parameters in
      try await pageLoader.load(parameters)
    }
    let dataSource = BlueskyConversationDataSource(
      chatManager: chatManager,
      convoID: blueskyConvoID,
      currentUserDID: "did:plc:alice"
    )
    await dataSource.loadMessages()

    var isContextValid = true
    let found = await dataSource.ensureMessageLoadedForJump(
      id: "msg-page-3",
      maxPages: 6,
      shouldContinue: {
        defer {
          if pageLoader.requestCount >= 2 {
            isContextValid = false
          }
        }
        return isContextValid
      }
    )
    #expect(!found)
    #expect(pageLoader.requestCount == 2)
  }

  private func consumeMLSJump(_ fixture: MLSJumpFixture) -> ChatPendingMessageJump? {
    fixture.controller.consumePendingMessageJumpIfNeeded(
      sceneContext: fixture.scene,
      currentUserDID: fixture.appState.userDID,
      store: fixture.store
    )
  }

  private func consumeBlueskyJump(_ fixture: BlueskyJumpFixture) -> ChatPendingMessageJump? {
    fixture.controller.consumePendingMessageJumpIfNeeded(
      sceneContext: fixture.scene,
      currentUserDID: fixture.appState.userDID,
      store: fixture.store
    )
  }

  private func makeMLSFixture() async -> MLSJumpFixture {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: "did:plc:alice", client: client)
    let scene = SceneNavigationContext(appState: appState, sceneID: UUID())
    let store = ChatMessageJumpTargetStore()
    let controller = MLSConversationDetailController(conversationId: mlsConvoID)
    let scope = ChatMessageJumpScope(
      sceneID: scene.sceneID, accountDID: appState.userDID, transport: .mls, conversationID: mlsConvoID
    )
    let gate = AsyncLoadGate()
    let rows = makeMLSRows(count: 51, conversationID: mlsConvoID, senderDID: appState.userDID)
    let performer = MLSMessageActionPerformer(
      edit: { _, _, _ in },
      unsend: { _, _ in },
      listMessages: { _, beforeSeq, limit in
        await gate.pauseOnce()
        // Pages like the chat library: at most `limit` rows, newest first, older than `beforeSeq`.
        let older = rows.filter { row in beforeSeq.map { row.seq < $0 } ?? true }
        return Array(older.suffix(limit))
      }
    )
    let dataSource = MLSConversationDataSource(
      conversationId: mlsConvoID, currentUserDID: appState.userDID, appState: nil, actionPerformer: performer
    )
    return MLSJumpFixture(
      appState: appState, scene: scene, store: store, controller: controller,
      dataSource: dataSource, scope: scope, gate: gate
    )
  }

  private func makeBlueskyFixture() async throws -> BlueskyJumpFixture {
    let client = await ATProtoClient(baseURL: URL(string: "https://jump-initial-load.invalid")!)
    let appState = AppState(userDID: "did:plc:alice", client: client)
    let scene = SceneNavigationContext(appState: appState, sceneID: UUID())
    let store = ChatMessageJumpTargetStore()
    let controller = BlueskyConversationDetailController(convoId: blueskyConvoID)
    let scope = ChatMessageJumpScope(
      sceneID: scene.sceneID, accountDID: appState.userDID, transport: .bluesky, conversationID: blueskyConvoID
    )
    let gate = AsyncLoadGate()
    let pages = [
      try makeBlueskyPage(id: "msg-recent", cursor: "cursor-page-2"),
      try makeBlueskyPage(id: "msg-older-target", cursor: nil)
    ]
    let pageLoader = BlueskyStubPageLoader(pages: pages, firstPageGate: gate)
    let chatManager = ChatManager(client: client) { _, parameters in
      try await pageLoader.load(parameters)
    }
    let dataSource = BlueskyConversationDataSource(
      chatManager: chatManager, convoID: blueskyConvoID, currentUserDID: appState.userDID
    )
    controller.dataSource = dataSource
    return BlueskyJumpFixture(
      appState: appState, scene: scene, store: store, controller: controller,
      dataSource: dataSource, scope: scope, gate: gate, pageLoader: pageLoader
    )
  }

  private func makeMLSRows(count: Int, conversationID: String, senderDID: String) -> [MLSMessageRow] {
    (1...count).map { index in
      MLSMessageRow(
        messageId: "msg-\(index)",
        conversationId: conversationID,
        groupId: Data(),
        epoch: 1,
        seq: Int64(index),
        senderDid: senderDID,
        senderDeviceId: "dev-1",
        plaintextJson: "{\"text\":\"Message \(index)\"}",
        createdAtMs: Int64(1_700_000_000_000 + index * 1000),
        isOwn: true
      )
    }
  }

  private func makeBlueskyPage(id: String, cursor: String?) throws -> ChatBskyConvoGetMessages.Output {
    ChatBskyConvoGetMessages.Output(
      cursor: cursor,
      messages: [
        .chatBskyConvoDefsMessageView(
          ChatBskyConvoDefs.MessageView(
            id: id,
            rev: "1",
            text: "Message \(id)",
            sender: ChatBskyConvoDefs.MessageViewSender(did: try DID(didString: "did:plc:alice")),
            sentAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000))
          )
        )
      ]
    )
  }
}

@MainActor
private struct MLSJumpFixture {
  let appState: AppState
  let scene: SceneNavigationContext
  let store: ChatMessageJumpTargetStore
  let controller: MLSConversationDetailController
  let dataSource: MLSConversationDataSource
  let scope: ChatMessageJumpScope
  let gate: AsyncLoadGate
}

@MainActor
private struct BlueskyJumpFixture {
  let appState: AppState
  let scene: SceneNavigationContext
  let store: ChatMessageJumpTargetStore
  let controller: BlueskyConversationDetailController
  let dataSource: BlueskyConversationDataSource
  let scope: ChatMessageJumpScope
  let gate: AsyncLoadGate
  let pageLoader: BlueskyStubPageLoader
}

@MainActor
private final class AsyncLoadGate {
  private var didPause = false
  private var pausedContinuation: CheckedContinuation<Void, Never>?
  private var waiterContinuation: CheckedContinuation<Void, Never>?

  func pauseOnce() async {
    guard !didPause else { return }
    didPause = true
    await withCheckedContinuation { continuation in
      pausedContinuation = continuation
      waiterContinuation?.resume()
      waiterContinuation = nil
    }
  }

  func waitUntilPaused() async {
    if pausedContinuation != nil { return }
    await withCheckedContinuation { waiterContinuation = $0 }
  }

  func resume() {
    pausedContinuation?.resume()
    pausedContinuation = nil
  }
}

@MainActor
private final class BlueskyStubPageLoader {
  private var pages: [ChatBskyConvoGetMessages.Output]
  private let firstPageGate: AsyncLoadGate?
  private(set) var requestCount = 0

  init(pages: [ChatBskyConvoGetMessages.Output], firstPageGate: AsyncLoadGate? = nil) {
    self.pages = pages
    self.firstPageGate = firstPageGate
  }

  func load(_ parameters: ChatBskyConvoGetMessages.Parameters) async throws -> (Int, ChatBskyConvoGetMessages.Output?) {
    _ = parameters
    requestCount += 1
    if requestCount == 1, let firstPageGate {
      await firstPageGate.pauseOnce()
    }
    guard !pages.isEmpty else {
      return (200, ChatBskyConvoGetMessages.Output(cursor: nil, messages: []))
    }
    return (200, pages.removeFirst())
  }
}
