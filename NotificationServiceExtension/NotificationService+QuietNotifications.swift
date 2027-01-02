import CatbirdMLSCore
import CatbirdShared
import Foundation
import UserNotifications

// MARK: - Quiet Notifications

/// Notifications delivered for encrypted chat wakes that should not alert anyone: a message
/// synced from the account's own other device, a control message, or a group change.
extension NotificationService {
  /// The chat server's wake for an entry that is not an application message: a commit, device
  /// add, leaf recovery or other group change (`controlTransition` in `blue.catbird.push.deliver`).
  static let controlTransitionWakeKind = "controlTransition"

  /// Whether a wake is for a group change rather than a message, in any spelling the gateway or
  /// an older client has used for it.
  static func isControlOnlyWake(_ wake: PushWakePayload) -> Bool {
    switch wake.kind.trimmingCharacters(in: .whitespacesAndNewlines) {
    case controlTransitionWakeKind, "control_transition", "control-transition":
      return true
    default:
      return false
    }
  }

  /// "New encrypted message", with what the app needs to open the conversation and nothing
  /// from the message itself.
  static func genericChatNotification(
    base: UNMutableNotificationContent,
    wake: PushWakePayload
  ) -> UNNotificationContent {
    Self.applyFallback(to: base, wake: wake)
    var info = base.userInfo
    info["type"] = wake.kind.contains("request") ? "mls_message_request" : "mls_message"
    info["protocol_version"] = "2"
    info["convo_id"] = wake.conversationId
    info["recipient_account"] = wake.recipientAccountHash
    base.userInfo = info
    return base
  }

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

  /// Handles control transitions, suppressed channel notification modes (`mentions`/`muted` under `7A`),
  /// and content-free large-channel wakes (`> 100` leaves with `ciphertext` omitted) before
  /// ordinary decrypted communication formatting runs.
  static func preDecryptChannelOrControlNotification(
    base: UNMutableNotificationContent,
    preview: NotificationPreview,
    wake: PushWakePayload,
    channel: ChannelPushName? = nil,
    hasFilteringEntitlement: Bool
  ) -> UNNotificationContent? {
    if isControlOnlyWake(wake) {
      return controlTransitionNotification(
        wake: wake,
        groupTitle: preview.fallbackGeneric ? nil : preview.groupTitle,
        hasFilteringEntitlement: hasFilteringEntitlement
      )
    }
    if !preview.isDisplayable {
      return quietedForSuppressedChannelWake(
        wake: wake,
        preview: preview,
        hasFilteringEntitlement: hasFilteringEntitlement
      )
    }
    if MLSPushExtensionProcessor.isContentFreeChannelFallback(preview, wake: wake) {
      return contentFreeChannelNotification(base: base, preview: preview, wake: wake, channel: channel)
    }
    return nil
  }

  /// Content-free wake notification for large channels (`> 100` active leaves) where
  /// `ciphertext` was omitted (`I12` / `7A`) so the NSE skipped inline decryption and entry fetch.
  static func contentFreeChannelNotification(
    base: UNMutableNotificationContent,
    preview: NotificationPreview,
    wake: PushWakePayload,
    channel: ChannelPushName? = nil
  ) -> UNNotificationContent {
    let heading = ChatPushHeading.make(
      senderName: nil, groupTitle: nonEmpty(preview.groupTitle), channel: channel)
    base.title = heading.title
    base.subtitle = heading.subtitle ?? ""
    base.body = MLSPushExtensionProcessor.contentFreeChannelFallbackBody
    base.threadIdentifier = mlsThreadIdentifier(for: wake, conversationId: wake.conversationId)
    base.categoryIdentifier = "MLS_MESSAGE"
    base.sound = PushNotificationSound.message.notificationSound
    var info = base.userInfo
    info["type"] = "mls_message"
    info["protocol_version"] = "2"
    info["convo_id"] = wake.conversationId
    info["recipient_account"] = wake.recipientAccountHash
    info["content_free_wake"] = true
    base.userInfo = info
    return base
  }

  /// A channel wake suppressed locally by per-channel notification mode (`mentions` / `muted`
  /// under `7A`) or a non-displayable engine frame. Delivered silently when the managed filtering
  /// entitlement is absent, or dropped outright when provisioned.
  static func quietedForSuppressedChannelWake(
    wake: PushWakePayload,
    preview: NotificationPreview,
    hasFilteringEntitlement: Bool
  ) -> UNNotificationContent {
    guard !hasFilteringEntitlement else { return UNNotificationContent() }
    return quietedNotification(
      wake: wake,
      groupTitle: preview.groupTitle,
      conversationId: preview.conversationId.isEmpty ? wake.conversationId : preview.conversationId,
      messageId: nil,
      copy: QuietCopy(
        body: String(
          localized: "Channel activity",
          comment: "Passive notification body when a channel push wake is suppressed by notification mode."
        ),
        threadIdentifier: "catbird-channel-wake-suppressed",
        reasonKey: "suppressedForChannelNotificationMode"
      )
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
