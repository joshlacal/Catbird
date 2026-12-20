import CatbirdMLSCore
import Foundation
import Intents
import Testing
import UserNotifications

@testable import Catbird

/// The "Show Encrypted Message Text" preference and what the Notification Service Extension
/// shows for a message it decrypted from the push alone.
@Suite("Chat Notification Previews")
struct ChatNotificationPreviewTests {
  private static let accountDID = "did:plc:previewaccount01"

  @Test("Previews are on until the user turns them off, per account")
  func preferenceDefaultsOnAndIsPerAccount() throws {
    let defaults = scratchDefaults()
    let hash = try MLSAppGroupStorage.accountDidHash(for: Self.accountDID)
    let otherHash = try MLSAppGroupStorage.accountDidHash(for: "did:plc:previewaccount02")

    #expect(MLSAccountPreferenceKeys.showsChatNotificationPreviews(accountHash: hash, defaults: defaults))
    #expect(NotificationManager.loadMLSChatNotificationPreviewPreference(
      accountDID: Self.accountDID, defaults: defaults))

    NotificationManager.storeMLSChatNotificationPreviewPreference(
      false, accountDID: Self.accountDID, defaults: defaults)

    // The extension reads the same key by the hash the push carries.
    #expect(!MLSAccountPreferenceKeys.showsChatNotificationPreviews(accountHash: hash, defaults: defaults))
    #expect(!MLSAccountPreferenceKeys.showsChatNotificationPreviews(
      accountHash: hash.uppercased(), defaults: defaults))
    #expect(!NotificationManager.loadMLSChatNotificationPreviewPreference(
      accountDID: Self.accountDID, defaults: defaults))
    #expect(MLSAccountPreferenceKeys.showsChatNotificationPreviews(accountHash: otherHash, defaults: defaults))

    NotificationManager.storeMLSChatNotificationPreviewPreference(
      true, accountDID: Self.accountDID, defaults: defaults)
    #expect(MLSAccountPreferenceKeys.showsChatNotificationPreviews(accountHash: hash, defaults: defaults))
  }

  @Test("A message decrypted from the push alone shows its sender and text")
  func unsequencedPreviewIsShown() throws {
    let hash = try MLSAppGroupStorage.accountDidHash(for: Self.accountDID)
    let wake = wake(recipientHash: hash)
    let preview = NotificationPreview(
      messageId: "b0b00000-0000-4000-8000-000000000010",
      conversationId: wake.conversationId,
      senderDid: "did:plc:previewsender01",
      senderDisplayName: "Robin",
      groupTitle: nil,
      body: "See you at six",
      epoch: 3,
      seq: 7,
      fromCache: false,
      fallbackGeneric: false,
      darwinNotificationName: MLSAppGroupStorage.nseDidCommitDarwinNotification,
      receiptVerified: false,
      isOwnSiblingSender: false
    )

    let shown = NotificationService.buildCommunicationNotification(
      base: UNMutableNotificationContent(),
      preview: preview,
      wake: wake,
      recipientAccountDID: Self.accountDID
    )
    #expect(shown.title == "Robin")
    #expect(shown.body == "See you at six")
    #expect(shown.sound == PushNotificationSound.message.notificationSound)
    #expect(shown.userInfo["convo_id"] as? String == wake.conversationId)
    #expect(shown.userInfo["message_id"] as? String == preview.messageId)
    #expect(shown.userInfo["recipient_account"] as? String == hash)
  }

  @Test("A message from the account's own other device is quieted, receipt or not")
  func unsequencedOwnDeviceMessageIsQuieted() throws {
    let hash = try MLSAppGroupStorage.accountDidHash(for: Self.accountDID)
    let wake = wake(recipientHash: hash)
    let preview = NotificationPreview(
      messageId: "b0b00000-0000-4000-8000-000000000011",
      conversationId: wake.conversationId,
      senderDid: Self.accountDID,
      senderDisplayName: "Me",
      groupTitle: "Weekend",
      body: "Sent from my Mac",
      epoch: 3,
      seq: 7,
      fromCache: false,
      fallbackGeneric: false,
      darwinNotificationName: MLSAppGroupStorage.nseDidCommitDarwinNotification,
      receiptVerified: false,
      isOwnSiblingSender: true
    )

    let quieted = NotificationService.buildCommunicationNotification(
      base: UNMutableNotificationContent(),
      preview: preview,
      wake: wake,
      recipientAccountDID: Self.accountDID
    )
    #expect(quieted.body == "Synced message from your other device")
    #expect(quieted.sound == nil)
    #expect(quieted.userInfo["suppressedForOwnSiblingDevice"] as? Bool == true)
  }

  @Test("A preview with no name of its own is titled with the sender's cached profile name")
  func cachedProfileNamesTheSender() throws {
    let hash = try MLSAppGroupStorage.accountDidHash(for: Self.accountDID)
    let wake = wake(recipientHash: hash)
    let preview = decryptedPreview(conversationId: wake.conversationId)

    // What production delivers: the engine knows the sender only after decrypting, so the
    // preview carries a DID and no name.
    let unnamed = NotificationService.buildCommunicationNotification(
      base: UNMutableNotificationContent(), preview: preview, wake: wake,
      recipientAccountDID: Self.accountDID)
    #expect(unnamed.title == "Catbird")

    let named = NotificationService.buildCommunicationNotification(
      base: UNMutableNotificationContent(), preview: preview, wake: wake,
      recipientAccountDID: Self.accountDID, cachedSenderName: "Robin Lark")
    #expect(named.title == "Robin Lark")
    #expect(named.body == "Running ten minutes late")

    // The engine's own name wins; blank names count as none.
    #expect(NotificationService.senderName(
      preview: decryptedPreview(conversationId: wake.conversationId, senderDisplayName: "Engine Name"),
      cachedSenderName: "Robin Lark") == "Engine Name")
    #expect(NotificationService.senderName(
      preview: decryptedPreview(conversationId: wake.conversationId, senderDisplayName: "  "),
      cachedSenderName: "Robin Lark") == "Robin Lark")
    #expect(NotificationService.senderName(preview: preview, cachedSenderName: " ") == "Catbird")
  }

  @Test("In a named group the group is the title and the sender the second line")
  func groupNotificationNamesGroupAndSender() throws {
    let hash = try MLSAppGroupStorage.accountDidHash(for: Self.accountDID)
    let wake = wake(recipientHash: hash)
    let preview = decryptedPreview(conversationId: wake.conversationId, groupTitle: "Weekend")

    let shown = NotificationService.buildCommunicationNotification(
      base: UNMutableNotificationContent(), preview: preview, wake: wake,
      recipientAccountDID: Self.accountDID, cachedSenderName: "Robin Lark")
    // Without the Communication Notifications entitlement the content keeps these fields;
    // with it iOS lays the same two names out itself.
    #expect([shown.title, shown.subtitle].contains("Weekend"))
    #expect([shown.title, shown.subtitle].contains("Robin Lark"))
    #expect(shown.body == "Running ten minutes late")
  }

  @Test("The message intent names the sender and the conversation and never carries the text")
  func incomingMessageIntentCarriesNoText() throws {
    let hash = try MLSAppGroupStorage.accountDidHash(for: Self.accountDID)
    let wake = wake(recipientHash: hash)
    let preview = decryptedPreview(conversationId: wake.conversationId, groupTitle: "Weekend")

    let intent = NotificationService.incomingMessageIntent(preview: preview, senderName: "Robin Lark")
    #expect(intent.content == nil)
    #expect(intent.sender?.displayName == "Robin Lark")
    #expect(intent.sender?.customIdentifier == "did:plc:previewsender01")
    #expect(intent.conversationIdentifier == wake.conversationId)
    #expect(intent.speakableGroupName?.spokenPhrase == "Weekend")

    #expect(NotificationService.presentsAsIncomingMessage(
      preview: preview, wake: wake, recipientAccountDID: Self.accountDID))
    #expect(!NotificationService.presentsAsIncomingMessage(
      preview: decryptedPreview(conversationId: wake.conversationId, fallbackGeneric: true),
      wake: wake, recipientAccountDID: Self.accountDID))
    #expect(!NotificationService.presentsAsIncomingMessage(
      preview: decryptedPreview(conversationId: wake.conversationId, isOwnSiblingSender: true),
      wake: wake, recipientAccountDID: Self.accountDID))
  }

  @Test("With previews off the alert carries routing only")
  func genericNotificationCarriesNoMessageContent() throws {
    let hash = try MLSAppGroupStorage.accountDidHash(for: Self.accountDID)
    let wake = wake(recipientHash: hash)

    let generic = NotificationService.genericChatNotification(
      base: UNMutableNotificationContent(), wake: wake)
    #expect(generic.title == "Catbird")
    #expect(generic.body == MLSPushExtensionProcessor.genericFallbackBody)
    #expect(generic.sound == PushNotificationSound.message.notificationSound)
    #expect(generic.userInfo["type"] as? String == "mls_message")
    #expect(generic.userInfo["convo_id"] as? String == wake.conversationId)
    #expect(generic.userInfo["recipient_account"] as? String == hash)
    #expect(generic.userInfo["message_id"] == nil)
    #expect(generic.threadIdentifier == "mls-\(hash.lowercased().prefix(16))-\(wake.conversationId)")
  }

  @Test("MLS threadIdentifier is scoped per recipient account hash prefix across accounts")
  func mlsThreadIdentifierIsScopedPerRecipientAccount() throws {
    let hashA = try MLSAppGroupStorage.accountDidHash(for: Self.accountDID)
    let hashB = try MLSAppGroupStorage.accountDidHash(for: "did:plc:previewaccount02")
    let wakeA = wake(recipientHash: hashA.uppercased())
    let wakeB = wake(recipientHash: hashB)

    let previewA = decryptedPreview(conversationId: wakeA.conversationId, senderDisplayName: "Robin")
    let previewB = decryptedPreview(conversationId: wakeB.conversationId, senderDisplayName: "Robin")

    let shownA = NotificationService.buildCommunicationNotification(
      base: UNMutableNotificationContent(),
      preview: previewA,
      wake: wakeA,
      recipientAccountDID: Self.accountDID
    )
    let shownB = NotificationService.buildCommunicationNotification(
      base: UNMutableNotificationContent(),
      preview: previewB,
      wake: wakeB,
      recipientAccountDID: "did:plc:previewaccount02"
    )
    let fallbackA = NotificationService.genericChatNotification(
      base: UNMutableNotificationContent(),
      wake: wakeA
    )

    let expectedA = "mls-\(hashA.lowercased().prefix(16))-\(wakeA.conversationId)"
    let expectedB = "mls-\(hashB.lowercased().prefix(16))-\(wakeB.conversationId)"
    #expect(shownA.threadIdentifier == expectedA)
    #expect(fallbackA.threadIdentifier == expectedA)
    #expect(shownB.threadIdentifier == expectedB)
    #expect(shownA.threadIdentifier != shownB.threadIdentifier)
  }

  @Test("A new device on the account is announced with what the app needs to open its chats")
  func deviceAddedWakeIsAnnounced() throws {
    let hash = try MLSAppGroupStorage.accountDidHash(for: Self.accountDID)
    let newDevice = "12345678-1234-4123-8123-123456789abc"
    let wake = PushWakePayload(
      kind: NotificationService.deviceAddedWakeKind,
      conversationId: newDevice,
      generation: 0,
      entrySeq: 1,
      messageId: "",
      recipientAccountHash: hash,
      fetchRequired: false,
      senderDid: nil,
      inlineCiphertext: nil
    )

    let content = NotificationService.deviceAddedNotification(
      base: UNMutableNotificationContent(), wake: wake)
    #expect(content.title == "New device on your account")
    #expect(content.body.contains("open Catbird to remove it"))
    #expect(content.sound == .default)
    #expect(content.userInfo["type"] as? String == NotificationManager.deviceAddedNotificationType)
    #expect(content.userInfo["device_id"] as? String == newDevice)
    #expect(content.userInfo["recipient_account"] as? String == hash)
    #expect(content.userInfo["convo_id"] == nil)
    #expect(!NotificationManager.isNavigableMLSNotification(fromUserInfo: content.userInfo))

    // Verify alternate Rust PushWakeKind::DeviceAdded wire names share the same authoritative path.
    for variant in ["device_added", "device-added", "mls_device_added"] {
      let variantWake = PushWakePayload(
        kind: variant,
        conversationId: newDevice,
        generation: 0,
        entrySeq: 2,
        messageId: "",
        recipientAccountHash: hash,
        fetchRequired: false,
        senderDid: nil,
        inlineCiphertext: nil
      )
      #expect(MLSPushExtensionProcessor.isDeviceAddedWake(variantWake))
      let variantContent = NotificationService.deviceAddedNotification(
        base: UNMutableNotificationContent(), wake: variantWake)
      #expect(variantContent.title == "New device on your account")
      #expect(variantContent.userInfo["device_id"] as? String == newDevice)
    }
  }

  @Test("A group change with no message is never announced as a new message")
  func controlTransitionWakeIsQuiet() throws {
    let hash = try MLSAppGroupStorage.accountDidHash(for: Self.accountDID)
    let conversationId = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
    for kind in ["controlTransition", "control_transition", "control-transition"] {
      // What the delivery service sends when a device is added or a leaf recovered: a commit,
      // no ciphertext, so the extension must fetch it.
      let wake = PushWakePayload(
        kind: kind,
        conversationId: conversationId,
        generation: 0,
        entrySeq: 12,
        messageId: "",
        recipientAccountHash: hash,
        fetchRequired: true,
        senderDid: nil,
        inlineCiphertext: nil
      )
      #expect(NotificationService.isControlOnlyWake(wake), "\(kind)")

      // The engine could not render it (the 2026-12-20 case), and when it could.
      for preview in [
        decryptedPreview(conversationId: conversationId, fallbackGeneric: true),
        decryptedPreview(conversationId: conversationId, groupTitle: "Weekend")
      ] {
        let content = NotificationService.buildCommunicationNotification(
          base: UNMutableNotificationContent(), preview: preview, wake: wake,
          recipientAccountDID: Self.accountDID)
        #expect(content.body == "Encrypted chat updated", "\(kind)")
        #expect(content.body != MLSPushExtensionProcessor.genericFallbackBody)
        #expect(content.sound == nil)
        #expect(content.interruptionLevel == .passive)
        #expect(content.userInfo["suppressedForControlMessage"] as? Bool == true)
        #expect(content.userInfo["type"] == nil)
        #expect(content.userInfo["convo_id"] as? String == conversationId)
        let presentsAsMessage = NotificationService.presentsAsIncomingMessage(
          preview: preview, wake: wake, recipientAccountDID: Self.accountDID)
        #expect(!presentsAsMessage)
      }
      let titled = NotificationService.buildCommunicationNotification(
        base: UNMutableNotificationContent(),
        preview: decryptedPreview(conversationId: conversationId, groupTitle: "Weekend"),
        wake: wake, recipientAccountDID: Self.accountDID)
      #expect(titled.title == "Weekend")

      // Previews off, notifications off and no app group take this path without decrypting.
      let undecrypted = NotificationService.controlTransitionNotification(wake: wake)
      #expect(undecrypted.body == "Encrypted chat updated")
      #expect(undecrypted.title == "Catbird")
      #expect(undecrypted.sound == nil)
      #expect(undecrypted.userInfo["suppressedForControlMessage"] as? Bool == true)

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

    // A real message is still a message.
    let message = wake(recipientHash: hash)
    #expect(!NotificationService.isControlOnlyWake(message))
    let rendered = NotificationService.buildCommunicationNotification(
      base: UNMutableNotificationContent(),
      preview: decryptedPreview(conversationId: message.conversationId),
      wake: message, recipientAccountDID: Self.accountDID)
    #expect(rendered.body == "Running ten minutes late")
    let undecryptable = NotificationService.buildCommunicationNotification(
      base: UNMutableNotificationContent(),
      preview: decryptedPreview(conversationId: message.conversationId, fallbackGeneric: true),
      wake: message, recipientAccountDID: Self.accountDID)
    #expect(undecryptable.body == MLSPushExtensionProcessor.genericFallbackBody)
  }
}

extension ChatNotificationPreviewTests {
  fileprivate func scratchDefaults() -> UserDefaults {
    let suite = "ChatNotificationPreviewTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
  }

  fileprivate func wake(recipientHash: String) -> PushWakePayload {
    PushWakePayload(
      kind: "applicationMessage",
      conversationId: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
      generation: 0,
      entrySeq: 7,
      messageId: "msg-7",
      recipientAccountHash: recipientHash,
      fetchRequired: false,
      senderDid: nil,
      inlineCiphertext: Data([0x01])
    )
  }

  fileprivate func decryptedPreview(
    conversationId: String,
    senderDisplayName: String? = nil,
    groupTitle: String? = nil,
    fallbackGeneric: Bool = false,
    isOwnSiblingSender: Bool = false
  ) -> NotificationPreview {
    NotificationPreview(
      messageId: "b0b00000-0000-4000-8000-000000000012",
      conversationId: conversationId,
      senderDid: "did:plc:previewsender01#device-1",
      senderDisplayName: senderDisplayName,
      groupTitle: groupTitle,
      body: "Running ten minutes late",
      epoch: 3,
      seq: 7,
      fromCache: false,
      fallbackGeneric: fallbackGeneric,
      darwinNotificationName: MLSAppGroupStorage.nseDidCommitDarwinNotification,
      receiptVerified: false,
      isOwnSiblingSender: isOwnSiblingSender
    )
  }
}
