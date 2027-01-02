import CatbirdMLSCore
import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Chat search and shared gallery")
struct ChatSearchAndGalleryTests {
  private let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

  @Test("In-conversation search state formats tabular counter and steps with wrap-around")
  @MainActor
  func searchStateSteppingAndCounter() {
    let state = ChatInConversationSearchState()
    #expect(!state.isPresented)
    #expect(state.matchCounterLabel.isEmpty)

    state.present(initialQuery: "sunset")
    #expect(state.isPresented)
    #expect(state.hasActiveQuery)

    state.updateMatches([])
    #expect(state.matchCounterLabel == "0 of 0")
    #expect(!state.canStep)
    #expect(state.stepPrevious() == nil)
    #expect(state.stepNext() == nil)

    let hits = [
      ChatSearchMatch(messageID: "m3", seq: 3, sentAt: baseDate, senderName: "Alice", snippet: "sunset 3"),
      ChatSearchMatch(
        messageID: "m2", seq: 2, sentAt: baseDate.addingTimeInterval(-60), senderName: "Bob", snippet: "sunset 2"),
      ChatSearchMatch(
        messageID: "m1", seq: 1, sentAt: baseDate.addingTimeInterval(-120), senderName: "Alice", snippet: "sunset 1")
    ]
    state.updateMatches(hits)
    #expect(state.currentMatch?.messageID == "m3")
    #expect(state.matchCounterLabel == "1 of 3")

    let prev1 = state.stepPrevious()
    #expect(prev1?.messageID == "m2")
    #expect(state.matchCounterLabel == "2 of 3")

    let prev2 = state.stepPrevious()
    #expect(prev2?.messageID == "m1")
    #expect(state.matchCounterLabel == "3 of 3")

    let wrappedPrev = state.stepPrevious()
    #expect(wrappedPrev?.messageID == "m3")
    #expect(state.matchCounterLabel == "1 of 3")

    let wrappedNext = state.stepNext()
    #expect(wrappedNext?.messageID == "m1")
    #expect(state.matchCounterLabel == "3 of 3")

    state.clearQuery()
    #expect(state.query.isEmpty)
    #expect(state.matches.isEmpty)
    #expect(state.isPresented)

    state.dismiss()
    #expect(!state.isPresented)
  }

  @Test("Updating matches preserves the active message selection when still present")
  @MainActor
  func searchStatePreservesSelection() {
    let state = ChatInConversationSearchState()
    state.present(initialQuery: "plan")
    let initial = [
      ChatSearchMatch(messageID: "m2", sentAt: baseDate, senderName: "Alice", snippet: "plan 2"),
      ChatSearchMatch(messageID: "m1", sentAt: baseDate.addingTimeInterval(-30), senderName: "Bob", snippet: "plan 1")
    ]
    state.updateMatches(initial)
    _ = state.stepPrevious()
    #expect(state.currentMatch?.messageID == "m1")

    let expanded =
      initial + [
        ChatSearchMatch(
          messageID: "m0", sentAt: baseDate.addingTimeInterval(-60), senderName: "Alice", snippet: "plan 0")
      ]
    state.updateMatches(expanded, preservingMessageID: "m1")
    #expect(state.currentMatch?.messageID == "m1")
    #expect(state.matchCounterLabel == "2 of 3")
  }

  @Test("Inbox message search snippet centers around matched query")
  func inboxSnippetCentering() {
    let longText = String(repeating: "alpha ", count: 25) + "needle" + String(repeating: " omega", count: 25)
    let snippet = ChatInboxMessageSearchResult.makeSnippet(from: longText, query: "needle", maxLength: 60)
    #expect(snippet.contains("needle"))
    #expect(snippet.hasPrefix("…"))
    #expect(snippet.hasSuffix("…"))
  }

  @Test("Shared gallery extractor maps MLS link and post items into segments")
  func sharedGalleryMLSExtraction() {
    let baseMs = Int64(baseDate.timeIntervalSince1970 * 1000)
    let items: [MLSMediaMessageItem] = [
      MLSMediaMessageItem(
        messageId: "m1",
        conversationId: "c1",
        senderDid: "did:plc:alice",
        seq: 1,
        createdAtMs: baseMs,
        embedKind: .link,
        title: "Alice Profile",
        subtitle: "Bluesky",
        url: "https://bsky.app/profile/alice",
        embed: .link(
          MLSLinkEmbed(
            url: "https://bsky.app/profile/alice",
            title: "Alice Profile",
            description: "Bluesky",
            domain: "bsky.app"
          )
        )
      ),
      MLSMediaMessageItem(
        messageId: "m2",
        conversationId: "c1",
        senderDid: "did:plc:bob",
        seq: 2,
        createdAtMs: baseMs + 10_000,
        embedKind: .post,
        title: "Bob",
        subtitle: "Check out this post",
        url: "at://did:plc:bob/app.bsky.feed.post/123",
        embed: .post(
          MLSPostEmbed(
            uri: "at://did:plc:bob/app.bsky.feed.post/123",
            cid: "bafyreitest",
            authorDid: "did:plc:bob",
            authorHandle: "bob.bsky.social",
            authorDisplayName: "Bob",
            text: "Check out this post"
          )
        )
      )
    ]

    let mapped = ChatSharedGalleryExtractor.items(from: items) { did in
      did == "did:plc:alice" ? "Alice" : "Bob"
    }
    #expect(mapped.count == 2)
    #expect(mapped.filter { $0.segment == .links }.count == 1)
    #expect(mapped.filter { $0.segment == .posts }.count == 1)
    #expect(mapped.first?.senderName == "Alice")
  }
}

@Suite("Chat pending message jump scoping")
@MainActor
struct ChatPendingMessageJumpScopingTests {
  private let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

  private func makeSearchResult(
    accountDID: String,
    messageID: String,
    conversationID: String,
    isMLS: Bool,
    query: String,
    seq: Int64? = nil
  ) -> ChatInboxMessageSearchResult {
    ChatInboxMessageSearchResult(
      accountDID: accountDID,
      messageID: messageID,
      conversationID: conversationID,
      isMLS: isMLS,
      conversationTitle: "Project",
      senderName: "Alice",
      sentAt: baseDate,
      snippet: "match \(query)",
      query: query,
      seq: seq
    )
  }

  @Test("Jump target store matches scene, account, transport, and conversation once")
  func jumpTargetStoreLifecycle() {
    let store = ChatMessageJumpTargetStore()
    let sceneID = UUID()
    let mlsScope = ChatMessageJumpScope(
      sceneID: sceneID, accountDID: "did:plc:alice", transport: .mls, conversationID: "convo-42"
    )
    let otherConvo = ChatMessageJumpScope(
      sceneID: sceneID, accountDID: "did:plc:alice", transport: .mls, conversationID: "other-convo"
    )
    let blueskyScope = ChatMessageJumpScope(
      sceneID: sceneID, accountDID: "did:plc:alice", transport: .bluesky, conversationID: "convo-42"
    )
    let otherAccount = ChatMessageJumpScope(
      sceneID: sceneID, accountDID: "did:plc:bob", transport: .mls, conversationID: "convo-42"
    )
    let revisionBefore = store.revision

    store.setPendingJump(for: mlsScope, messageID: "msg-99", seq: 99, highlightQuery: "launch")
    #expect(store.revision == revisionBefore &+ 1)
    #expect(store.consumePendingJump(for: otherConvo) == nil)
    #expect(store.consumePendingJump(for: blueskyScope) == nil)
    #expect(store.consumePendingJump(for: otherAccount) == nil)

    let consumed = store.consumePendingJump(for: mlsScope)
    #expect(consumed?.messageID == "msg-99")
    #expect(consumed?.seq == 99)
    #expect(consumed?.highlightQuery == "launch")
    #expect(store.consumePendingJump(for: mlsScope) == nil)
  }

  @Test("Account reset clears pending jumps and discards callbacks from previous session")
  func accountResetClearsPendingJumpAndDiscardsStaleCallbacks() async {
    let store = ChatMessageJumpTargetStore()
    let sceneID = UUID()
    let session = ChatTabSessionController(jumpTargetStore: store, sceneID: sceneID)
    let clientA = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let clientB = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let accountA = AppState(userDID: "did:plc:accounta111111111111", client: clientA)
    let accountB = AppState(userDID: "did:plc:accountb222222222222", client: clientB)

    session.syncAcceptedConversations([], appState: accountA)
    let generationA = session.accountSessionGeneration
    let resultA = makeSearchResult(
      accountDID: accountA.userDID,
      messageID: "msg-from-a",
      conversationID: "shared-convo-id",
      isMLS: true,
      query: "launch",
      seq: 42
    )
    let contextA = ChatMessageSelectionContext(
      sceneID: sceneID, accountDID: accountA.userDID, expectedGeneration: generationA
    )

    var selectedIDs: [String] = []
    #expect(session.selectMessageSearchResult(resultA, context: contextA) { selectedIDs.append($0.messageID) })
    #expect(session.resetUnifiedListForCurrentAccountIfNeeded(appState: accountB))
    #expect(session.accountSessionGeneration != generationA)

    let scopeB = ChatMessageJumpScope(
      sceneID: sceneID, accountDID: accountB.userDID, transport: .mls, conversationID: "shared-convo-id"
    )
    let scopeA = ChatMessageJumpScope(
      sceneID: sceneID, accountDID: accountA.userDID, transport: .mls, conversationID: "shared-convo-id"
    )
    #expect(store.consumePendingJump(for: scopeB) == nil)
    #expect(store.consumePendingJump(for: scopeA) == nil)

    // Stale callback from account A's previous session must be discarded.
    #expect(!session.selectMessageSearchResult(resultA, context: contextA) { selectedIDs.append($0.messageID) })
    #expect(selectedIDs == ["msg-from-a"])
    #expect(session.selectedConvoId == nil)

    // Callbacks from an invalidated scene must also be discarded.
    let invalidated = ChatMessageSelectionContext(
      sceneID: sceneID,
      accountDID: accountB.userDID,
      isSceneInvalidated: true,
      expectedGeneration: session.accountSessionGeneration
    )
    let resultB = makeSearchResult(
      accountDID: accountB.userDID, messageID: "msg-from-b", conversationID: "shared-convo-id", isMLS: true,
      query: "hi", seq: 7
    )
    #expect(!session.selectMessageSearchResult(resultB, context: invalidated))
    #expect(store.consumePendingJump(for: scopeB) == nil)
  }

  @Test("Two windows selecting the same conversation keep independent pending jumps")
  func twoWindowsSelectingSameConversationKeepIndependentJumps() {
    let store = ChatMessageJumpTargetStore()
    let sceneOne = UUID()
    let sceneTwo = UUID()
    let sessionOne = ChatTabSessionController(jumpTargetStore: store, sceneID: sceneOne)
    let sessionTwo = ChatTabSessionController(jumpTargetStore: store, sceneID: sceneTwo)
    let accountDID = "did:plc:multiwindow111111111"

    let hitOne = makeSearchResult(
      accountDID: accountDID, messageID: "msg-win-1", conversationID: "convo-shared", isMLS: false,
      query: "window one", seq: 10
    )
    let hitTwo = makeSearchResult(
      accountDID: accountDID, messageID: "msg-win-2", conversationID: "convo-shared", isMLS: false,
      query: "window two", seq: 20
    )

    let ctxOne = ChatMessageSelectionContext(
      sceneID: sceneOne, accountDID: accountDID, expectedGeneration: sessionOne.accountSessionGeneration
    )
    let ctxTwo = ChatMessageSelectionContext(
      sceneID: sceneTwo, accountDID: accountDID, expectedGeneration: sessionTwo.accountSessionGeneration
    )
    #expect(sessionOne.selectMessageSearchResult(hitOne, context: ctxOne))
    #expect(sessionTwo.selectMessageSearchResult(hitTwo, context: ctxTwo))

    let scopeOne = ChatMessageJumpScope(
      sceneID: sceneOne, accountDID: accountDID, transport: .bluesky, conversationID: "convo-shared"
    )
    let scopeTwo = ChatMessageJumpScope(
      sceneID: sceneTwo, accountDID: accountDID, transport: .bluesky, conversationID: "convo-shared"
    )

    let consumedOne = store.consumePendingJump(for: scopeOne)
    #expect(consumedOne?.messageID == "msg-win-1")
    #expect(consumedOne?.seq == 10)
    #expect(consumedOne?.highlightQuery == "window one")
    #expect(store.consumePendingJump(for: scopeOne) == nil)

    let consumedTwo = store.consumePendingJump(for: scopeTwo)
    #expect(consumedTwo?.messageID == "msg-win-2")
    #expect(consumedTwo?.seq == 20)
    #expect(consumedTwo?.highlightQuery == "window two")
    #expect(store.consumePendingJump(for: scopeTwo) == nil)

    store.setPendingJump(for: scopeOne, messageID: "msg-win-1-b", seq: 11, highlightQuery: "q1")
    store.setPendingJump(for: scopeTwo, messageID: "msg-win-2-b", seq: 21, highlightQuery: "q2")
    sessionOne.clearPendingMessageJumps()
    #expect(store.consumePendingJump(for: scopeOne) == nil)
    #expect(store.consumePendingJump(for: scopeTwo)?.messageID == "msg-win-2-b")
  }
}
