import CatbirdMLSCore
import CatbirdShared
import CryptoKit
import Foundation
import Testing
import UserNotifications
import os

@testable import Catbird

private final class StubNSEAppLockKeychain: SharedAppLockKeychainReading, @unchecked Sendable {
  let enabled: Bool

  init(enabled: Bool) {
    self.enabled = enabled
  }

  func read(service: String, account: String, accessGroup: String?) throws -> Data? {
    Data([enabled ? 1 : 0])
  }
}

@Suite("NSE App Lock enforcement")
struct NotificationServiceAppLockTests {
  private static let accountDID = "did:plc:nselockaccount00000000000"
  private static let accountHash = SHA256.hash(data: Data(accountDID.utf8))
    .map { String(format: "%02x", $0) }
    .joined()

  private func deliver(
    _ request: UNNotificationRequest,
    through service: NotificationService
  ) async -> UNNotificationContent {
    let output: UNNotificationContent = await withCheckedContinuation { continuation in
      service.didReceive(request) { continuation.resume(returning: $0) }
    }
    withExtendedLifetime(service) {}
    return output
  }

  private func makeMLSWakeRequest(wakeKind: String = "application") -> UNNotificationRequest {
    let content = UNMutableNotificationContent()
    content.title = "Secret Title"
    content.subtitle = "Secret Subtitle"
    content.body = "Secret Body"
    content.threadIdentifier = "mls-incoming-leak"
    content.categoryIdentifier = "MLS_MESSAGE"
    content.targetContentIdentifier = "secret-target-id"
    content.userInfo = [
      "aps": ["mutable-content": 1],
      "catbird": [
        "recipientAccountHash": Self.accountHash,
        "wakeKind": wakeKind,
        "conversationId": "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
        "generation": 1,
        "seq": 9,
        "epoch": 2,
        "fetchRequired": true
      ] as [String: Any]
    ]
    return UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
  }

  @Test("MLS push wake skips MLSPushExtensionProcessor.process when App Lock is enabled")
  func mlsWakeSkipsDecryptionWhenAppLockEnabled() async throws {
    let suite = "NotificationServiceAppLockTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let reader = SharedAppLockReader(
      keychain: StubNSEAppLockKeychain(enabled: true),
      accessGroup: nil,
      legacyDefaults: nil
    )
    let processorCalls = OSAllocatedUnfairLock(initialState: 0)
    let service = NotificationService(
      appGroupDefaults: defaults,
      appGroupContainerProvider: { FileManager.default.temporaryDirectory },
      mlsPushProcessor: { _, _, _, _, _ in
        processorCalls.withLock { $0 += 1 }
        return NotificationPreview(
          messageId: "msg-1",
          conversationId: "convo-1",
          senderDid: "did:plc:sender",
          senderDisplayName: "Alice",
          groupTitle: nil,
          body: "Decrypted secret body",
          epoch: 3,
          seq: 7,
          fromCache: false,
          fallbackGeneric: false,
          darwinNotificationName: MLSAppGroupStorage.nseDidCommitDarwinNotification,
          receiptVerified: true,
          isOwnSiblingSender: false
        )
      },
      isAppLockEnabled: { reader.isEnabled() }
    )

    let output = await deliver(makeMLSWakeRequest(), through: service)

    #expect(processorCalls.withLock { $0 } == 0, "MLS processor must not run while App Lock is enabled")
    #expect(output.title == "Catbird")
    #expect(output.subtitle.isEmpty)
    #expect(output.body == MLSPushExtensionProcessor.genericFallbackBody)
    #expect(output.attachments.isEmpty)
    #expect(output.threadIdentifier == "catbird-locked")
    #expect(!output.threadIdentifier.contains("aaaaaaaa-bbbb"))
    #expect(output.categoryIdentifier.isEmpty)
    #expect(output.targetContentIdentifier == nil)
    #expect(output.userInfo["convo_id"] as? String == "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee")
    #expect(output.userInfo["recipient_account"] as? String == Self.accountHash)
    #expect(output.userInfo[NotificationService.suppressedForAppLockKey] as? Bool == true)
  }

  @Test("Bluesky DM strips sender and body while keeping routing IDs when App Lock is enabled")
  func blueskyDMStripsSenderAndBodyWhenAppLockEnabled() async throws {
    let suite = "NotificationServiceAppLockTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let reader = SharedAppLockReader(
      keychain: StubNSEAppLockKeychain(enabled: true),
      accessGroup: nil,
      legacyDefaults: nil
    )
    let service = NotificationService(
      appGroupDefaults: defaults,
      isAppLockEnabled: { reader.isEnabled() }
    )

    let content = UNMutableNotificationContent()
    content.title = "Alice"
    content.subtitle = "Private DM"
    content.body = "Meet me at 5pm"
    content.sound = .default
    content.badge = NSNumber(value: 3)
    content.userInfo = [
      "type": "chat_message",
      "senderDid": "did:plc:alice0000000000000000000",
      "convoId": "convo-secret-123",
      "messageText": "Meet me at 5pm",
      "recipientDid": Self.accountDID
    ]
    let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
    let output = await deliver(request, through: service)

    #expect(output.title == "Catbird")
    #expect(output.subtitle.isEmpty)
    #expect(!output.body.contains("Meet me at 5pm"))
    #expect(!output.title.contains("Alice"))
    #expect(output.attachments.isEmpty)
    #expect(output.categoryIdentifier.isEmpty)
    #expect(!output.threadIdentifier.contains("convo-secret-123"))
    #expect(output.badge == NSNumber(value: 3))
    #expect(output.userInfo["messageText"] == nil)
    #expect(output.userInfo["senderDid"] == nil)
    #expect(output.userInfo["convoId"] as? String == "convo-secret-123")
    #expect(output.userInfo["recipientDid"] as? String == Self.accountDID)
    #expect(output.userInfo[NotificationService.suppressedForAppLockKey] as? Bool == true)
  }

  @Test("Passive social notifications keep routing IDs, badge, and passive interruption level when App Lock is enabled")
  func passiveSocialPushPreservesRoutingBadgeAndPassiveLevel() async throws {
    let suite = "NotificationServiceAppLockTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let reader = SharedAppLockReader(
      keychain: StubNSEAppLockKeychain(enabled: true),
      accessGroup: nil,
      legacyDefaults: nil
    )
    let service = NotificationService(
      appGroupDefaults: defaults,
      isAppLockEnabled: { reader.isEnabled() }
    )

    let likeContent = UNMutableNotificationContent()
    likeContent.title = "Alice liked your post"
    likeContent.body = "Secret post text"
    likeContent.badge = NSNumber(value: 7)
    likeContent.interruptionLevel = .active
    likeContent.userInfo = [
      "reason": "like",
      "actorDid": "did:plc:alice0000000000000000000",
      "actorLabel": "Alice",
      "actorAvatarUrl": "https://cdn.bsky.app/avatar.jpg",
      "subjectUri": "at://did:plc:owner/app.bsky.feed.post/123",
      "eventPath": "/notifications/like/123",
      "recipientDid": Self.accountDID
    ]
    let request = UNNotificationRequest(identifier: UUID().uuidString, content: likeContent, trigger: nil)
    let output = await deliver(request, through: service)

    #expect(output.title == "Catbird")
    #expect(!output.body.contains("Secret post text"))
    #expect(output.badge == NSNumber(value: 7))
    #expect(output.interruptionLevel == .passive)
    #expect(output.userInfo["reason"] as? String == "like")
    #expect(output.userInfo["actorDid"] as? String == "did:plc:alice0000000000000000000")
    #expect(output.userInfo["subjectUri"] as? String == "at://did:plc:owner/app.bsky.feed.post/123")
    #expect(output.userInfo["eventPath"] as? String == "/notifications/like/123")
    #expect(output.userInfo["recipientDid"] as? String == Self.accountDID)
    #expect(output.userInfo["actorLabel"] == nil)
    #expect(output.userInfo["actorAvatarUrl"] == nil)
    #expect(output.userInfo[NotificationService.suppressedForAppLockKey] as? Bool == true)
  }

  @Test("Speech social notifications keep routing IDs, badge, and active interruption level when App Lock is enabled")
  func speechSocialPushPreservesRoutingBadgeAndActiveLevel() async throws {
    let suite = "NotificationServiceAppLockTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let reader = SharedAppLockReader(
      keychain: StubNSEAppLockKeychain(enabled: true),
      accessGroup: nil,
      legacyDefaults: nil
    )
    let service = NotificationService(
      appGroupDefaults: defaults,
      isAppLockEnabled: { reader.isEnabled() }
    )

    let replyContent = UNMutableNotificationContent()
    replyContent.title = "Bob replied"
    replyContent.body = "Private reply"
    replyContent.badge = NSNumber(value: 8)
    replyContent.interruptionLevel = .passive
    replyContent.userInfo = [
      "reason": "reply",
      "actorDid": "did:plc:bob000000000000000000000",
      "subjectUri": "at://did:plc:owner/app.bsky.feed.post/456",
      "recipientDid": Self.accountDID
    ]
    let request = UNNotificationRequest(identifier: UUID().uuidString, content: replyContent, trigger: nil)
    let output = await deliver(request, through: service)

    #expect(output.title == "Catbird")
    #expect(!output.body.contains("Private reply"))
    #expect(output.badge == NSNumber(value: 8))
    #expect(output.interruptionLevel == .active)
    #expect(output.userInfo["reason"] as? String == "reply")
    #expect(output.userInfo["actorDid"] as? String == "did:plc:bob000000000000000000000")
    #expect(output.userInfo["subjectUri"] as? String == "at://did:plc:owner/app.bsky.feed.post/456")
    #expect(output.userInfo[NotificationService.suppressedForAppLockKey] as? Bool == true)
  }

  @Test("Device-added security alerts still reach the owner when App Lock is enabled")
  func deviceAddedAlertPreservedWhenAppLockEnabled() async throws {
    let suite = "NotificationServiceAppLockTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let reader = SharedAppLockReader(
      keychain: StubNSEAppLockKeychain(enabled: true),
      accessGroup: nil,
      legacyDefaults: nil
    )
    let service = NotificationService(
      appGroupDefaults: defaults,
      appGroupContainerProvider: { FileManager.default.temporaryDirectory },
      isAppLockEnabled: { reader.isEnabled() }
    )

    let content = UNMutableNotificationContent()
    content.userInfo = [
      "aps": ["mutable-content": 1],
      "catbird": [
        "recipientAccountHash": Self.accountHash,
        "wakeKind": NotificationService.deviceAddedWakeKind,
        "conversationId": "device-xyz-123",
        "generation": 1,
        "seq": 1,
        "epoch": 0,
        "fetchRequired": false
      ] as [String: Any]
    ]
    let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
    let output = await deliver(request, through: service)

    #expect(output.userInfo["type"] as? String == "mls_device_added")
    #expect(output.threadIdentifier == "mls-device-added")
    #expect(output.userInfo[NotificationService.suppressedForAppLockKey] == nil)
  }
}

extension NotificationServiceAppLockTests {
  @Test("MLS message request wake strips request title and thread/category metadata under App Lock")
  func mlsMessageRequestWakeDoesNotLeakMetadataWhenAppLockEnabled() async throws {
    let suite = "NotificationServiceAppLockTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let reader = SharedAppLockReader(
      keychain: StubNSEAppLockKeychain(enabled: true),
      accessGroup: nil,
      legacyDefaults: nil
    )
    let service = NotificationService(
      appGroupDefaults: defaults,
      appGroupContainerProvider: { FileManager.default.temporaryDirectory },
      isAppLockEnabled: { reader.isEnabled() }
    )

    let output = await deliver(makeMLSWakeRequest(wakeKind: "message_request"), through: service)

    #expect(output.title == "Catbird")
    #expect(output.subtitle.isEmpty)
    #expect(output.body == MLSPushExtensionProcessor.genericFallbackBody)
    #expect(output.attachments.isEmpty)
    #expect(output.threadIdentifier == "catbird-locked")
    #expect(!output.threadIdentifier.contains("aaaaaaaa-bbbb"))
    #expect(output.categoryIdentifier.isEmpty)
    #expect(output.targetContentIdentifier == nil)
    #expect(output.userInfo["type"] as? String == "mls_message_request")
    #expect(output.userInfo[NotificationService.suppressedForAppLockKey] as? Bool == true)
  }
}
