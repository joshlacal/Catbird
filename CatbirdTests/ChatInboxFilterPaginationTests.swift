import CatbirdMLSCore
import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Chat inbox filter pagination & empty state")
@MainActor
struct ChatInboxFilterPaginationTests {
  private struct ListConvosPagePayload: Encodable {
    let cursor: String?
    let convos: [ChatBskyConvoDefs.ConvoView]
  }

  private let listConvosPath = "/xrpc/chat.bsky.convo.listConvos"
  private let getUnreadCountsPath = "/xrpc/chat.bsky.convo.getUnreadCounts"

  @Test("Unread filter keeps loading pages and defers All Caught Up while a cursor remains")
  func unreadFilterLoadsMoreAndDefersEmptyStateWhileCursorRemains() async throws {
    try await withStubbedChat { appState, server in
      let session = ChatTabSessionController()
      let readConvo = try makeBlueskyConvo(id: "convo-read", meDID: appState.userDID, unreadCount: 0)
      let unreadConvo = try makeBlueskyConvo(id: "convo-unread", meDID: appState.userDID, unreadCount: 2)

      server.answer(listConvosPath, with: try encodePage(cursor: "page-2", convos: [readConvo]))
      await appState.chatManager.loadConversations(refresh: true)
      session.syncAcceptedConversations(appState.chatManager.acceptedConversations, appState: appState)
      session.activeFilter = .unread

      #expect(session.shouldShowPagination(for: appState.chatManager))
      #expect(!session.shouldShowFilteredEmpty(for: appState.chatManager))

      server.answer(listConvosPath, with: try encodePage(cursor: "page-3", convos: [unreadConvo]))
      await session.loadNextBlueskyPage(for: appState.chatManager)
      session.syncAcceptedConversations(appState.chatManager.acceptedConversations, appState: appState)

      #expect(listConvosRequestCount(on: server) == 2)
      #expect(session.filteredPartitions().unpinned.map(\.id) == ["convo-unread"])
      #expect(session.shouldShowPagination(for: appState.chatManager))
      #expect(!session.shouldShowFilteredEmpty(for: appState.chatManager))
    }
  }

  @Test("Unread filter shows All Caught Up once the last page finishes with no unread chats")
  func unreadFilterShowsEmptyStateWhenCursorExhausted() async throws {
    try await withStubbedChat { appState, server in
      let session = ChatTabSessionController()
      let firstRead = try makeBlueskyConvo(id: "read-1", meDID: appState.userDID, unreadCount: 0)
      let secondRead = try makeBlueskyConvo(id: "read-2", meDID: appState.userDID, unreadCount: 0)

      server.answer(listConvosPath, with: try encodePage(cursor: "page-2", convos: [firstRead]))
      await appState.chatManager.loadConversations(refresh: true)
      session.syncAcceptedConversations(appState.chatManager.acceptedConversations, appState: appState)
      session.activeFilter = .unread

      #expect(session.shouldShowPagination(for: appState.chatManager))
      #expect(!session.shouldShowFilteredEmpty(for: appState.chatManager))

      server.answer(listConvosPath, with: try encodePage(cursor: nil, convos: [secondRead]))
      await session.loadNextBlueskyPage(for: appState.chatManager)
      session.syncAcceptedConversations(appState.chatManager.acceptedConversations, appState: appState)

      #expect(listConvosRequestCount(on: server) == 2)
      #expect(!session.shouldShowPagination(for: appState.chatManager))
      #expect(session.shouldShowFilteredEmpty(for: appState.chatManager))
    }
  }

  @Test("Bluesky filter loads more and defers No Bluesky Chats while a cursor remains")
  func blueskyFilterLoadsMoreAndDefersEmptyStateWhileCursorRemains() async throws {
    try await withStubbedChat { appState, server in
      let session = ChatTabSessionController()

      server.answer(listConvosPath, with: try encodePage(cursor: "page-2", convos: []))
      await appState.chatManager.loadConversations(refresh: true)
      session.syncAcceptedConversations(appState.chatManager.acceptedConversations, appState: appState)
      // The first sync binds the account and clears encrypted state, so set it afterwards.
      session.coordinator.mlsEnabled = true
      var mlsState = MLSConversationListState()
      mlsState.conversations = [makeMLSConvo(id: "mls-1", meDID: appState.userDID, title: "Encrypted Room")]
      session.coordinator.mlsState = mlsState
      session.activeFilter = .bluesky

      #expect(session.shouldShowPagination(for: appState.chatManager))
      #expect(!session.shouldShowFilteredEmpty(for: appState.chatManager))

      let blueskyConvo = try makeBlueskyConvo(id: "bsky-1", meDID: appState.userDID)
      server.answer(listConvosPath, with: try encodePage(cursor: "page-3", convos: [blueskyConvo]))
      await session.loadNextBlueskyPage(for: appState.chatManager)
      session.syncAcceptedConversations(appState.chatManager.acceptedConversations, appState: appState)

      #expect(listConvosRequestCount(on: server) == 2)
      #expect(session.filteredPartitions().unpinned.map(\.id) == ["bsky-1"])
      #expect(session.shouldShowPagination(for: appState.chatManager))
      #expect(!session.shouldShowFilteredEmpty(for: appState.chatManager))
    }
  }

  @Test("Encrypted filter does not load Bluesky pages even when a cursor is present")
  func encryptedFilterDoesNotLoadBlueskyPagesWithCursorPresent() async throws {
    try await withStubbedChat { appState, server in
      let session = ChatTabSessionController()
      let blueskyConvo = try makeBlueskyConvo(id: "bsky-1", meDID: appState.userDID)

      server.answer(listConvosPath, with: try encodePage(cursor: "page-2", convos: [blueskyConvo]))
      await appState.chatManager.loadConversations(refresh: true)
      session.syncAcceptedConversations(appState.chatManager.acceptedConversations, appState: appState)
      // The first sync binds the account and clears encrypted state, so set it afterwards.
      session.coordinator.mlsEnabled = true
      session.activeFilter = .encrypted

      #expect(!session.shouldShowPagination(for: appState.chatManager))
      #expect(session.shouldShowFilteredEmpty(for: appState.chatManager))

      await session.loadNextBlueskyPage(for: appState.chatManager)
      #expect(listConvosRequestCount(on: server) == 1)
    }
  }

  @Test("Single pagination start follows several unmatched pages to the end across post-cursor waits")
  func singleStartFollowsMultipleUnmatchedPagesToEndWithPostCursorWait() async throws {
    try await withStubbedChat { appState, server in
      defer { server.releaseHeldPages() }
      let session = ChatTabSessionController()
      let firstRead = try makeBlueskyConvo(id: "read-1", meDID: appState.userDID, unreadCount: 0)
      let secondRead = try makeBlueskyConvo(id: "read-2", meDID: appState.userDID, unreadCount: 0)
      let thirdRead = try makeBlueskyConvo(id: "read-3", meDID: appState.userDID, unreadCount: 0)
      let fourthRead = try makeBlueskyConvo(id: "read-4", meDID: appState.userDID, unreadCount: 0)

      server.answer(listConvosPath, with: try encodePage(cursor: "page-2", convos: [firstRead]))
      await appState.chatManager.loadConversations(refresh: true)
      session.syncAcceptedConversations(appState.chatManager.acceptedConversations, appState: appState)
      session.activeFilter = .unread

      // Hold getUnreadCounts so ChatManager.loadConversations pauses after updating conversationsCursor.
      server.holdRequests(for: getUnreadCountsPath)
      server.answer(listConvosPath, with: try encodePage(cursor: "page-3", convos: [secondRead]))

      let paginationTask = Task {
        await session.loadNextBlueskyPage(for: appState.chatManager)
      }

      try await waitUntil {
        appState.chatManager.conversationsCursor == "page-3" && server.heldRequestCount == 1
      }
      #expect(session.isLoadingNextBlueskyPage)
      #expect(!session.shouldShowFilteredEmpty(for: appState.chatManager))
      // A redundant trigger while the cursor has already changed must not break or duplicate the run.
      await session.loadNextBlueskyPage(for: appState.chatManager)
      #expect(listConvosRequestCount(on: server) == 2)

      server.answer(listConvosPath, with: try encodePage(cursor: "page-4", convos: [thirdRead]))
      server.releaseHeldPages()
      try await waitUntil {
        appState.chatManager.conversationsCursor == "page-4" && server.heldRequestCount == 2
      }
      #expect(session.isLoadingNextBlueskyPage)

      server.answer(listConvosPath, with: try encodePage(cursor: nil, convos: [fourthRead]))
      server.releaseHeldPages()
      try await waitUntil {
        appState.chatManager.conversationsCursor == nil && server.heldRequestCount == 3
      }
      server.releaseHeldPages()

      await paginationTask.value

      #expect(listConvosRequestCount(on: server) == 4)
      #expect(appState.chatManager.conversationsCursor == nil)
      #expect(!session.isLoadingNextBlueskyPage)
      #expect(!session.shouldShowPagination(for: appState.chatManager))
      #expect(!session.shouldShowPaginationFailure(for: appState.chatManager))
      #expect(session.shouldShowFilteredEmpty(for: appState.chatManager))
    }
  }

  @Test("Failed pagination stops retrying, keeps empty state hidden while cursor remains, and supports Try Again")
  func failedPaginationStopsRetryingAndShowsRetryState() async throws {
    try await withStubbedChat { appState, server in
      let session = ChatTabSessionController()
      let readConvo = try makeBlueskyConvo(id: "read-1", meDID: appState.userDID, unreadCount: 0)
      let secondRead = try makeBlueskyConvo(id: "read-2", meDID: appState.userDID, unreadCount: 0)

      server.answer(listConvosPath, with: try encodePage(cursor: "page-2", convos: [readConvo]))
      await appState.chatManager.loadConversations(refresh: true)
      session.syncAcceptedConversations(appState.chatManager.acceptedConversations, appState: appState)
      // The first sync binds the account and clears encrypted state, so set it afterwards.
      session.coordinator.mlsEnabled = true
      session.activeFilter = .unread

      #expect(session.shouldShowPagination(for: appState.chatManager))
      #expect(!session.shouldShowPaginationFailure(for: appState.chatManager))
      #expect(!session.shouldShowFilteredEmpty(for: appState.chatManager))

      // Fail the next page request while the cursor stays non-nil.
      server.answer(listConvosPath, with: nil)
      await session.loadNextBlueskyPage(for: appState.chatManager)

      #expect(listConvosRequestCount(on: server) == 2)
      #expect(appState.chatManager.conversationsCursor == "page-2")
      #expect(appState.chatManager.lastConversationsLoadFailed)
      #expect(!session.shouldShowPagination(for: appState.chatManager))
      #expect(session.shouldShowPaginationFailure(for: appState.chatManager))
      #expect(!session.shouldShowFilteredEmpty(for: appState.chatManager))

      // Calling loadNextBlueskyPage again must not retry in a loop.
      await session.loadNextBlueskyPage(for: appState.chatManager)
      #expect(listConvosRequestCount(on: server) == 2)

      // Retry remains available on other Bluesky-paginated filters, and hidden on Encrypted.
      session.activeFilter = .all
      #expect(session.shouldShowPaginationFailure(for: appState.chatManager))
      session.activeFilter = .encrypted
      #expect(!session.shouldShowPaginationFailure(for: appState.chatManager))
      session.activeFilter = .unread

      // Try Again clears the stop, loads the remaining page, and shows the empty state once cursor is nil.
      server.answer(listConvosPath, with: try encodePage(cursor: nil, convos: [secondRead]))
      await session.retryBlueskyPagination(for: appState.chatManager)

      #expect(listConvosRequestCount(on: server) == 3)
      #expect(appState.chatManager.conversationsCursor == nil)
      #expect(!appState.chatManager.lastConversationsLoadFailed)
      #expect(!session.shouldShowPagination(for: appState.chatManager))
      #expect(!session.shouldShowPaginationFailure(for: appState.chatManager))
      #expect(session.shouldShowFilteredEmpty(for: appState.chatManager))
    }
  }

  @Test("Switching filter while a page request is held continues paging for the new filter")
  func changingFilterWhilePageRequestIsHeldContinuesPagingForNewFilter() async throws {
    try await withStubbedChat { appState, server in
      defer { server.releaseHeldPages() }
      let session = ChatTabSessionController()
      let firstRead = try makeBlueskyConvo(id: "read-1", meDID: appState.userDID, unreadCount: 0)
      let secondRead = try makeBlueskyConvo(id: "read-2", meDID: appState.userDID, unreadCount: 0)

      server.answer(listConvosPath, with: try encodePage(cursor: "page-2", convos: [firstRead]))
      await appState.chatManager.loadConversations(refresh: true)
      session.syncAcceptedConversations(appState.chatManager.acceptedConversations, appState: appState)
      // The first sync binds the account and clears encrypted state, so set it afterwards.
      session.coordinator.mlsEnabled = true
      session.activeFilter = .unread

      server.holdRequests(for: listConvosPath)
      server.answer(listConvosPath, with: try encodePage(cursor: "page-3", convos: [secondRead]))

      let unreadTask = Task {
        await session.loadNextBlueskyPage(for: appState.chatManager)
      }
      try await waitUntil { server.heldRequestCount == 1 }
      #expect(session.isLoadingNextBlueskyPage)
      #expect(session.shouldShowPagination(for: appState.chatManager))

      // Mirror SwiftUI `.task(id: session.effectiveFilter)` switching from Unread to Bluesky mid-load.
      session.activeFilter = .bluesky
      #expect(session.shouldShowPagination(for: appState.chatManager))
      unreadTask.cancel()
      let blueskyTask = Task {
        await session.loadNextBlueskyPage(for: appState.chatManager)
      }

      try await waitUntil {
        server.cancelledHeldRequestCount == 1 && server.heldRequestCount == 2
      }
      #expect(session.isLoadingNextBlueskyPage)
      #expect(session.shouldShowPagination(for: appState.chatManager))
      #expect(!session.shouldShowFilteredEmpty(for: appState.chatManager))

      server.releaseHeldPages()
      await unreadTask.value
      await blueskyTask.value

      #expect(session.filteredPartitions().unpinned.map(\.id) == ["read-1", "read-2"])
      #expect(appState.chatManager.conversationsCursor == "page-3")
      #expect(!session.isLoadingNextBlueskyPage)
      #expect(session.shouldShowPagination(for: appState.chatManager))
      #expect(!session.shouldShowPaginationFailure(for: appState.chatManager))
      #expect(!session.shouldShowFilteredEmpty(for: appState.chatManager))
    }
  }
}

extension ChatInboxFilterPaginationTests {
  private func makeProfile(did: String, handle: String, name: String) throws -> ChatBskyActorDefs.ProfileViewBasic {
    try ChatBskyActorDefs.ProfileViewBasic(
      did: DID(didString: did),
      handle: Handle(handleString: handle),
      displayName: name,
      avatar: nil,
      associated: nil,
      viewer: nil,
      labels: nil,
      createdAt: nil,
      chatDisabled: nil,
      verification: nil,
      kind: nil
    )
  }

  private func makeBlueskyConvo(
    id: String,
    meDID: String = "did:plc:alice11111111111111",
    unreadCount: Int = 0
  ) throws -> ChatBskyConvoDefs.ConvoView {
    let currentUser = try makeProfile(did: meDID, handle: "alice.test", name: "Alice")
    let peer = try makeProfile(did: "did:plc:peer\(id)", handle: "\(id).test", name: "Peer \(id)")
    return ChatBskyConvoDefs.ConvoView(
      id: id,
      rev: "rev-\(id)",
      members: [currentUser, peer],
      lastMessage: nil,
      lastReaction: nil,
      muted: false,
      status: .accepted,
      unreadCount: unreadCount,
      kind: nil
    )
  }

  private func makeMLSConvo(
    id: String,
    meDID: String = "did:plc:alice11111111111111",
    title: String
  ) -> MLSConversationModel {
    MLSConversationModel(
      conversationID: id,
      currentUserDID: meDID,
      groupID: Data([0x01, 0x02]),
      title: title,
      lastMessageAt: Date()
    )
  }

  private func encodePage(cursor: String?, convos: [ChatBskyConvoDefs.ConvoView]) throws -> String {
    let data = try JSONEncoder().encode(ListConvosPagePayload(cursor: cursor, convos: convos))
    return try #require(String(bytes: data, encoding: .utf8))
  }

  private func listConvosRequestCount(on server: ProfileSectionStubServer) -> Int {
    server.otherRequests.filter { $0 == listConvosPath }.count
  }

  private func waitUntil(
    timeout: Duration = .seconds(5),
    _ condition: () -> Bool
  ) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
      if ContinuousClock.now >= deadline {
        Issue.record("Timed out waiting for pagination state")
        return
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  private func withStubbedChat(
    _ check: (AppState, ProfileSectionStubServer) async throws -> Void
  ) async throws {
    let server = ProfileSectionStubProtocol.makeServer()
    defer { ProfileSectionStubProtocol.release(server) }
    let client = try await ModerationStateNetworkHook.withProtocol(ProfileSectionStubProtocol.self) {
      await ATProtoClient(baseURL: server.baseURL)
    }
    let appState = AppState(userDID: "did:plc:alice11111111111111", client: client)
    defer { appState.cleanup() }
    try await check(appState, server)
  }
}
