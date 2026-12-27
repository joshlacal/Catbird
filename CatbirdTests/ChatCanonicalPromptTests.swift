import CatbirdMLSCore
import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("ChatCanonicalPrompts")
@MainActor
struct ChatCanonicalPromptTests {
  private func makeProfile(
    did: String,
    handle: String,
    displayName: String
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

  private func makeBlueskyConvo(id: String) throws -> ChatBskyConvoDefs.ConvoView {
    let alice = try makeProfile(did: "did:plc:alice", handle: "alice.test", displayName: "Alice")
    let bob = try makeProfile(did: "did:plc:bob", handle: "bob.test", displayName: "Bob")
    return ChatBskyConvoDefs.ConvoView(
      id: id,
      rev: "rev-\(id)",
      members: [alice, bob],
      lastMessage: nil,
      lastReaction: nil,
      muted: false,
      status: .accepted,
      unreadCount: 0,
      kind: nil
    )
  }

  @Test("ChatInboxPrompt exposes canonical copy for Bluesky leave, MLS delete/leave, and status")
  func chatInboxPromptCanonicalCopy() throws {
    let blueskyConvo = try makeBlueskyConvo(id: "convo-prompt")
    let directLeave = ChatInboxPrompt.leaveBluesky(blueskyConvo, isOwnedGroup: false)
    #expect(directLeave.title == "Leave Conversation?")
    #expect(directLeave.confirmButtonTitle == "Leave")
    #expect(directLeave.cancelButtonTitle == "Cancel")
    #expect(directLeave.message.contains("removed from your list"))

    let ownerLeave = ChatInboxPrompt.leaveBluesky(blueskyConvo, isOwnedGroup: true)
    #expect(ownerLeave.title == "Lock & Leave Group?")
    #expect(ownerLeave.confirmButtonTitle == "Lock & Leave")
    #expect(ownerLeave.message.contains("lock this group before leaving"))

    let timestamp = Date(timeIntervalSince1970: 1_730_000_000)
    let mlsConvo = MLSConversationModel(
      conversationID: "11111111-1111-4111-8111-111111111111",
      currentUserDID: "did:plc:alice",
      groupID: Data([1, 2, 3, 4]),
      epoch: 1,
      generation: 0,
      createdAt: timestamp,
      updatedAt: timestamp,
      lastMessageAt: timestamp,
      unreadCount: 0
    )
    let mlsDelete = ChatInboxPrompt.deleteMLSForMe(mlsConvo, targetDID: "did:plc:alice")
    #expect(mlsDelete.title == "Delete Conversation for Me?")
    #expect(mlsDelete.confirmButtonTitle == "Delete for Me")
    #expect(mlsDelete.message.contains("this device only"))

    let mlsLeave = ChatInboxPrompt.leaveMLS(mlsConvo)
    #expect(mlsLeave.title == "Leave Encrypted Conversation?")
    #expect(mlsLeave.confirmButtonTitle == "Leave")
    #expect(mlsLeave.message.contains("stop receiving new encrypted messages"))

    let status = ChatInboxPrompt.status(title: "Encrypted Chat", message: "Setup failed")
    #expect(status.title == "Encrypted Chat")
    #expect(status.message == "Setup failed")
    #expect(status.cancelButtonTitle == "OK")
  }

  @Test("MLS deleteForMePrompt reflects historyBackupEnabled and leaveConversationPrompt exposes canonical copy")
  func mlsCanonicalDeleteAndLeavePrompts() {
    let controller = MLSConversationDetailController(
      conversationId: "11111111-1111-4111-8111-111111111111"
    )

    controller.historyBackupEnabled = false
    let deviceOnlyPrompt = controller.deleteForMePrompt
    #expect(deviceOnlyPrompt.title == "Delete for Me?")
    #expect(deviceOnlyPrompt.message.contains("this device"))
    #expect(deviceOnlyPrompt.confirmButtonTitle == "Delete")
    #expect(deviceOnlyPrompt.cancelButtonTitle == "Cancel")

    controller.historyBackupEnabled = true
    let allDevicesPrompt = controller.deleteForMePrompt
    #expect(allDevicesPrompt.title == "Delete for Me?")
    #expect(allDevicesPrompt.message.contains("all your devices"))

    controller.historyBackupEnabled = nil
    #expect(controller.deleteForMePrompt == allDevicesPrompt)

    let leavePrompt = controller.leaveConversationPrompt
    #expect(leavePrompt.title == "Leave Encrypted Conversation?")
    #expect(leavePrompt.message.contains("stop receiving new encrypted messages"))
    #expect(leavePrompt.confirmButtonTitle == "Leave")
    #expect(leavePrompt.cancelButtonTitle == "Cancel")
  }
}
