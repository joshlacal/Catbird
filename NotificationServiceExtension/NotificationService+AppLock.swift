import CatbirdMLSCore
import CatbirdShared
import Foundation
import UserNotifications

extension NotificationService {
  static let suppressedForAppLockKey = "suppressedForAppLock"

  private static let socialRoutingUserInfoKeys: [String] = [
    "type",
    "kind",
    "reason",
    "actorDid",
    "subjectUri",
    "eventPath",
    "uri",
    "did",
    "recipientDid",
    "recipient_did",
    "recipient_account"
  ]

  /// Generic Bluesky direct-message notification delivered when App Lock is enabled:
  /// strips sender name, body text, attachments, and `INInteraction`, while keeping
  /// non-displayed routing IDs so tapping after unlock opens the conversation.
  static func appLockedBlueskyChatNotification(
    _ original: UNMutableNotificationContent,
    resolvedRecipientDID: String?
  ) -> UNNotificationContent {
    let content = UNMutableNotificationContent()
    content.title = "Catbird"
    content.subtitle = ""
    content.body = String(
      localized: "New message",
      comment: "Generic notification body for a direct message when App Lock is enabled."
    )
    content.sound = original.sound != nil ? PushNotificationSound.message.notificationSound : nil
    content.badge = original.badge
    content.interruptionLevel = original.interruptionLevel
    content.attachments = []
    content.threadIdentifier = "catbird-locked"
    content.categoryIdentifier = ""
    content.targetContentIdentifier = nil
    #if os(iOS)
      content.launchImageName = ""
    #endif

    var userInfo: [AnyHashable: Any] = [
      "type": "chat_message",
      suppressedForAppLockKey: true
    ]
    if let convoId = original.userInfo["convoId"] as? String {
      userInfo["convoId"] = convoId
    }
    if let conversationID = original.userInfo["conversationID"] as? String {
      userInfo["conversationID"] = conversationID
    }
    if let conversationId = original.userInfo["conversationId"] as? String {
      userInfo["conversationId"] = conversationId
    }
    if let resolvedRecipientDID {
      userInfo["recipientDid"] = resolvedRecipientDID
    } else {
      if let recipientDid = original.userInfo["recipient_did"] as? String {
        userInfo["recipient_did"] = recipientDid
      }
      if let recipientAccount = original.userInfo["recipient_account"] as? String {
        userInfo["recipient_account"] = recipientAccount
      }
    }
    content.userInfo = userInfo
    return content
  }

  /// Generic social notification delivered when App Lock is enabled:
  /// strips sender details, body text, image attachments, and `INInteraction` metadata,
  /// while preserving routing IDs, badge, and passive/active interruption level rules.
  static func appLockedSocialNotification(
    _ original: UNMutableNotificationContent
  ) -> UNNotificationContent {
    let content = UNMutableNotificationContent()
    content.title = "Catbird"
    content.subtitle = ""
    content.body = String(
      localized: "New activity",
      comment: "Generic notification body shown when push notification details are hidden."
    )
    content.sound = original.sound
    content.badge = original.badge
    content.interruptionLevel = original.interruptionLevel
    content.attachments = []
    content.threadIdentifier = "catbird-locked"
    content.categoryIdentifier = ""
    content.targetContentIdentifier = nil
    #if os(iOS)
      content.launchImageName = ""
    #endif

    let reason = original.userInfo["reason"] as? String
    if isPassiveReactionReason(reason) {
      content.interruptionLevel = .passive
    } else if isSpeechSocialReason(reason) {
      content.interruptionLevel = .active
    }

    var userInfo: [AnyHashable: Any] = [suppressedForAppLockKey: true]
    for key in Self.socialRoutingUserInfoKeys {
      if let value = original.userInfo[key] as? String {
        userInfo[key] = value
      }
    }
    content.userInfo = userInfo
    return content
  }

  /// Generic encrypted chat notification delivered when App Lock is enabled:
  /// never opens MLS keys, never calls `MLSPushExtensionProcessor.process`, and clears
  /// sender, conversation, and interactive action metadata while preserving non-displayed
  /// routing keys.
  static func appLockedChatWakeNotification(
    base mutable: UNMutableNotificationContent,
    wake: PushWakePayload,
    isControlOnly: Bool
  ) -> UNNotificationContent {
    if isControlOnly {
      return controlTransitionNotification(wake: wake)
    }
    let content = UNMutableNotificationContent()
    content.title = "Catbird"
    content.subtitle = ""
    content.body = MLSPushExtensionProcessor.genericFallbackBody
    content.sound = PushNotificationSound.message.notificationSound
    content.badge = mutable.badge
    content.interruptionLevel = mutable.interruptionLevel
    content.attachments = []
    content.threadIdentifier = "catbird-locked"
    content.categoryIdentifier = ""
    content.targetContentIdentifier = nil
    #if os(iOS)
      content.launchImageName = ""
    #endif
    content.userInfo = [
      "type": wake.kind.contains("request") ? "mls_message_request" : "mls_message",
      "protocol_version": "2",
      "convo_id": wake.conversationId,
      "recipient_account": wake.recipientAccountHash,
      suppressedForAppLockKey: true
    ]
    return content
  }
}
