import CatbirdMLSCore
import Foundation
import Testing
import UserNotifications

@testable import Catbird

/// Encrypted chat payloads must read as words in notification banners and chat request
/// previews, never as the payload JSON the engine hands those surfaces.
@Suite("Encrypted Chat Payload Previews")
struct MLSChatPayloadPreviewTests {
  private static let accountDID = "did:plc:payloadpreview01"

  // MARK: Notification bodies

  @Test("A reaction push reads as a reaction, not JSON")
  func reactionReadsAsWords() {
    let body = #"{"backupPolicy":1,"messageType":"reaction","reaction":{"action":"add","emoji":"❤️","messageId":"b0b00000-0000-4000-8000-000000000001"},"version":1}"#
    #expect(MLSChatPayloadPreview.notificationBody(forEngineBody: body) == .visible("Reacted ❤️ to a message"))
  }

  @Test("A reaction with no action is treated as added")
  func reactionWithoutActionIsAdded() {
    let body = #"{"messageType":"reaction","reaction":{"emoji":"👍","messageId":"m1"},"version":1}"#
    #expect(MLSChatPayloadPreview.notificationBody(forEngineBody: body) == .visible("Reacted 👍 to a message"))
  }

  @Test("Removed or malformed reactions are not announced")
  func removedReactionIsSilent() {
    let removed = #"{"messageType":"reaction","reaction":{"action":"remove","emoji":"❤️","messageId":"m1"},"version":1}"#
    let noEmoji = #"{"messageType":"reaction","reaction":{"action":"add","messageId":"m1"},"version":1}"#
    let noReaction = #"{"messageType":"reaction","version":1}"#
    #expect(MLSChatPayloadPreview.notificationBody(forEngineBody: removed) == .silent)
    #expect(MLSChatPayloadPreview.notificationBody(forEngineBody: noEmoji) == .silent)
    #expect(MLSChatPayloadPreview.notificationBody(forEngineBody: noReaction) == .silent)
  }

  @Test(
    "Control messages are not announced",
    arguments: [
      #"{"edit":{"newText":"fixed","targetMessageId":"m1"},"messageType":"edit","version":1}"#,
      #"{"messageType":"readReceipt","version":1}"#,
      #"{"deliveryAck":{"messageId":"m1"},"messageType":"deliveryAck","version":1}"#,
      #"{"messageType":"recoveryRequest","recoveryRequest":{"epoch":2,"messageId":"m1","sequenceNumber":4},"version":1}"#,
      #"{"messageType":"typing","version":1}"#,
      #"{"backupPolicy":1,"historyBackupChange":false,"messageType":"system","noBackup":true,"version":1}"#,
      #"{"messageType":"somethingNewer","version":2}"#,
    ]
  )
  func controlMessagesAreSilent(body: String) {
    #expect(MLSChatPayloadPreview.notificationBody(forEngineBody: body) == .silent)
  }

  @Test("Text the engine already extracted is shown as it is")
  func extractedTextIsShown() {
    #expect(MLSChatPayloadPreview.notificationBody(forEngineBody: "See you at six") == .visible("See you at six"))
    #expect(MLSChatPayloadPreview.notificationBody(forEngineBody: "👋") == .visible("👋"))
    // A person may type braces; without a messageType it is their text.
    #expect(MLSChatPayloadPreview.notificationBody(forEngineBody: #"{"a": 1}"#) == .visible(#"{"a": 1}"#))
  }

  @Test("A text payload with no words describes its attachment")
  func attachmentOnlyMessages() {
    let photo = #"{"embed":{"data":{"cid":"bafy"},"type":"image"},"messageType":"text","text":"","version":1}"#
    let voice = #"{"embed":{"data":{},"type":"audio"},"messageType":"text","version":1}"#
    let invite = #"{"embed":{"data":{},"type":"groupInvitation"},"messageType":"text","version":1}"#
    let empty = #"{"messageType":"text","version":1}"#
    #expect(MLSChatPayloadPreview.notificationBody(forEngineBody: photo) == .visible("Sent a photo"))
    #expect(MLSChatPayloadPreview.notificationBody(forEngineBody: voice) == .visible("Sent a voice message"))
    #expect(MLSChatPayloadPreview.notificationBody(forEngineBody: invite) == .visible("Sent a group invitation"))
    #expect(MLSChatPayloadPreview.notificationBody(forEngineBody: empty) == .visible("Sent a message"))
    #expect(MLSChatPayloadPreview.notificationBody(forEngineBody: "   ") == .visible("Sent a message"))
  }

  @Test("Admin changes read as a settings update")
  func adminChanges() {
    let body = #"{"messageType":"adminAction","version":1}"#
    #expect(MLSChatPayloadPreview.notificationBody(forEngineBody: body) == .visible("Group settings updated"))
  }

  // MARK: Chat request previews

  @Test("A request opening frame shows its text")
  func requestOpeningFrame() {
    #expect(MLSChatPayloadPreview.requestPreviewText(payloadJSON: #"{"text":"👋"}"#) == "👋")
    #expect(
      MLSChatPayloadPreview.requestPreviewText(
        payloadJSON: #"{"backupPolicy":1,"messageType":"text","text":"Hey, it's Robin","version":1}"#
      ) == "Hey, it's Robin"
    )
    #expect(MLSChatPayloadPreview.requestPreviewText(payloadJSON: "plain hello") == "plain hello")
  }

  @Test("A request with nothing to read has no preview")
  func requestWithoutText() {
    #expect(MLSChatPayloadPreview.requestPreviewText(payloadJSON: "") == nil)
    #expect(MLSChatPayloadPreview.requestPreviewText(payloadJSON: "{}") == nil)
    #expect(MLSChatPayloadPreview.requestPreviewText(payloadJSON: #"{"text":"  "}"#) == nil)
    #expect(MLSChatPayloadPreview.requestPreviewText(payloadJSON: #"{"messageType":"readReceipt","version":1}"#) == nil)
  }

  @Test("A request that opens with a photo says so")
  func requestWithPhoto() {
    let payload = #"{"embed":{"data":{},"type":"image"},"messageType":"text","version":1}"#
    #expect(MLSChatPayloadPreview.requestPreviewText(payloadJSON: payload) == "Sent a photo")
  }

  // MARK: Notification Service Extension

  private func wake(recipientHash: String) -> PushWakePayload {
    PushWakePayload(
      kind: "applicationMessage",
      conversationId: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
      generation: 0,
      entrySeq: 9,
      messageId: "msg-9",
      recipientAccountHash: recipientHash,
      fetchRequired: false,
      senderDid: nil,
      inlineCiphertext: Data([0x01])
    )
  }

  private func preview(conversationID: String, body: String) -> NotificationPreview {
    NotificationPreview(
      messageId: "b0b00000-0000-4000-8000-000000000020",
      conversationId: conversationID,
      senderDid: "did:plc:payloadsender01",
      senderDisplayName: "Robin",
      groupTitle: nil,
      body: body,
      epoch: 3,
      seq: 9,
      fromCache: false,
      fallbackGeneric: false,
      darwinNotificationName: MLSAppGroupStorage.nseDidCommitDarwinNotification,
      receiptVerified: true,
      isOwnSiblingSender: false
    )
  }

  @Test("The extension shows a reaction in words")
  func extensionShowsReactionInWords() throws {
    let hash = try MLSAppGroupStorage.accountDidHash(for: Self.accountDID)
    let wake = wake(recipientHash: hash)
    let preview = preview(
      conversationID: wake.conversationId,
      body: #"{"backupPolicy":1,"messageType":"reaction","reaction":{"action":"add","emoji":"❤️","messageId":"m1"},"version":1}"#
    )

    let shown = NotificationService.buildCommunicationNotification(
      base: UNMutableNotificationContent(),
      preview: preview,
      wake: wake,
      recipientAccountDID: Self.accountDID
    )
    #expect(shown.title == "Robin")
    #expect(shown.body == "Reacted ❤️ to a message")
    #expect(shown.sound == PushNotificationSound.message.notificationSound)
    #expect(NotificationService.presentsAsIncomingMessage(
      preview: preview, wake: wake, recipientAccountDID: Self.accountDID))
  }

  @Test("The extension quiets an edit instead of showing its JSON")
  func extensionQuietsControlMessage() throws {
    let hash = try MLSAppGroupStorage.accountDidHash(for: Self.accountDID)
    let wake = wake(recipientHash: hash)
    let preview = preview(
      conversationID: wake.conversationId,
      body: #"{"edit":{"newText":"fixed","targetMessageId":"m1"},"messageType":"edit","version":1}"#
    )

    let quieted = NotificationService.buildCommunicationNotification(
      base: UNMutableNotificationContent(),
      preview: preview,
      wake: wake,
      recipientAccountDID: Self.accountDID,
      hasFilteringEntitlement: false
    )
    #expect(!quieted.body.contains("{"))
    #expect(quieted.sound == nil)
    #expect(quieted.interruptionLevel == .passive)
    #expect(quieted.userInfo["suppressedForControlMessage"] as? Bool == true)
    #expect(!NotificationService.presentsAsIncomingMessage(
      preview: preview, wake: wake, recipientAccountDID: Self.accountDID))

    let dropped = NotificationService.buildCommunicationNotification(
      base: UNMutableNotificationContent(),
      preview: preview,
      wake: wake,
      recipientAccountDID: Self.accountDID,
      hasFilteringEntitlement: true
    )
    #expect(dropped.body.isEmpty)
  }
}
