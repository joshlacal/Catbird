import CatbirdMLSCore
import Foundation
import Testing
import UserNotifications

@testable import Catbird

/// Every spelling of the control wake that the gateway or an older client has used.
private let controlWakeSpellings = ["controlTransition", "control_transition", "control-transition"]

/// A group change with no message in it (a commit that adds a device, a leaf recovery) still
/// wakes the members' phones, but the Notification Service Extension must never announce it as
/// a new encrypted message.
@Suite("Control Transition Wake Notifications")
struct ControlTransitionWakeNotificationTests {
  private static let accountDID = "did:plc:previewaccount01"
  private static let conversationId = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"

  @Test("Every spelling of the control wake is recognised", arguments: controlWakeSpellings)
  func recognisesControlWake(kind: String) throws {
    let wake = try controlWake(kind: kind)
    #expect(NotificationService.isControlOnlyWake(wake))
  }

  @Test("A decrypted or undecryptable control wake is delivered quietly", arguments: controlWakeSpellings)
  func decryptedControlWakeIsQuiet(kind: String) throws {
    let wake = try controlWake(kind: kind)
    // The engine could not render it (the case seen when a restored account added its new
    // device to every group), and when it could.
    for candidate in [
      preview(fallbackGeneric: true),
      preview(groupTitle: "Weekend")
    ] {
      let content = NotificationService.buildCommunicationNotification(
        base: UNMutableNotificationContent(), preview: candidate, wake: wake,
        recipientAccountDID: Self.accountDID)
      #expect(content.body == "Encrypted chat updated", "\(kind)")
      #expect(content.body != MLSPushExtensionProcessor.genericFallbackBody)
      #expect(content.sound == nil)
      #expect(content.interruptionLevel == .passive)
      #expect(content.userInfo["suppressedForControlMessage"] as? Bool == true)
      #expect(content.userInfo["type"] == nil)
      #expect(content.userInfo["convo_id"] as? String == Self.conversationId)
      let presentsAsMessage = NotificationService.presentsAsIncomingMessage(
        preview: candidate, wake: wake, recipientAccountDID: Self.accountDID)
      #expect(!presentsAsMessage)
    }
    let titled = NotificationService.buildCommunicationNotification(
      base: UNMutableNotificationContent(), preview: preview(groupTitle: "Weekend"), wake: wake,
      recipientAccountDID: Self.accountDID)
    #expect(titled.title == "Weekend")
  }

  @Test("The paths that do not decrypt deliver the control wake quietly", arguments: controlWakeSpellings)
  func undecryptedControlWakeIsQuiet(kind: String) throws {
    let wake = try controlWake(kind: kind)
    // Previews off, notifications off and no app group take this path without decrypting.
    let undecrypted = NotificationService.controlTransitionNotification(wake: wake)
    #expect(undecrypted.body == "Encrypted chat updated")
    #expect(undecrypted.title == "Catbird")
    #expect(undecrypted.sound == nil)
    #expect(undecrypted.userInfo["suppressedForControlMessage"] as? Bool == true)
    #expect(undecrypted.userInfo["message_id"] == nil)

    // With the managed filtering entitlement it would be dropped outright.
    let dropped = NotificationService.controlTransitionNotification(
      wake: wake, hasFilteringEntitlement: true)
    #expect(dropped.body.isEmpty && dropped.title.isEmpty)

    // In the foreground the app shows no banner for it either.
    let foregroundOptions = NotificationManager.foregroundPresentationOptions(
      userInfo: undecrypted.userInfo,
      recipientDID: Self.accountDID,
      presence: .signedIn(accountDID: Self.accountDID),
      sessionEndedAccountDIDs: [],
      openConversationID: nil)
    #expect(foregroundOptions.isEmpty)
  }

  @Test("A real message wake is still announced as a message")
  func applicationMessageIsUnchanged() throws {
    let hash = try MLSAppGroupStorage.accountDidHash(for: Self.accountDID)
    let message = PushWakePayload(
      kind: "applicationMessage",
      conversationId: Self.conversationId,
      generation: 0,
      entrySeq: 7,
      messageId: "msg-7",
      recipientAccountHash: hash,
      fetchRequired: false,
      senderDid: nil,
      inlineCiphertext: Data([0x01])
    )
    #expect(!NotificationService.isControlOnlyWake(message))
    let rendered = NotificationService.buildCommunicationNotification(
      base: UNMutableNotificationContent(), preview: preview(), wake: message,
      recipientAccountDID: Self.accountDID)
    #expect(rendered.body == "Running ten minutes late")
    let undecryptable = NotificationService.buildCommunicationNotification(
      base: UNMutableNotificationContent(), preview: preview(fallbackGeneric: true), wake: message,
      recipientAccountDID: Self.accountDID)
    #expect(undecryptable.body == MLSPushExtensionProcessor.genericFallbackBody)
  }
}

extension ControlTransitionWakeNotificationTests {
  /// What the delivery service sends when a device is added or a leaf recovered: a commit with
  /// no ciphertext, so the extension must fetch it.
  fileprivate func controlWake(kind: String) throws -> PushWakePayload {
    let hash = try MLSAppGroupStorage.accountDidHash(for: Self.accountDID)
    return PushWakePayload(
      kind: kind,
      conversationId: Self.conversationId,
      generation: 0,
      entrySeq: 12,
      messageId: "",
      recipientAccountHash: hash,
      fetchRequired: true,
      senderDid: nil,
      inlineCiphertext: nil
    )
  }

  fileprivate func preview(groupTitle: String? = nil, fallbackGeneric: Bool = false) -> NotificationPreview {
    NotificationPreview(
      messageId: "b0b00000-0000-4000-8000-000000000012",
      conversationId: Self.conversationId,
      senderDid: "did:plc:previewsender01#device-1",
      senderDisplayName: nil,
      groupTitle: groupTitle,
      body: "Running ten minutes late",
      epoch: 3,
      seq: 7,
      fromCache: false,
      fallbackGeneric: fallbackGeneric,
      darwinNotificationName: MLSAppGroupStorage.nseDidCommitDarwinNotification,
      receiptVerified: false,
      isOwnSiblingSender: false
    )
  }
}
