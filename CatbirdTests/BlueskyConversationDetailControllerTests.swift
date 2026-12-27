import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("BlueskyConversationDetailController")
@MainActor
struct BlueskyConversationDetailControllerTests {
  private func makeAppState(userDID: String = "did:plc:alice") async -> AppState {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    return AppState(userDID: userDID, client: client)
  }

  private func makeProfile(
    did: String,
    handle: String,
    displayName: String? = nil
  ) throws -> ChatBskyActorDefs.ProfileViewBasic {
    try ChatBskyActorDefs.ProfileViewBasic(
      did: DID(didString: did),
      handle: Handle(handleString: handle),
      displayName: displayName,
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

  private func makeConvo(
    id: String,
    members: [ChatBskyActorDefs.ProfileViewBasic]
  ) -> ChatBskyConvoDefs.ConvoView {
    ChatBskyConvoDefs.ConvoView(
      id: id,
      rev: "rev-\(id)",
      members: members,
      lastMessage: nil,
      lastReaction: nil,
      muted: false,
      status: .accepted,
      unreadCount: 2,
      kind: nil
    )
  }

  @Test("isOtherMemberDeleted uses isDeletedBlueskyChatAccount for direct chats only")
  func isOtherMemberDeletedStandardized() async throws {
    let appState = await makeAppState(userDID: "did:plc:alice")
    let me = try makeProfile(did: "did:plc:alice", handle: "alice.test", displayName: "Alice")
    let deletedPeer = try makeProfile(did: "did:plc:deleted", handle: "missing.invalid")
    let activePeer = try makeProfile(did: "did:plc:bob", handle: "bob.test", displayName: "Bob")

    let deletedDirect = makeConvo(id: "convo-deleted", members: [me, deletedPeer])
    let activeDirect = makeConvo(id: "convo-active", members: [me, activePeer])
    let groupWithDeleted = makeConvo(id: "convo-group", members: [me, deletedPeer, activePeer])
    appState.chatManager.conversations = [deletedDirect, activeDirect, groupWithDeleted]

    let deletedController = BlueskyConversationDetailController(convoId: "convo-deleted")
    #expect(deletedController.isOtherMemberDeleted(in: appState.chatManager, currentUserDID: appState.userDID))
    #expect(!deletedController.showsComposer(in: appState.chatManager, currentUserDID: appState.userDID))
    #expect(
      deletedController.unavailableComposerReason(in: appState.chatManager, currentUserDID: appState.userDID) != nil
    )

    let activeController = BlueskyConversationDetailController(convoId: "convo-active")
    #expect(!activeController.isOtherMemberDeleted(in: appState.chatManager, currentUserDID: appState.userDID))
    #expect(activeController.showsComposer(in: appState.chatManager, currentUserDID: appState.userDID))
    #expect(
      activeController.unavailableComposerReason(in: appState.chatManager, currentUserDID: appState.userDID) == nil
    )

    let groupController = BlueskyConversationDetailController(convoId: "convo-group")
    #expect(!groupController.isOtherMemberDeleted(in: appState.chatManager, currentUserDID: appState.userDID))
  }

  @Test("handleOnAppear routes through conversationViewAppeared without marking read immediately")
  func handleOnAppearDefersReadToChatReadGate() async {
    let appState = await makeAppState(userDID: "did:plc:alice")
    defer { appState.chatManager.stopAllPolling() }

    let controller = BlueskyConversationDetailController(
      convoId: "convo-1",
      settleDelay: .milliseconds(40)
    )
    appState.chatManager.setChatTabConversation("convo-1")

    controller.handleOnAppear(appState: appState, isChatTabSelection: true)

    #expect(controller.dataSource != nil)
    #expect(appState.chatManager.activeConversationId == "convo-1")
    #expect(!controller.isReadEligible)

    controller.handleOnDisappear(appState: appState)
    #expect(!controller.isReadEligible)
  }

  @Test("ChatReadGate settles after delay and cancels if view disappears early")
  func readGateSettleAndCancelBehavior() async throws {
    let appState = await makeAppState(userDID: "did:plc:alice")
    defer { appState.chatManager.stopAllPolling() }

    let controller = BlueskyConversationDetailController(
      convoId: "convo-gate",
      settleDelay: .milliseconds(25)
    )
    controller.ensureDataSource(appState: appState)

    // Leaving before the settle delay cancels eligibility.
    controller.updateReadGate(isOnScreen: true, isAtBottom: true, isSceneActive: true)
    #expect(!controller.isReadEligible)
    controller.handleOnDisappear(appState: appState)
    try await Task.sleep(for: .milliseconds(45))
    #expect(!controller.isReadEligible)

    // Staying on screen through the settle delay marks eligible.
    controller.updateReadGate(isOnScreen: true, isAtBottom: true, isSceneActive: true)
    try await Task.sleep(for: .milliseconds(50))
    #expect(controller.isReadEligible)

    controller.cancelReadGate()
    #expect(!controller.isReadEligible)
  }

  @Test("transcriptOverlayState maps empty, loading, interrupted, and failed states")
  func transcriptOverlayStateMapping() async {
    let appState = await makeAppState(userDID: "did:plc:alice")
    let controller = BlueskyConversationDetailController(convoId: "convo-overlay")

    #expect(controller.transcriptOverlayState == .loading)

    controller.ensureDataSource(appState: appState)
    #expect(controller.transcriptOverlayState == .loading)

    appState.chatManager.setMessageLoadStateForTesting(.loaded, for: "convo-overlay")
    #expect(controller.transcriptOverlayState == .empty)

    appState.chatManager.setMessageLoadStateForTesting(.interrupted, for: "convo-overlay")
    #expect(controller.transcriptOverlayState == .interrupted)

    appState.chatManager.setMessageLoadStateForTesting(
      .failed(ChatManager.ChatError.networkError(code: 503)),
      for: "convo-overlay"
    )
    if case .failed(let message) = controller.transcriptOverlayState {
      #expect(!message.isEmpty)
    } else {
      Issue.record("Expected .failed overlay state")
    }
  }

  @Test("Delete message alert tracks pending message ID and resets on cancel or confirm")
  func deleteMessageAlertLifecycle() async {
    let appState = await makeAppState(userDID: "did:plc:alice")
    let controller = BlueskyConversationDetailController(convoId: "convo-del")

    controller.requestDeleteMessage(id: "msg-123")
    #expect(controller.showingDeleteAlert)
    #expect(controller.messageToDelete == "msg-123")

    controller.cancelDeleteMessage()
    #expect(!controller.showingDeleteAlert)
    #expect(controller.messageToDelete == nil)

    controller.requestDeleteMessage(id: "msg-456")
    await controller.confirmDeleteMessage(appState: appState)
    #expect(!controller.showingDeleteAlert)
    #expect(controller.messageToDelete == nil)
  }

  @Test("Canonical deleteMessagePrompt provides consistent title, body, and button labels")
  func deleteMessagePromptCopy() {
    let controller = BlueskyConversationDetailController(convoId: "convo-del")
    let prompt = controller.deleteMessagePrompt

    #expect(prompt.title == String(localized: "Delete for Me?", comment: "Alert title confirming local message delete"))
    #expect(prompt.message.contains("removed for you"))
    #expect(
      prompt.confirmButtonTitle
        == String(localized: "Delete", comment: "Destructive action confirming local message deletion")
    )
    #expect(
      prompt.cancelButtonTitle
        == String(localized: "Cancel", comment: "Cancel action dismissing local message deletion alert")
    )
  }
}
