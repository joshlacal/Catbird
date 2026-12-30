import CatbirdMLSCore
import Foundation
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

  @Test("Jump target store hands off and consumes matching conversation targets once")
  @MainActor
  func jumpTargetStoreLifecycle() {
    let store = ChatMessageJumpTargetStore.shared
    store.clear()
    let revisionBefore = store.revision

    store.setPendingJump(
      conversationID: "convo-42",
      messageID: "msg-99",
      seq: 99,
      highlightQuery: "launch"
    )
    #expect(store.revision == revisionBefore &+ 1)
    #expect(store.consumePendingJump(for: "other-convo") == nil)

    let consumed = store.consumePendingJump(for: "convo-42")
    #expect(consumed?.messageID == "msg-99")
    #expect(consumed?.seq == 99)
    #expect(consumed?.highlightQuery == "launch")
    #expect(store.consumePendingJump(for: "convo-42") == nil)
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
