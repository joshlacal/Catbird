import Foundation
import Petrel
import Testing

@testable import Catbird

@MainActor
@Suite("Bluesky group chat and request inbox")
struct BlueskyChatParityTests {
  @Test("Request pages preserve direction and discard duplicates across boundaries")
  func mixedRequestPages() async throws {
    typealias Item = ChatBskyConvoListConvoRequests.OutputRequestsUnion
    let direct = Item.chatBskyConvoDefsConvoView(
      .init(id: "dm", rev: "r1", members: [], muted: false, status: .request, unreadCount: 4)
    )
    let owner = try ChatBskyActorDefs.ProfileViewBasic(
      did: DID(didString: "did:plc:owner"), handle: Handle(handleString: "owner.test")
    )
    let outgoing = Item.chatBskyGroupDefsJoinRequestConvoView(
      .init(
        convoId: "group", name: "Group", owner: owner, memberCount: 9, memberLimit: 100,
        viewer: .init()
      )
    )
    var cursors: [String?] = []
    let pages: [Item] = try await BlueskyChatPages.collect { cursor in
      cursors.append(cursor)
      if cursor == nil { return ([direct], "second") }
      if cursor == "second" { return ([], "third") }
      return ([direct, outgoing, outgoing], nil)
    }
    let snapshot = BlueskyRequestSnapshot(pages)
    #expect(cursors == [nil, "second", "third"])
    #expect(snapshot.incoming.map(\.id) == ["dm"])
    #expect(snapshot.outgoing.map(\.convoId) == ["group"])
  }

  @Test("Inbox updates replace request previews and read state while preserving off-page requests")
  func refreshExistingRequests() throws {
    let manager = ChatManager()
    let sender = ChatBskyConvoDefs.MessageViewSender(did: try DID(didString: "did:plc:sender"))
    func request(_ id: String, text: String = "Hello", unread: Int = 1) -> ChatBskyConvoDefs.ConvoView {
      let message = ChatBskyConvoDefs.MessageView(
        id: text, rev: "r1", text: text, sender: sender, sentAt: ATProtocolDate(date: Date()))
      return .init(
        id: id, rev: "r1", members: [], lastMessage: .chatBskyConvoDefsMessageView(message),
        muted: false, status: .request, unreadCount: unread)
    }

    let offPage = request("off-page", unread: 0)
    let original = request("dm")
    manager.applyRequestSnapshot(
      BlueskyRequestSnapshot([
        .chatBskyConvoDefsConvoView(offPage), .chatBskyConvoDefsConvoView(original)
      ]))

    let read = request("dm", unread: 0)
    manager.conversations = [read]
    manager.updateConversationsByStatus()
    #expect(manager.messageRequests == [offPage, read])
    #expect(manager.unreadMessageRequestsCount == 0)

    let reply = request("dm", text: "Another message")
    let newRequest = request("new")
    manager.conversations = [newRequest, reply]
    manager.updateConversationsByStatus()
    manager.updateConversationsByStatus()
    #expect(manager.messageRequests == [newRequest, offPage, reply])
    #expect(manager.unreadMessageRequestsCount == 2)

    manager.conversations = [.init(id: "dm", rev: "r2", members: [], muted: false, status: .accepted, unreadCount: 0)]
    manager.updateConversationsByStatus()
    #expect(manager.messageRequests == [newRequest, offPage])
    #expect(manager.acceptedConversations.map(\.id) == ["dm"])
  }

  @Test("A cached inbox page cannot undo a read snapshot")
  func preserveReadSnapshot() {
    let manager = ChatManager()
    manager.conversations = [.init(id: "dm", rev: "r1", members: [], muted: false, status: .request, unreadCount: 1)]
    let read = ChatBskyConvoDefs.ConvoView(
      id: "dm", rev: "r1", members: [], muted: false, status: .request, unreadCount: 0)
    manager.applyRequestSnapshot(BlueskyRequestSnapshot([.chatBskyConvoDefsConvoView(read)]))
    manager.updateConversationsByStatus()
    #expect(manager.messageRequests == [read])
    #expect(manager.unreadMessageRequestsCount == 0)
  }

  @Test("Cyclic cursors fail without presenting a partial roster")
  func cyclicCursorFails() async {
    var calls = 0
    do {
      let _: [Int] = try await BlueskyChatPages.collect { _ in
        calls += 1
        return ([calls], "repeated")
      }
      Issue.record("A cycle must not succeed")
    } catch GroupAdminError.emptyResponse {
      #expect(calls == 2)
    } catch {
      Issue.record("Wrong error for a cursor cycle")
    }
  }

  @Test("The tab counts conversations, with a single attention badge for requests alone")
  func serverUnreadCounts() {
    func badge(_ accepted: Int, _ requests: Int) -> Int {
      BlueskyRequestSnapshot.badge(for: .init(unreadAcceptedConvos: accepted, unreadRequestConvos: requests))
    }
    #expect(badge(0, 0) == 0)
    #expect(badge(0, 7) == 1)
    #expect(badge(8, 3) == 8)
    #expect(badge(100, 100) == 100)
  }

  @Test("Suspended accounts cannot fetch a roster or alter a link")
  func accountSuspension() async {
    let manager = ChatManager()
    await manager.suspendForAccountSwitch()
    do {
      _ = try await manager.conversationMembers(convoId: "group")
      Issue.record("A suspended account cannot fetch a roster")
    } catch {
      #expect(error is CancellationError)
    }
    do {
      _ = try await manager.editJoinLink(convoId: "group", requireApproval: true)
      Issue.record("A suspended account cannot edit an invite")
    } catch {
      #expect(error is CancellationError)
    }
    #expect(await manager.loadMessageRequests() == false)
    #expect(await manager.markBlueskyRequestsRead() == false)
  }

  #if DEBUG
    @Test("Incoming bulk actions leave encrypted chats and outgoing join requests intact")
    func sentGroupRequestsAreSeparate() async throws {
      let store = FixtureMessageRequestsStore(empty: false)
      let sent = try #require(store.outgoingJoinRequests.first)
      let encrypted = store.encryptedRequests.map(\.id)
      await store.markBlueskyRequestsRead()
      #expect(!store.hasUnreadBlueskyRequests)
      await store.declineAllBluesky()
      #expect(store.blueskyRequests.isEmpty)
      #expect(store.outgoingJoinRequests.map(\.convoId) == [sent.convoId])
      await store.withdrawJoinRequest(convoID: sent.convoId)
      #expect(store.outgoingJoinRequests.isEmpty)
      #expect(store.encryptedRequests.map(\.id) == encrypted)
    }
  #endif
}
