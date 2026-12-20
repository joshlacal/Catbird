import CatbirdMLSCore
import CatbirdShared
import CryptoKit
import Foundation
import Intents
import UserNotifications

/// Clean-slate `NotificationServiceExtension` (`Spec §6.2`, `G1`, `I7`, `I10–I12`) +
/// signed-out push suppression (`PR #60`).
///
/// Zero `GRDB`, zero Tokio pool, `< 15 MB` peak RSS: neutralizes gated-off or signed-out
/// account pushes before touching storage, enriches plaintext Bluesky `chat_message` pushes
/// from the read-only SQLite3 profile cache, and delegates MLS decryption, gap catch-up,
/// SQLite `BEGIN IMMEDIATE` commit + handle close, and `blue.catbird.mls.nseDidCommit`
/// Darwin wakeup to `MLSPushExtensionProcessor.process(...)`.
class NotificationService: UNNotificationServiceExtension {
  static let appGroupSuite = MLSAppGroupStorage.appGroupIdentifier

  /// App Group keys the main app publishes for push presence (`SignedOutPushSuppression`).
  static let signedOutKey = SignedOutPushSuppressionKeys.signedOut
  static let pushActiveAccountDIDKey = SignedOutPushSuppressionKeys.pushActiveAccountDID
  static let sessionEndedAccountDIDsKey = SignedOutPushSuppressionKeys.sessionEndedAccountDIDs

  let appGroupDefaults: UserDefaults?
  let appGroupContainerProvider: @Sendable () -> URL?
  let memoryHeadroomGate: NSEMemoryHeadroomGate
  let mlsPushProcessor: MLSPushProcessor
  private var contentHandler: ((UNNotificationContent) -> Void)?
  private var bestAttemptContent: UNMutableNotificationContent?
  /// The wake being handled when it is a group change, so the expiry fallback stays quiet too.
  private var bestAttemptControlWake: PushWakePayload?

  /// Hands content to the system at most once. The expiry callback and the async enrichment
  /// paths can both finish, and the system requires exactly one delivery per request.
  private final class OnceDelivery: @unchecked Sendable {
    private let lock = NSLock()
    private var delivered = false
    private let handler: (UNNotificationContent) -> Void

    init(_ handler: @escaping (UNNotificationContent) -> Void) {
      self.handler = handler
    }

    func deliver(_ content: UNNotificationContent) {
      lock.lock()
      let isFirstDelivery = !delivered
      delivered = true
      lock.unlock()
      if isFirstDelivery {
        handler(content)
      }
    }
  }

  override init() {
    appGroupDefaults = UserDefaults(suiteName: Self.appGroupSuite)
    appGroupContainerProvider = Self.defaultAppGroupContainerURL
    memoryHeadroomGate = .default
    mlsPushProcessor = Self.defaultMLSPushProcessor
    super.init()
  }

  init(
    appGroupDefaults: UserDefaults?,
    appGroupContainerProvider: @escaping @Sendable () -> URL? = NotificationService.defaultAppGroupContainerURL,
    memoryHeadroomGate: NSEMemoryHeadroomGate = .default,
    mlsPushProcessor: @escaping MLSPushProcessor = NotificationService.defaultMLSPushProcessor
  ) {
    self.appGroupDefaults = appGroupDefaults
    self.appGroupContainerProvider = appGroupContainerProvider
    self.memoryHeadroomGate = memoryHeadroomGate
    self.mlsPushProcessor = mlsPushProcessor
    super.init()
  }

  /// Whether the user turned encrypted chat off for the account the wake is addressed to.
  static func isMLSDisabledByUser(accountHash: String, defaults: UserDefaults?) -> Bool {
    defaults?.bool(forKey: MLSAccountPreferenceKeys.userDisabled(accountHash: accountHash)) ?? false
  }

  static func isAddressedToSignedOutAccount(recipientDID: String?, defaults: UserDefaults?) -> Bool {
    guard let defaults else { return false }
    if defaults.bool(forKey: signedOutKey) {
      return true
    }
    guard let recipientDID, !recipientDID.isEmpty,
      recipientDID != defaults.string(forKey: pushActiveAccountDIDKey)
    else {
      return false
    }
    let endedDIDs = defaults.stringArray(forKey: sessionEndedAccountDIDsKey) ?? []
    return endedDIDs.contains(recipientDID)
  }

  /// Folds a social push carrying a spam label or structural reply-cloak signal into a
  /// passive, silent, zero-attachment notification (or empty drop when the managed filtering
  /// entitlement is provisioned) so spam bursts never wake the screen or show scammer copy.
  static func suppressedForSpamCloak(
    _ original: UNMutableNotificationContent,
    verdict: NotificationSpamVerdict,
    hasFilteringEntitlement: Bool = NotificationService.hasManagedNotificationFilteringEntitlement
  ) -> UNNotificationContent {
    if hasFilteringEntitlement {
      return UNNotificationContent()
    }
    let content = UNMutableNotificationContent()
    content.title = "Catbird"
    content.subtitle = ""
    content.body = String(
      localized: "Filtered activity",
      comment: "Passive notification body when a push notification is folded by local anti-spam protection."
    )
    content.sound = nil
    content.badge = nil
    content.interruptionLevel = .passive
    content.relevanceScore = 0
    content.attachments = []
    content.threadIdentifier = NotificationSpamShield.foldedThreadIdentifier
    content.categoryIdentifier = ""
    content.targetContentIdentifier = nil
    #if os(iOS)
    content.launchImageName = ""
    #endif

    var userInfo: [AnyHashable: Any] = [
      NotificationSpamShield.suppressedForSpamCloakKey: true,
      "silentDropRequiresManagedFilteringEntitlement": true,
    ]
    if let reasonCode = verdict.reasonCode {
      userInfo[NotificationSpamShield.spamCloakReasonKey] = reasonCode
    }
    if let reason = original.userInfo["reason"] as? String { userInfo["reason"] = reason }
    if let type = original.userInfo["type"] as? String { userInfo["type"] = type }
    content.userInfo = userInfo
    return content
  }

  private static func neutralizedForSignedOutAccount(_ original: UNMutableNotificationContent)
    -> UNMutableNotificationContent
  {
    let content = UNMutableNotificationContent()
    content.title = "Catbird"
    content.subtitle = ""
    content.body = String(
      localized: "New activity",
      comment: "Generic notification body shown when push notification details are hidden."
    )
    content.sound = nil
    content.badge = nil
    content.interruptionLevel = .passive
    content.relevanceScore = 0
    content.attachments = []
    content.threadIdentifier = "catbird-suppressed"
    content.categoryIdentifier = ""
    content.targetContentIdentifier = nil
    #if os(iOS)
    content.launchImageName = ""
    #endif

    var userInfo: [AnyHashable: Any] = ["suppressedForSignedOutAccount": true]
    if let type = original.userInfo["type"] as? String { userInfo["type"] = type }
    if let kind = original.userInfo["kind"] as? String { userInfo["kind"] = kind }
    content.userInfo = userInfo
    return content
  }

  private static func neutralized(_ original: UNMutableNotificationContent)
    -> UNMutableNotificationContent
  {
    let content = UNMutableNotificationContent()
    content.title = "Catbird"
    content.body = String(
      localized: "New activity",
      comment: "Generic notification body shown when push notification details are hidden."
    )
    content.sound = nil
    content.interruptionLevel = .passive
    content.threadIdentifier = "catbird-unsupported"
    var userInfo: [AnyHashable: Any] = [:]
    if let type = original.userInfo["type"] as? String { userInfo["type"] = type }
    if let kind = original.userInfo["kind"] as? String { userInfo["kind"] = kind }
    content.userInfo = userInfo
    return content
  }

  override func didReceive(
    _ request: UNNotificationRequest,
    withContentHandler originalHandler: @escaping (UNNotificationContent) -> Void
  ) {
    let delivery = OnceDelivery(originalHandler)
    let contentHandler: (UNNotificationContent) -> Void = delivery.deliver
    self.contentHandler = contentHandler
    guard let mutable = request.content.mutableCopy() as? UNMutableNotificationContent else {
      contentHandler(request.content)
      return
    }
    self.bestAttemptContent = mutable

    let userInfo = request.content.userInfo
    let rawType = userInfo["type"] as? String
    let rawKind = userInfo["kind"] as? String

    let wake = MLSPushExtensionProcessor.decodePushWakePayload(from: userInfo)
    let resolvedRecipientDID = resolveChatRecipientDID(from: userInfo, wake: wake)
    if Self.isAddressedToSignedOutAccount(recipientDID: resolvedRecipientDID, defaults: appGroupDefaults) {
      contentHandler(Self.neutralizedForSignedOutAccount(mutable))
      return
    }

    let pushType = rawType ?? rawKind
    if pushType == "chat_message" {
      Task {
        await self.enrichBlueskyChatPush(
          mutable,
          userInfo: userInfo,
          resolvedRecipientDID: resolvedRecipientDID,
          contentHandler: contentHandler
        )
      }
      return
    }

    guard let wake else {
      // A like, reply or other social push. Fold suspected spam labels or zero-latency
      // structural reply cloaks before fetching any image attachment, avatar, or alerting the user.
      let spamVerdict = NotificationSpamShield.evaluatePushUserInfo(
        userInfo,
        recipientDID: resolvedRecipientDID
      )
      if spamVerdict.isSuppressed {
        contentHandler(Self.suppressedForSpamCloak(mutable, verdict: spamVerdict))
        return
      }
      Task {
        let enriched = await Self.enrichSocialPush(
          mutable,
          userInfo: userInfo,
          resolvedRecipientDID: resolvedRecipientDID
        )
        contentHandler(enriched)
      }
      return
    }

    let wakeRecipient = resolvePublishedAccountDID(fromHash: wake.recipientAccountHash)
    if let wakeRecipient,
       Self.isAddressedToSignedOutAccount(recipientDID: wakeRecipient, defaults: appGroupDefaults)
    {
      contentHandler(Self.neutralizedForSignedOutAccount(mutable))
      return
    }

    if Self.isMLSDisabledByUser(accountHash: wake.recipientAccountHash, defaults: appGroupDefaults) {
      contentHandler(Self.neutralized(mutable))
      return
    }

    // A new device enrolled on this account. Always say so, even with chat notifications or
    // previews off, routed through the shared Rust `catbird-mls` push processor so every
    // client shares one authoritative device-added alert path.
    if MLSPushExtensionProcessor.isDeviceAddedWake(wake) {
      let appGroupRoot = appGroupContainerProvider()
      contentHandler(
        Self.deviceAddedNotification(
          base: mutable,
          wake: wake,
          storageRoot: appGroupRoot
        )
      )
      return
    }

    deliverChatWake(
      base: mutable,
      wake: wake,
      wakeRecipient: wakeRecipient,
      contentHandler: contentHandler
    )
  }

  /// Delivers an encrypted chat wake that passed the account checks: decrypted when the
  /// account's settings and memory allow it, otherwise as a generic or quiet notification.
  private func deliverChatWake(
    base mutable: UNMutableNotificationContent,
    wake: PushWakePayload,
    wakeRecipient: String?,
    contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    // A commit, device add or leaf recovery carries no message. On every path that does not
    // decrypt, it is delivered quietly instead of as "New encrypted message".
    let isControlOnly = Self.isControlOnlyWake(wake)
    if isControlOnly {
      bestAttemptControlWake = wake
    }

    guard let appGroupRoot = appGroupContainerProvider() else {
      if isControlOnly {
        contentHandler(Self.controlTransitionNotification(wake: wake))
        return
      }
      Self.applyFallback(to: mutable, wake: wake)
      contentHandler(mutable)
      return
    }

    if let enabled = appGroupDefaults?.object(
      forKey: MLSAccountPreferenceKeys.chatNotificationsEnabled(accountHash: wake.recipientAccountHash)
    ) as? Bool,
       !enabled
    {
      contentHandler(isControlOnly ? Self.controlTransitionNotification(wake: wake) : mutable)
      return
    }

    // Previews off: say only that a message arrived, and never open the account's chat keys.
    guard MLSAccountPreferenceKeys.showsChatNotificationPreviews(
      accountHash: wake.recipientAccountHash,
      defaults: appGroupDefaults
    ) else {
      contentHandler(
        isControlOnly
          ? Self.controlTransitionNotification(wake: wake)
          : Self.genericChatNotification(base: mutable, wake: wake)
      )
      return
    }

    deliverEncryptedWakeNotification(
      base: mutable,
      wake: wake,
      wakeRecipient: wakeRecipient,
      appGroupRoot: appGroupRoot,
      contentHandler: contentHandler
    )
  }

  override func serviceExtensionTimeWillExpire() {
    guard let handler = contentHandler, let content = bestAttemptContent else { return }
    // Running out of time while applying a group change must not turn it into a message alert.
    if let controlWake = bestAttemptControlWake {
      handler(Self.controlTransitionNotification(wake: controlWake))
      return
    }
    if content.body.isEmpty {
      content.title = "Catbird"
      content.body = MLSPushExtensionProcessor.genericFallbackBody
    }
    handler(content)
  }

  private func enrichBlueskyChatPush(
    _ content: UNMutableNotificationContent,
    userInfo: [AnyHashable: Any],
    resolvedRecipientDID: String?,
    contentHandler: @escaping (UNNotificationContent) -> Void
  ) async {
    let senderDid = userInfo["senderDid"] as? String
    let convoId = userInfo["convoId"] as? String
    let messageText = userInfo["messageText"] as? String

    let cached: CachedProfileRow?
    if let senderDid {
      cached = await ProfileCacheDatabase.shared.read(accountDID: resolvedRecipientDID, did: senderDid)
    } else {
      cached = nil
    }
    let knownSenderName = Self.blueskyChatSenderName(
      cachedDisplayName: cached?.displayName,
      cachedHandle: cached?.handle,
      pushTitle: content.title
    )
    if let knownSenderName {
      content.title = knownSenderName
    } else if content.title.isEmpty {
      content.title = String(
        localized: "New Message",
        comment: "Fallback notification title for an incoming chat message when sender profile is not cached."
      )
    }
    content.body = (messageText?.isEmpty == false)
      ? messageText!
      : String(
        localized: "Sent you a message",
        comment: "Fallback notification body when a chat message contains no text preview."
      )
    if let convoId { content.threadIdentifier = "chat:\(convoId)" }
    content.categoryIdentifier = "CHAT_MESSAGE"
    // A push that asks for a sound gets the bird's message call, whichever sound it named.
    if content.sound != nil {
      content.sound = PushNotificationSound.message.notificationSound
    }

    var updatedInfo = content.userInfo
    if let resolvedRecipientDID {
      updatedInfo["recipientDid"] = resolvedRecipientDID
    } else {
      updatedInfo.removeValue(forKey: "recipientDid")
    }
    content.userInfo = updatedInfo

    // The picture of a post the message shares, when the gateway sent one.
    await NotificationImageAttachment.attach(to: content, userInfo: userInfo)

    // Shown as a message from a person, with their picture, whenever the push names them. The
    // picture is one the app saved earlier; nothing about the sender is fetched here.
    guard let senderDid, let convoId, let senderName = knownSenderName else {
      contentHandler(content)
      return
    }
    let appGroupRoot = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: MLSAccountPreferenceKeys.appGroupSuiteName)
    let recipientAccountHash = Self.recipientAccountHash(
      from: userInfo, resolvedRecipientDID: resolvedRecipientDID
    )
    let intent = Self.incomingMessageIntent(
      senderID: Self.canonicalRootDID(senderDid),
      senderName: senderName,
      conversationID: convoId,
      senderAvatar: appGroupRoot.flatMap {
        Self.savedAvatar(forDID: senderDid, recipientAccountHash: recipientAccountHash, container: $0)
      }
    )
    let interaction = Self.incomingMessageInteraction(
      intent: intent, recipientAccountHash: recipientAccountHash
    )
    if interaction.groupIdentifier != nil {
      try? await interaction.donate()
    }
    contentHandler((try? content.updating(from: intent)) ?? content)
  }

  private func resolveChatRecipientDID(
    from userInfo: [AnyHashable: Any],
    wake: PushWakePayload?
  ) -> String? {
    if let did = userInfo["recipientDid"] as? String, !did.isEmpty {
      return did
    }
    if let did = userInfo["recipient_did"] as? String, !did.isEmpty {
      return did
    }
    if let hash = userInfo["recipient_account"] as? String {
      return resolvePublishedAccountDID(fromHash: hash)
    }
    // The gateway wake: version 1 carries the account hash in clear, version 2 seals it,
    // so both go through the decoder rather than reading the raw `catbird` object.
    if let wake {
      return resolvePublishedAccountDID(fromHash: wake.recipientAccountHash)
    }
    return nil
  }

  private func resolvePublishedAccountDID(fromHash hash: String) -> String? {
    let normalizedHash = hash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard normalizedHash.count == 64 else { return nil }
    var candidates = appGroupDefaults?.stringArray(forKey: "knownAccountDIDs") ?? []
    if let ended = appGroupDefaults?.stringArray(forKey: Self.sessionEndedAccountDIDsKey) {
      for did in ended where !candidates.contains(did) {
        candidates.append(did)
      }
    }
    for did in candidates {
      let forms = [did, did.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
      for form in forms where Self.sha256Hex(form) == normalizedHash {
        return did
      }
    }
    return nil
  }

  private static func sha256Hex(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  private static let speechSocialReasons: Set<String> = ["reply", "mention", "quote"]
  private static let passiveReactionReasons: Set<String> = [
    "like", "via_like", "like-via-repost", "repost", "via_repost", "repost-via-repost", "follow",
  ]

  static func isSpeechSocialReason(_ reason: String?) -> Bool {
    guard let reason else { return false }
    return speechSocialReasons.contains(reason)
  }

  static func isPassiveReactionReason(_ reason: String?) -> Bool {
    guard let reason else { return false }
    return passiveReactionReasons.contains(reason)
  }

  static func enrichSocialPush(
    _ content: UNMutableNotificationContent,
    userInfo: [AnyHashable: Any],
    resolvedRecipientDID: String?,
    appGroupContainer: URL? = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: appGroupSuite
    ),
    avatarLoader: ((URL) async -> Data?)? = nil,
    interactionDonator: ((INInteraction) async throws -> Void)? = nil
  ) async -> UNNotificationContent {
    await NotificationImageAttachment.attach(to: content, userInfo: userInfo)

    let reason = userInfo["reason"] as? String
    if isPassiveReactionReason(reason) {
      content.interruptionLevel = .passive
      return content
    }

    guard isSpeechSocialReason(reason) else {
      return content
    }

    content.interruptionLevel = .active

    let actorDID = canonicalRootDID(userInfo["actorDid"] as? String)
    guard !actorDID.isEmpty,
          let senderName = nonEmpty(userInfo["actorLabel"] as? String) ?? nonEmpty(content.title)
    else {
      return content
    }

    let recipientAccountHash = recipientAccountHash(
      from: userInfo,
      resolvedRecipientDID: resolvedRecipientDID
    )
    var avatarData = appGroupContainer.flatMap {
      savedAvatar(forDID: actorDID, recipientAccountHash: recipientAccountHash, container: $0)
    }
    if avatarData == nil,
       let rawAvatarURL = userInfo["actorAvatarUrl"] as? String,
       let avatarURL = NotificationImageAttachment.imageURL(
         from: [NotificationImageAttachment.userInfoKey: rawAvatarURL]
       )
    {
      if let avatarLoader {
        let loaded = await avatarLoader(avatarURL)
        avatarData = loaded?.isEmpty == false ? loaded : nil
      } else {
        avatarData = await NotificationImageAttachment.downloadData(from: rawAvatarURL)
      }
    }

    let conversationID = nonEmpty(content.threadIdentifier)
      ?? "social:\(reason ?? "speech"):\(actorDID)"
    let intent = incomingMessageIntent(
      senderID: actorDID,
      senderName: senderName,
      conversationID: conversationID,
      groupTitle: nil,
      senderAvatar: avatarData
    )
    let interaction = incomingMessageInteraction(
      intent: intent,
      recipientAccountHash: recipientAccountHash
    )
    if interaction.groupIdentifier != nil {
      if let interactionDonator {
        try? await interactionDonator(interaction)
      } else {
        try? await interaction.donate()
      }
    }
    return (try? content.updating(from: intent)) ?? content
  }

  private static func mlsThreadIdentifier(
    for wake: PushWakePayload,
    conversationId: String
  ) -> String {
    "mls-\(wake.recipientAccountHash.lowercased().prefix(16))-\(conversationId)"
  }

  private static func applyFallback(to content: UNMutableNotificationContent, wake: PushWakePayload) {
    content.title = wake.kind.contains("request")
      ? String(localized: "Message Request", comment: "Notification title for an incoming chat message request.")
      : "Catbird"
    content.body = MLSPushExtensionProcessor.genericFallbackBody
    content.threadIdentifier = mlsThreadIdentifier(for: wake, conversationId: wake.conversationId)
    content.categoryIdentifier = "MLS_MESSAGE"
    // The wake carries no sound of its own, so an encrypted message would arrive silently.
    content.sound = PushNotificationSound.message.notificationSound
  }

  /// Strips any `#<deviceId>` credential fragment and normalizes an account DID for same-account checks.
  static func canonicalRootDID(_ did: String?) -> String {
    guard let did else { return "" }
    let trimmed = did.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    let root = String(trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !root.isEmpty else { return "" }
    return ((try? MLSAppGroupStorage.canonicalizeAccountDid(root)) ?? root).lowercased()
  }

  static func isSameAccount(_ senderDID: String?, as recipientAccountDID: String?) -> Bool {
    let lhs = canonicalRootDID(senderDID)
    let rhs = canonicalRootDID(recipientAccountDID)
    return !lhs.isEmpty && lhs == rhs
  }

  /// Returns `true` when a decrypted MLS preview was authored by one of the recipient account's
  /// own sibling devices (matching either `recipientAccountDID` or `wake.recipientAccountHash`).
  /// A generic fallback names no authenticated sender, so it never counts.
  static func isOwnSiblingSender(
    preview: NotificationPreview,
    wake: PushWakePayload,
    recipientAccountDID: String? = nil
  ) -> Bool {
    guard !preview.fallbackGeneric else { return false }
    if preview.isOwnSiblingSender { return true }
    let senderRoot = canonicalRootDID(preview.senderDid)
    guard !senderRoot.isEmpty else { return false }
    if let recipientAccountDID, isSameAccount(senderRoot, as: recipientAccountDID) {
      return true
    }
    let normalizedHash = wake.recipientAccountHash.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return normalizedHash.count == 64 && sha256Hex(senderRoot) == normalizedHash
  }

  /// Apple's managed `com.apple.developer.usernotifications.filtering` entitlement is NOT
  /// provisioned in `NotificationServiceExtension.entitlements`. Primary own-device push
  /// suppression is enforced server-side by excluding `sender_device_id` during push fanout;
  /// without the managed filtering entitlement, NSE cannot silently drop an APNs alert via an
  /// empty `UNNotificationContent()` (which iOS would otherwise render as a blank banner).
  static let hasManagedNotificationFilteringEntitlement = false

  private static func quietedForOwnSiblingDevice(
    wake: PushWakePayload,
    preview: NotificationPreview,
    hasFilteringEntitlement: Bool
  ) -> UNNotificationContent {
    quietedNotification(
      wake: wake,
      groupTitle: preview.groupTitle,
      conversationId: preview.conversationId,
      messageId: preview.messageId,
      copy: QuietCopy(
        body: ownSiblingDeviceBody,
        threadIdentifier: "catbird-own-device-suppressed",
        reasonKey: "suppressedForOwnSiblingDevice"
      ),
      hasFilteringEntitlement: hasFilteringEntitlement
    )
  }

  /// A decrypted control message (a removed reaction, an edit, a read receipt, a delivery ack)
  /// that nobody should be alerted about. Without the managed filtering entitlement the
  /// extension must still deliver something, so it is passive, silent and out of the way.
  private static func quietedForControlMessage(
    wake: PushWakePayload,
    preview: NotificationPreview,
    hasFilteringEntitlement: Bool
  ) -> UNNotificationContent {
    quietedNotification(
      wake: wake,
      groupTitle: preview.groupTitle,
      conversationId: preview.conversationId,
      messageId: preview.messageId,
      copy: controlUpdateCopy,
      hasFilteringEntitlement: hasFilteringEntitlement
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
    quietedNotification(
      wake: wake,
      groupTitle: groupTitle,
      conversationId: wake.conversationId,
      messageId: nil,
      copy: controlUpdateCopy,
      hasFilteringEntitlement: hasFilteringEntitlement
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
    copy: QuietCopy,
    hasFilteringEntitlement: Bool
  ) -> UNNotificationContent {
    if hasFilteringEntitlement {
      return UNNotificationContent()
    }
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
      "recipient_account": wake.recipientAccountHash,
    ]
    if let messageId { info["message_id"] = messageId }
    content.userInfo = info
    return content
  }

  /// The sender's name from the profiles the app has already cached on this device, for a
  /// decrypted preview that carries none. A push names no sender, so the engine learns who
  /// wrote the message only by decrypting it and cannot have looked the name up beforehand.
  /// Local read only: the extension never asks the network who sent an encrypted message.
  static func cachedSenderName(for preview: NotificationPreview, recipientAccountDID: String?) async -> String? {
    guard !preview.fallbackGeneric, Self.nonEmpty(preview.senderDisplayName) == nil else { return nil }
    let senderDID = canonicalRootDID(preview.senderDid)
    guard !senderDID.isEmpty,
          let profile = await ProfileCacheDatabase.shared.read(accountDID: recipientAccountDID, did: senderDID)
    else { return nil }
    return Self.nonEmpty(profile.displayName) ?? Self.nonEmpty(profile.handle).map { "@\($0)" }
  }

  /// Resolves the canonical recipient account hash from a resolved recipient DID or push payload.
  /// Returns `nil` when the recipient account cannot be identified, so callers fail closed.
  static func recipientAccountHash(
    from userInfo: [AnyHashable: Any],
    resolvedRecipientDID: String?
  ) -> String? {
    if let resolvedRecipientDID,
       let hash = ChatAvatarFiles.accountDidHash(for: resolvedRecipientDID)
    {
      return hash
    }
    if let rawHash = userInfo["recipient_account"] as? String {
      return ChatAvatarFiles.normalizedAccountHash(rawHash)
    }
    return nil
  }

  /// The sender's picture as the app saved it earlier for the recipient account, if it did.
  /// A file read only: the extension never fetches a picture when a message arrives, and fails
  /// closed when the recipient account is unknown.
  static func savedSenderAvatar(
    for preview: NotificationPreview,
    recipientAccountHash: String?,
    container: URL
  ) -> Data? {
    guard !preview.fallbackGeneric else { return nil }
    return savedAvatar(
      forDID: preview.senderDid,
      recipientAccountHash: recipientAccountHash,
      container: container
    )
  }

  /// The picture the app saved for `did` under `recipientAccountHash`, if it did. A file read
  /// only; fails closed (`nil`) when `recipientAccountHash` is missing or invalid.
  static func savedAvatar(
    forDID did: String,
    recipientAccountHash: String?,
    container: URL
  ) -> Data? {
    guard let recipientAccountHash,
          let normalizedHash = ChatAvatarFiles.normalizedAccountHash(recipientAccountHash)
    else { return nil }
    let senderDID = canonicalRootDID(did)
    guard !senderDID.isEmpty,
          let fileURL = ChatAvatarFiles.fileURL(
            forDID: senderDID, accountHash: normalizedHash, container: container
          )
    else { return nil }
    let data = try? Data(contentsOf: fileURL)
    return data?.isEmpty == false ? data : nil
  }

  /// Builds an incoming `INInteraction` tagged with the recipient account's hash as
  /// `groupIdentifier` so `AccountLocalDataPurger` can revoke it per account on sign-out.
  static func incomingMessageInteraction(
    intent: INSendMessageIntent,
    recipientAccountHash: String?
  ) -> INInteraction {
    let interaction = INInteraction(intent: intent, response: nil)
    interaction.direction = .incoming
    interaction.groupIdentifier = recipientAccountHash.flatMap(ChatAvatarFiles.normalizedAccountHash)
    return interaction
  }

  /// The title the gateway gives a Bluesky chat push when it could not name the sender
  /// (nest `services/push/decision.rs`, `build_chat_notification`).
  static let gatewayUnnamedChatTitle = "New message"

  /// Who a Bluesky direct message is from: the profile the app cached for the sender, else the
  /// name the gateway already put in the alert title. `nil` when neither names anyone.
  static func blueskyChatSenderName(
    cachedDisplayName: String?,
    cachedHandle: String?,
    pushTitle: String
  ) -> String? {
    if let cachedName = nonEmpty(cachedDisplayName) ?? nonEmpty(cachedHandle) {
      return cachedName
    }
    guard let title = nonEmpty(pushTitle),
          title.caseInsensitiveCompare(gatewayUnnamedChatTitle) != .orderedSame
    else { return nil }
    return title
  }

  /// The name shown for a decrypted message: the engine's, else the cached profile's, else the app's.
  static func senderName(preview: NotificationPreview, cachedSenderName: String?) -> String {
    Self.nonEmpty(preview.senderDisplayName) ?? Self.nonEmpty(cachedSenderName) ?? "Catbird"
  }

  private static func nonEmpty(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
      return nil
    }
    return trimmed
  }

  /// Whether the preview is shown as a message from another person: decrypted, and not one of
  /// the account's own devices.
  static func presentsAsIncomingMessage(
    preview: NotificationPreview,
    wake: PushWakePayload,
    recipientAccountDID: String?
  ) -> Bool {
    !isControlOnlyWake(wake)
      && !preview.fallbackGeneric
      && !isOwnSiblingSender(preview: preview, wake: wake, recipientAccountDID: recipientAccountDID)
      && MLSChatPayloadPreview.notificationBody(forEngineBody: preview.body) != .silent
  }

  /// The intent iOS uses to present the notification as a message from `senderName`. It carries
  /// who and which conversation, never the message text: the text stays in the notification body.
  static func incomingMessageIntent(
    preview: NotificationPreview,
    senderName: String,
    senderAvatar: Data? = nil
  ) -> INSendMessageIntent {
    let senderId = preview.senderDid.isEmpty ? preview.conversationId : canonicalRootDID(preview.senderDid)
    return incomingMessageIntent(
      senderID: senderId,
      senderName: senderName,
      conversationID: preview.conversationId,
      groupTitle: preview.groupTitle,
      senderAvatar: senderAvatar
    )
  }

  /// The same intent for a message whose sender and conversation are already known in the
  /// clear, as they are for a Bluesky direct message.
  static func incomingMessageIntent(
    senderID senderId: String,
    senderName: String,
    conversationID: String,
    groupTitle: String? = nil,
    senderAvatar: Data? = nil
  ) -> INSendMessageIntent {
    let sender = INPerson(
      personHandle: INPersonHandle(value: senderId, type: .unknown),
      nameComponents: nil,
      displayName: senderName,
      image: senderAvatar.map(INImage.init(imageData:)),
      contactIdentifier: nil,
      customIdentifier: senderId
    )
    return INSendMessageIntent(
      recipients: nil,
      outgoingMessageType: .outgoingMessageText,
      content: nil,
      speakableGroupName: groupTitle.map(INSpeakableString.init(spokenPhrase:)),
      conversationIdentifier: conversationID,
      serviceName: "Catbird",
      sender: sender,
      attachments: nil
    )
  }

  /// The chat server's wake for a device that just enrolled on the account and waits for
  /// approval. Its `conversationId` carries the new device's id.
  static let deviceAddedWakeKind = "deviceAdded"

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

  /// "A new device signed in", produced via the shared Rust `catbird-mls` push processor
  /// with what the app needs to open the account's chats, where the waiting device can be
  /// approved or removed.
  static func deviceAddedNotification(
    base: UNMutableNotificationContent,
    wake: PushWakePayload,
    storageRoot: URL? = nil
  ) -> UNNotificationContent {
    let resolvedRoot = storageRoot ?? FileManager.default.temporaryDirectory
    let preview = MLSPushExtensionProcessor.process(
      storageRoot: resolvedRoot,
      accountDidHash: wake.recipientAccountHash,
      keystore: MLSPushReadKeyStore(storageRoot: resolvedRoot),
      transport: nil,
      wake: wake,
      postDarwinNotification: false
    )
    base.title =
      Self.nonEmpty(preview.groupTitle)
      ?? String(
        localized: "New device on your account",
        comment: "Notification title when a new device signs in to the user's encrypted chats."
      )
    base.body =
      Self.nonEmpty(preview.body)
      ?? String(
        localized: "A device just signed in to your encrypted chats. If it isn’t yours, open Catbird to remove it.",
        comment: "Notification body when a new device signs in to the user's encrypted chats."
      )
    base.subtitle = ""
    base.threadIdentifier = "mls-device-added"
    base.categoryIdentifier = ""
    base.sound = .default
    var info = base.userInfo
    info["type"] = "mls_device_added"
    info["protocol_version"] = "2"
    info["device_id"] = preview.conversationId.isEmpty ? wake.conversationId : preview.conversationId
    info["recipient_account"] = wake.recipientAccountHash
    base.userInfo = info
    return base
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

  static func buildCommunicationNotification(
    base: UNMutableNotificationContent,
    preview: NotificationPreview,
    wake: PushWakePayload,
    recipientAccountDID: String? = nil,
    cachedSenderName: String? = nil,
    senderAvatar: Data? = nil,
    hasFilteringEntitlement: Bool = NotificationService.hasManagedNotificationFilteringEntitlement
  ) -> UNNotificationContent {
    // The engine returns text only for a message it decrypted and whose sender leaf matches a
    // DID-rooted device key. `receiptVerified` is false when that message came from the wake
    // alone, with no sequencer receipt fetched: it is shown, and the app syncs it for real on
    // open. Anything the engine could not decrypt arrives as a generic fallback.
    // A control wake never carries a message, whatever the engine made of it.
    if Self.isControlOnlyWake(wake) {
      return Self.controlTransitionNotification(
        wake: wake,
        groupTitle: preview.fallbackGeneric ? nil : preview.groupTitle,
        hasFilteringEntitlement: hasFilteringEntitlement
      )
    }
    guard !preview.fallbackGeneric else {
      return Self.genericChatNotification(base: base, wake: wake)
    }

    if Self.isOwnSiblingSender(preview: preview, wake: wake, recipientAccountDID: recipientAccountDID) {
      return Self.quietedForOwnSiblingDevice(
        wake: wake,
        preview: preview,
        hasFilteringEntitlement: hasFilteringEntitlement
      )
    }

    // The engine returns the raw payload JSON for anything that is not a text message, so the
    // body is turned into words here; control messages are not announced.
    guard let body = MLSChatPayloadPreview.notificationBody(forEngineBody: preview.body).text else {
      return Self.quietedForControlMessage(
        wake: wake,
        preview: preview,
        hasFilteringEntitlement: hasFilteringEntitlement
      )
    }

    let senderName = Self.senderName(preview: preview, cachedSenderName: cachedSenderName)
    base.title = preview.groupTitle ?? senderName
    // In a named group the title is the group, so the sender goes on the second line.
    if preview.groupTitle != nil, senderName != "Catbird" {
      base.subtitle = senderName
    }
    base.body = body
    base.threadIdentifier = mlsThreadIdentifier(for: wake, conversationId: preview.conversationId)
    base.categoryIdentifier = "MLS_MESSAGE"
    base.sound = PushNotificationSound.message.notificationSound
    var info = base.userInfo
    info["type"] = wake.kind.contains("request") ? "mls_message_request" : "mls_message"
    info["protocol_version"] = "2"
    info["convo_id"] = preview.conversationId
    info["message_id"] = preview.messageId
    info["recipient_account"] = wake.recipientAccountHash
    base.userInfo = info

    let intent = Self.incomingMessageIntent(
      preview: preview, senderName: senderName, senderAvatar: senderAvatar)
    return (try? base.updating(from: intent)) ?? base
  }
}
