import CatbirdMLSCore
import CryptoKit
import Foundation
import Intents
import Testing
import UserNotifications

@testable import Catbird

/// Speech vs. passive reaction presentation and signed-out suppression for social
/// push notifications handled by `NotificationServiceExtension`.
@Suite("Social Notification Presentation")
struct SocialNotificationPresentationTests {
  private static let accountA = "did:plc:socialrecipienta00000001"
  private static let accountB = "did:plc:socialrecipientb00000002"
  private static let robinDID = "did:plc:robinspeaker000000000001"
  private static let sampleJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46])

  @Test("Only reply, mention, and quote classify as social speech")
  func speechReasonClassification() {
    for speech in ["reply", "mention", "quote"] {
      #expect(NotificationService.isSpeechSocialReason(speech), "\(speech)")
      #expect(!NotificationService.isPassiveReactionReason(speech), "\(speech)")
    }
    for reaction in ["like", "via_like", "like-via-repost", "repost", "via_repost", "repost-via-repost", "follow"] {
      #expect(NotificationService.isPassiveReactionReason(reaction), "\(reaction)")
      #expect(!NotificationService.isSpeechSocialReason(reaction), "\(reaction)")
    }
    for other in ["activity_post", "activity_reply", "starterpack-joined", "verified", nil] as [String?] {
      #expect(!NotificationService.isSpeechSocialReason(other), "\(String(describing: other))")
      #expect(!NotificationService.isPassiveReactionReason(other), "\(String(describing: other))")
    }
  }

  @Test(
    "Signed-out social speech and reaction pushes are neutralized before fetching images or avatars",
    arguments: ["reply", "like"]
  )
  func signedOutSocialPushIsNeutralized(reason: String) async {
    let suiteName = "SocialNotificationPresentationTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    defaults.set(Self.accountB, forKey: NotificationService.pushActiveAccountDIDKey)
    defaults.set([Self.accountA], forKey: NotificationService.sessionEndedAccountDIDsKey)
    defaults.set([Self.accountA, Self.accountB], forKey: "knownAccountDIDs")

    let content = UNMutableNotificationContent()
    content.title = reason == "reply" ? "Robin replied" : "big al liked your post"
    content.subtitle = reason == "reply" ? "Replied to you" : "Your post"
    content.body = reason == "reply" ? "Sure, switching now!" : "\u{201C}can you change your language...\u{201D}"
    content.interruptionLevel = reason == "reply" ? .active : .passive
    content.threadIdentifier = "\(reason)s:1111222233334444:aaaabbbbccccddddeeeeffff"
    content.userInfo = [
      "reason": reason,
      "recipientDid": Self.accountA,
      "actorDid": Self.robinDID,
      "actorLabel": "Robin",
      "actorAvatarUrl": "https://cdn.bsky.app/img/avatar/plain/\(Self.robinDID)/bafy@jpeg",
      "imageUrl": "https://cdn.bsky.app/img/feed_thumbnail/plain/\(Self.robinDID)/bafy@jpeg",
    ]

    let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
    let service = NotificationService(appGroupDefaults: defaults)
    let output: UNNotificationContent = await withCheckedContinuation { continuation in
      service.didReceive(request) { continuation.resume(returning: $0) }
    }
    withExtendedLifetime(service) {}

    #expect(output.title == "Catbird")
    #expect(output.subtitle.isEmpty)
    #expect(output.body == "New activity")
    #expect(output.interruptionLevel == .passive)
    #expect(output.attachments.isEmpty)
    #expect(output.threadIdentifier == "catbird-suppressed")
    #expect(output.userInfo["suppressedForSignedOutAccount"] as? Bool == true)
    #expect(output.userInfo["recipientDid"] == nil)
    #expect(output.userInfo["actorDid"] == nil)
  }

  @Test(
    "Passive reaction banners preserve subtitle and curly-quoted body without communication intents",
    arguments: [
      ("like", "big al liked your post", "Your post", "\u{201C}can you change your language from russian...\u{201D}"),
      ("via_like", "big al liked your repost", "Your repost", "\u{201C}quoted thought\u{201D}"),
      ("like-via-repost", "big al liked your repost", "Your repost", "\u{201C}quoted thought\u{201D}"),
      ("repost", "big al reposted your post", "Your post", "\u{201C}can you change your language from russian...\u{201D}"),
      ("via_repost", "big al reposted your repost", "Your repost", "\u{201C}quoted thought\u{201D}"),
      ("repost-via-repost", "big al reposted your repost", "Your repost", "\u{201C}quoted thought\u{201D}"),
      ("follow", "big al", "", "Followed you"),
    ]
  )
  func passiveReactionPreservesQuoteAndStaysPassive(
    reason: String,
    title: String,
    subtitle: String,
    body: String
  ) async {
    let mutable = UNMutableNotificationContent()
    mutable.title = title
    mutable.subtitle = subtitle
    mutable.body = body
    // Even if incoming content defaulted to .active before NSE ran for an image push, NSE enforces .passive.
    mutable.interruptionLevel = .active
    mutable.threadIdentifier = "\(reason)s:1111222233334444:aaaabbbbccccddddeeeeffff"
    let userInfo: [AnyHashable: Any] = [
      "reason": reason,
      "recipientDid": Self.accountA,
      "actorDid": "did:plc:bigal0000000000000000001",
      "actorLabel": "big al",
      "actorAvatarUrl": "https://cdn.bsky.app/img/avatar/plain/did:plc:bigal/bafy@jpeg",
    ]
    mutable.userInfo = userInfo

    let loaderBox = LockedURLs()
    let output = await NotificationService.enrichSocialPush(
      mutable,
      userInfo: userInfo,
      resolvedRecipientDID: Self.accountA,
      avatarLoader: { url in
        loaderBox.append(url)
        return Self.sampleJPEG
      }
    )

    #expect(output.interruptionLevel == .passive)
    #expect(output.title == title)
    #expect(output.subtitle == subtitle)
    #expect(output.body == body)
    #expect(output.threadIdentifier == "\(reason)s:1111222233334444:aaaabbbbccccddddeeeeffff")
    // Reactions must never fetch speaker avatars or build INSendMessageIntent.
    #expect(loaderBox.urls.isEmpty)
  }

  @Test(
    "Social speech builds INSendMessageIntent, tags INInteraction by recipient hash, and preserves context subtitle",
    arguments: [
      ("reply", "Robin replied", "Replied to you", "replies:1111222233334444:aaaabbbbccccddddeeeeffff"),
      ("mention", "Robin mentioned you", "Mentioned you", "mentions:1111222233334444:aaaabbbbccccddddeeeeffff"),
      ("quote", "Robin quoted your post", "Quoted your post", "quotes:1111222233334444:aaaabbbbccccddddeeeeffff"),
    ]
  )
  func socialSpeechUpgradesToCommunicationNotification(
    reason: String,
    rawTitle: String,
    expectedSubtitle: String,
    threadId: String
  ) async throws {
    let container = FileManager.default.temporaryDirectory
      .appendingPathComponent("social-speech-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: container) }

    let mutable = UNMutableNotificationContent()
    mutable.title = rawTitle
    mutable.subtitle = expectedSubtitle
    mutable.body = "Sure, switching now!"
    mutable.interruptionLevel = .passive
    mutable.threadIdentifier = threadId

    let avatarURL = "https://cdn.bsky.app/img/avatar/plain/\(Self.robinDID)/bafyavatar"
    let userInfo: [AnyHashable: Any] = [
      "reason": reason,
      "recipientDid": Self.accountA,
      "actorDid": "\(Self.robinDID)#device-1",
      "actorLabel": "Robin",
      "actorAvatarUrl": avatarURL,
    ]
    mutable.userInfo = userInfo

    let loaderBox = LockedURLs()
    let donatedBox = LockedInteractions()

    let output = await NotificationService.enrichSocialPush(
      mutable,
      userInfo: userInfo,
      resolvedRecipientDID: Self.accountA,
      appGroupContainer: container,
      avatarLoader: { url in
        loaderBox.append(url)
        return Self.sampleJPEG
      },
      interactionDonator: { interaction in
        donatedBox.append(interaction)
      }
    )

    #expect(output.interruptionLevel == .active)
    #expect(output.subtitle == expectedSubtitle)
    #expect(output.body == "Sure, switching now!")
    #expect(output.threadIdentifier == threadId)
    #expect(loaderBox.urls.map(\.absoluteString) == [avatarURL + "@jpeg"])

    let interaction = try #require(donatedBox.interactions.first)
    let expectedHash = try MLSAppGroupStorage.accountDidHash(for: Self.accountA)
    #expect(interaction.groupIdentifier == expectedHash)
    #expect(interaction.direction == .incoming)

    let intent = try #require(interaction.intent as? INSendMessageIntent)
    #expect(intent.sender?.displayName == "Robin")
    #expect(intent.sender?.customIdentifier == Self.robinDID)
    #expect(intent.sender?.image != nil)
    #expect(intent.conversationIdentifier == threadId)
    #expect(intent.speakableGroupName == nil)
    #expect(intent.serviceName == "Catbird")
    #expect(intent.content == nil)
  }

  @Test("Social speech prefers locally saved ChatAvatarFiles avatar before network download")
  func socialSpeechPrefersSavedLocalAvatar() async throws {
    let container = FileManager.default.temporaryDirectory
      .appendingPathComponent("social-local-avatar-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: container) }

    let accountHash = try #require(ChatAvatarFiles.accountDidHash(for: Self.accountA))
    let accountDir = try #require(
      ChatAvatarFiles.accountDirectory(forAccountHash: accountHash, container: container)
    )
    try FileManager.default.createDirectory(at: accountDir, withIntermediateDirectories: true)
    let avatarFile = try #require(
      ChatAvatarFiles.fileURL(forDID: Self.robinDID, accountHash: accountHash, container: container)
    )
    try Self.sampleJPEG.write(to: avatarFile)

    let mutable = UNMutableNotificationContent()
    mutable.title = "Robin replied"
    mutable.subtitle = "Replied to you"
    mutable.body = "Cached avatar path"
    mutable.threadIdentifier = "replies:1111222233334444:aaaabbbbccccddddeeeeffff"
    let userInfo: [AnyHashable: Any] = [
      "reason": "reply",
      "recipientDid": Self.accountA,
      "actorDid": Self.robinDID,
      "actorLabel": "Robin",
      "actorAvatarUrl": "https://cdn.bsky.app/img/avatar/plain/\(Self.robinDID)/bafy@jpeg",
    ]
    mutable.userInfo = userInfo

    let loaderBox = LockedURLs()
    let donatedBox = LockedInteractions()

    _ = await NotificationService.enrichSocialPush(
      mutable,
      userInfo: userInfo,
      resolvedRecipientDID: Self.accountA,
      appGroupContainer: container,
      avatarLoader: { url in
        loaderBox.append(url)
        return nil
      },
      interactionDonator: { interaction in
        donatedBox.append(interaction)
      }
    )

    // Saved local avatar hit means zero network fetches!
    #expect(loaderBox.urls.isEmpty)
    let intent = try #require(donatedBox.interactions.first?.intent as? INSendMessageIntent)
    #expect(intent.sender?.image != nil)
  }

  @Test("Off-CDN actorAvatarUrl is rejected without invoking network loader")
  func offCDNAvatarURLIsRejected() async throws {
    let container = FileManager.default.temporaryDirectory
      .appendingPathComponent("social-offcdn-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: container) }

    #expect(await NotificationImageAttachment.downloadData(from: "https://evil.example/a.jpg", timeout: 3) == nil)
    #expect(await NotificationImageAttachment.downloadData(from: "http://cdn.bsky.app/img/a.jpg", timeout: 3) == nil)

    let mutable = UNMutableNotificationContent()
    mutable.title = "Robin replied"
    mutable.subtitle = "Replied to you"
    mutable.body = "Hello"
    mutable.threadIdentifier = "replies:1111222233334444:aaaabbbbccccddddeeeeffff"
    let userInfo: [AnyHashable: Any] = [
      "reason": "reply",
      "recipientDid": Self.accountA,
      "actorDid": Self.robinDID,
      "actorLabel": "Robin",
      "actorAvatarUrl": "https://evil.example/a.jpg",
    ]
    mutable.userInfo = userInfo

    let loaderBox = LockedURLs()
    let donatedBox = LockedInteractions()

    let output = await NotificationService.enrichSocialPush(
      mutable,
      userInfo: userInfo,
      resolvedRecipientDID: Self.accountA,
      appGroupContainer: container,
      avatarLoader: { url in
        loaderBox.append(url)
        return Self.sampleJPEG
      },
      interactionDonator: { interaction in
        donatedBox.append(interaction)
      }
    )

    #expect(loaderBox.urls.isEmpty)
    #expect(output.interruptionLevel == .active)
    #expect(output.subtitle == "Replied to you")
    let intent = try #require(donatedBox.interactions.first?.intent as? INSendMessageIntent)
    #expect(intent.sender?.displayName == "Robin")
    #expect(intent.sender?.image == nil)
  }
}

private final class LockedURLs: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [URL] = []
  var urls: [URL] { lock.withLock { storage } }
  func append(_ url: URL) { lock.withLock { storage.append(url) } }
}

private final class LockedInteractions: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [INInteraction] = []
  var interactions: [INInteraction] { lock.withLock { storage } }
  func append(_ interaction: INInteraction) { lock.withLock { storage.append(interaction) } }
}
