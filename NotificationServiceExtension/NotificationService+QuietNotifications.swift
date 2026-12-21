import CatbirdMLSCore
import CatbirdShared
import Foundation
import UserNotifications

// MARK: - Quiet Notifications

/// Notifications delivered for encrypted chat wakes that should not alert anyone: a message
/// synced from the account's own other device, a control message, or a group change.
extension NotificationService {
  static func quietedForOwnSiblingDevice(
    wake: PushWakePayload,
    preview: NotificationPreview,
    hasFilteringEntitlement: Bool
  ) -> UNNotificationContent {
    guard !hasFilteringEntitlement else { return UNNotificationContent() }
    return quietedNotification(
      wake: wake,
      groupTitle: preview.groupTitle,
      conversationId: preview.conversationId,
      messageId: preview.messageId,
      copy: QuietCopy(
        body: ownSiblingDeviceBody,
        threadIdentifier: "catbird-own-device-suppressed",
        reasonKey: "suppressedForOwnSiblingDevice"
      )
    )
  }

  /// A decrypted control message (a removed reaction, an edit, a read receipt, a delivery ack)
  /// that nobody should be alerted about. Without the managed filtering entitlement the
  /// extension must still deliver something, so it is passive, silent and out of the way.
  static func quietedForControlMessage(
    wake: PushWakePayload,
    preview: NotificationPreview,
    hasFilteringEntitlement: Bool
  ) -> UNNotificationContent {
    guard !hasFilteringEntitlement else { return UNNotificationContent() }
    return quietedNotification(
      wake: wake,
      groupTitle: preview.groupTitle,
      conversationId: preview.conversationId,
      messageId: preview.messageId,
      copy: controlUpdateCopy
    )
  }

  /// The wake for a group change with no message in it: a commit that adds or removes a member
  /// or device, a leaf recovery, a rename. The members' phones still wake to apply it, but
  /// nobody is told a message arrived. Without the managed filtering entitlement the extension
  /// must still deliver something, so it is passive, silent and out of the way.
  static func controlTransitionNotification(
    wake: PushWakePayload,
    groupTitle: String? = nil,
    hasFilteringEntitlement: Bool = NotificationService.hasManagedNotificationFilteringEntitlement
  ) -> UNNotificationContent {
    guard !hasFilteringEntitlement else { return UNNotificationContent() }
    return quietedNotification(
      wake: wake,
      groupTitle: groupTitle,
      conversationId: wake.conversationId,
      messageId: nil,
      copy: controlUpdateCopy
    )
  }

  private static var ownSiblingDeviceBody: String {
    String(
      localized: "Synced message from your other device",
      comment: "Passive notification body when an encrypted message was sent from another device on the same account."
    )
  }

  /// A quiet notification for an encrypted chat change that carries no new message, such as an
  /// edit, a removed reaction or a group change.
  private static var controlUpdateCopy: QuietCopy {
    QuietCopy(
      body: String(
        localized: "Encrypted chat updated",
        comment: "Passive notification body for an encrypted chat change that is not a new message."
      ),
      threadIdentifier: "catbird-control-message-suppressed",
      reasonKey: "suppressedForControlMessage"
    )
  }

  /// What a quiet notification says, and the keys that mark why it was quieted.
  private struct QuietCopy {
    let body: String
    let threadIdentifier: String
    let reasonKey: String
  }

  private static func quietedNotification(
    wake: PushWakePayload,
    groupTitle: String?,
    conversationId: String,
    messageId: String?,
    copy: QuietCopy
  ) -> UNNotificationContent {
    let content = UNMutableNotificationContent()
    content.title = groupTitle ?? "Catbird"
    content.subtitle = ""
    content.body = copy.body
    content.sound = nil
    content.badge = nil
    content.interruptionLevel = .passive
    content.relevanceScore = 0
    content.attachments = []
    content.threadIdentifier = copy.threadIdentifier
    content.categoryIdentifier = ""
    content.targetContentIdentifier = nil
    #if os(iOS)
      content.launchImageName = ""
    #endif
    var info: [AnyHashable: Any] = [
      copy.reasonKey: true,
      "silentDropRequiresManagedFilteringEntitlement": true,
      "convo_id": conversationId,
      "recipient_account": wake.recipientAccountHash
    ]
    if let messageId { info["message_id"] = messageId }
    content.userInfo = info
    return content
  }
}
