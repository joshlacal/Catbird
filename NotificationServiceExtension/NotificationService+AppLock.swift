import CatbirdMLSCore
import CatbirdShared
import Foundation
import UserNotifications

extension NotificationService {
  static let suppressedForAppLockKey = "suppressedForAppLock"

  /// Generic Bluesky direct-message notification delivered when App Lock is enabled:
  /// strips sender name, body text, conversation metadata, attachments, and `INInteraction`.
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
    if let resolvedRecipientDID {
      userInfo["recipientDid"] = resolvedRecipientDID
    }
    content.userInfo = userInfo
    return content
  }

  /// Generic social notification delivered when App Lock is enabled:
  /// strips sender details, body text, image attachments, and `INInteraction` metadata.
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
    content.attachments = []
    content.threadIdentifier = "catbird-locked"
    content.categoryIdentifier = ""
    content.targetContentIdentifier = nil
    #if os(iOS)
      content.launchImageName = ""
    #endif

    var userInfo: [AnyHashable: Any] = [suppressedForAppLockKey: true]
    if let type = original.userInfo["type"] as? String { userInfo["type"] = type }
    if let kind = original.userInfo["kind"] as? String { userInfo["kind"] = kind }
    content.userInfo = userInfo
    return content
  }

  /// Generic encrypted chat notification delivered when App Lock is enabled:
  /// never opens MLS keys, never calls `MLSPushExtensionProcessor.process`, and clears
  /// any subtitle or attachments from the incoming request.
  static func appLockedChatWakeNotification(
    base mutable: UNMutableNotificationContent,
    wake: PushWakePayload,
    isControlOnly: Bool
  ) -> UNNotificationContent {
    if isControlOnly {
      return controlTransitionNotification(wake: wake)
    }
    mutable.subtitle = ""
    mutable.attachments = []
    let content = genericChatNotification(base: mutable, wake: wake)
    if let mutableContent = content as? UNMutableNotificationContent {
      var info = mutableContent.userInfo
      info[suppressedForAppLockKey] = true
      mutableContent.userInfo = info
    }
    return content
  }
}
