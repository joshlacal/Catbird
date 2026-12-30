import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import UserNotifications

@testable import Catbird

private final class EnrichmentCallCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var storage = 0

  var count: Int { lock.withLock { storage } }

  func increment() {
    lock.withLock { storage += 1 }
  }
}

@Suite("Foreground MLS push enrichment")
struct ForegroundMLSPushEnrichmentTests {
  private static let recipientDID = "did:plc:recipient000000000000000"
  private static let aliceDID = "did:plc:alice0000000000000000000"
  private static let bobDID = "did:plc:bob000000000000000000000"

  private func makeScratchDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("ForegroundMLSPushEnrichmentTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func makeJPEGData() throws -> Data {
    let context = try #require(
      CGContext(
        data: nil,
        width: 4,
        height: 4,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
      )
    )
    context.setFillColor(red: 0.15, green: 0.45, blue: 0.85, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
    let image = try #require(context.makeImage())
    let output = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
    )
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
  }

  // MARK: - Conversation title resolution

  @Test("Preferred title favors non-empty preview group title over route title")
  func preferredTitlePrecedence() {
    #expect(
      ForegroundMLSPushEnrichment.preferredTitle(previewTitle: "  Design Crit ", routeTitle: "Old Name")
        == "Design Crit"
    )
    #expect(
      ForegroundMLSPushEnrichment.preferredTitle(previewTitle: "   ", routeTitle: "Route Group")
        == "Route Group"
    )
    #expect(
      ForegroundMLSPushEnrichment.preferredTitle(previewTitle: nil, routeTitle: nil) == nil
    )
  }

  @Test("Known group title skips in-memory and SQLite conversation scans")
  func knownGroupTitleSkipsConversationScans() async {
    let inMemoryCalls = EnrichmentCallCounter()
    let storedCalls = EnrichmentCallCounter()
    let memberCalls = EnrichmentCallCounter()

    let title = await ForegroundMLSPushEnrichment.resolveConversationTitle(
      knownTitle: "Weekend Plans",
      recipientDid: Self.recipientDID,
      inMemoryTitle: {
        inMemoryCalls.increment()
        return "In-Memory Title"
      },
      fetchStoredTitle: {
        storedCalls.increment()
        return "SQLite Title"
      },
      fetchMembers: {
        memberCalls.increment()
        return [Self.recipientDID, Self.aliceDID, Self.bobDID]
      }
    )

    #expect(title == "Weekend Plans")
    #expect(inMemoryCalls.count == 0)
    #expect(storedCalls.count == 0)
    #expect(memberCalls.count == 1)
  }

  @Test("1:1 DM suppresses forwarded known title even with multi-device credentials")
  func directMessageSuppressesKnownTitle() async {
    let storedCalls = EnrichmentCallCounter()

    let title = await ForegroundMLSPushEnrichment.resolveConversationTitle(
      knownTitle: "Alice Old Display Name",
      recipientDid: Self.recipientDID,
      inMemoryTitle: { nil },
      fetchStoredTitle: {
        storedCalls.increment()
        return "Should Not Be Called"
      },
      fetchMembers: {
        [
          "\(Self.recipientDID)#iphone",
          "\(Self.recipientDID)#mac",
          "\(Self.aliceDID)#device1",
          "\(Self.aliceDID)#device2"
        ]
      }
    )

    #expect(title == nil)
    #expect(storedCalls.count == 0)
  }

  @Test("Missing known title checks in-memory conversations before SQLite fallback")
  func missingKnownTitleChecksInMemoryFirst() async {
    let inMemoryCalls = EnrichmentCallCounter()
    let storedCalls = EnrichmentCallCounter()

    let title = await ForegroundMLSPushEnrichment.resolveConversationTitle(
      knownTitle: nil,
      recipientDid: Self.recipientDID,
      inMemoryTitle: {
        inMemoryCalls.increment()
        return "Cached Group"
      },
      fetchStoredTitle: {
        storedCalls.increment()
        return "SQLite Group"
      },
      fetchMembers: { [Self.recipientDID, Self.aliceDID, Self.bobDID] }
    )

    #expect(title == "Cached Group")
    #expect(inMemoryCalls.count == 1)
    #expect(storedCalls.count == 0)
  }

  @Test("Absent title everywhere skips member lookup")
  func absentTitleSkipsMemberLookup() async {
    let memberCalls = EnrichmentCallCounter()

    let title = await ForegroundMLSPushEnrichment.resolveConversationTitle(
      knownTitle: "   ",
      recipientDid: Self.recipientDID,
      inMemoryTitle: { nil },
      fetchStoredTitle: { nil },
      fetchMembers: {
        memberCalls.increment()
        return [Self.recipientDID, Self.aliceDID]
      }
    )

    #expect(title == nil)
    #expect(memberCalls.count == 0)
  }

  // MARK: - Scoped sender DID lookup

  @Test("Direct per-conversation sender lookup prioritizes messageId and ignores invalid senders")
  func selectSenderByMessageId() {
    let candidates = [
      MLSMessageSenderCandidate(messageId: "msg-coord", epoch: 4, seq: 12, senderDid: Self.bobDID),
      MLSMessageSenderCandidate(messageId: "msg-1", epoch: 1, seq: 1, senderDid: "unknown"),
      MLSMessageSenderCandidate(messageId: "msg-2", epoch: 1, seq: 2, senderDid: Self.aliceDID),
      MLSMessageSenderCandidate(messageId: "msg-3", epoch: 1, seq: 3, senderDid: "")
    ]

    #expect(
      ForegroundMLSPushEnrichment.selectSenderDID(
        from: candidates, messageId: "msg-2", epoch: 4, seq: 12
      ) == Self.aliceDID
    )
    #expect(ForegroundMLSPushEnrichment.selectSenderDID(from: candidates, messageId: "msg-1") == nil)
    #expect(ForegroundMLSPushEnrichment.selectSenderDID(from: candidates, messageId: "msg-3") == nil)
  }

  @Test("Direct per-conversation sender lookup falls back to valid epoch and seq")
  func selectSenderFallsBackToEpochAndSeq() {
    let candidates = [
      MLSMessageSenderCandidate(messageId: "zero-id", epoch: 0, seq: 0, senderDid: Self.aliceDID),
      MLSMessageSenderCandidate(messageId: "stored-id", epoch: 4, seq: 12, senderDid: Self.bobDID)
    ]

    #expect(
      ForegroundMLSPushEnrichment.selectSenderDID(
        from: candidates, messageId: "different-push-id", epoch: 4, seq: 12
      ) == Self.bobDID
    )
    #expect(
      ForegroundMLSPushEnrichment.selectSenderDID(
        from: candidates, messageId: "different-push-id", epoch: 0, seq: 0
      ) == Self.aliceDID
    )
  }

  @Test("Direct per-conversation sender lookup rejects negative epoch or seq")
  func selectSenderRejectsNegativeCoordinates() {
    let candidates = [
      MLSMessageSenderCandidate(messageId: "zero-id", epoch: 0, seq: 0, senderDid: Self.aliceDID),
      MLSMessageSenderCandidate(messageId: "neg-id", epoch: -1, seq: 0, senderDid: Self.bobDID)
    ]

    #expect(
      ForegroundMLSPushEnrichment.selectSenderDID(
        from: candidates, messageId: "unmatched", epoch: -1, seq: 0
      ) == nil
    )
    #expect(
      ForegroundMLSPushEnrichment.selectSenderDID(
        from: candidates, messageId: "unmatched", epoch: 0, seq: -1
      ) == nil
    )
  }
}

extension ForegroundMLSPushEnrichmentTests {
  // MARK: - Avatar cache and fallback

  @Test("ChatAvatarFiles cache hit copies to temp attachment without modifying App Group file")
  func localAvatarCacheHitCopiesWithoutNetworkOrMutation() async throws {
    let container = try makeScratchDirectory()
    let tempDir = try makeScratchDirectory()
    defer {
      try? FileManager.default.removeItem(at: container)
      try? FileManager.default.removeItem(at: tempDir)
    }

    let jpeg = try makeJPEGData()
    let cachedURL = try #require(
      ChatAvatarFiles.fileURL(
        forDID: Self.aliceDID,
        accountDID: Self.recipientDID,
        container: container
      )
    )
    try FileManager.default.createDirectory(
      at: cachedURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try jpeg.write(to: cachedURL, options: .atomic)

    let fallbackCalls = EnrichmentCallCounter()
    let environment = ForegroundMLSAvatarEnvironment(
      containerURL: container,
      temporaryDirectory: tempDir,
      fetchFallbackData: { _ in
        fallbackCalls.increment()
        return (jpeg, nil)
      }
    )

    let content = UNMutableNotificationContent()
    let fallbackURL = try #require(URL(string: "https://cdn.bsky.app/img/avatar/plain/alice@jpeg"))
    await ForegroundMLSPushEnrichment.attachProfilePhoto(
      to: content,
      avatarURL: fallbackURL,
      senderDid: Self.aliceDID,
      recipientDid: Self.recipientDID,
      environment: environment
    )

    #expect(fallbackCalls.count == 0)
    #expect(content.attachments.count == 1)
    #expect(content.attachments.first?.identifier == "avatar")
    #expect(FileManager.default.fileExists(atPath: cachedURL.path))
    let preservedBytes = try Data(contentsOf: cachedURL)
    #expect(preservedBytes == jpeg)
  }

  @Test("Cache miss falls back to cached image pipeline loader and tolerates nil URLResponse")
  func cacheMissFallsBackToPipelineLoader() async throws {
    let tempDir = try makeScratchDirectory()
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let jpeg = try makeJPEGData()
    let fallbackCalls = EnrichmentCallCounter()
    let environment = ForegroundMLSAvatarEnvironment(
      containerURL: nil,
      temporaryDirectory: tempDir,
      fetchFallbackData: { _ in
        fallbackCalls.increment()
        return (jpeg, nil)
      }
    )

    let content = UNMutableNotificationContent()
    let fallbackURL = try #require(URL(string: "https://cdn.bsky.app/img/avatar/plain/bob@jpeg"))
    await ForegroundMLSPushEnrichment.attachProfilePhoto(
      to: content,
      avatarURL: fallbackURL,
      senderDid: Self.bobDID,
      recipientDid: Self.recipientDID,
      environment: environment
    )

    #expect(fallbackCalls.count == 1)
    #expect(content.attachments.count == 1)
    #expect(content.attachments.first?.identifier == "avatar")
  }

  // MARK: - Presentation & sender profile helpers

  @Test("Canonical DID trims whitespace, strips device fragments, and rejects blanks")
  func canonicalDIDNormalization() {
    #expect(ForegroundMLSPushEnrichment.canonicalDID("  \(Self.aliceDID)#iphone  ") == Self.aliceDID)
    #expect(ForegroundMLSPushEnrichment.canonicalDID("  \(Self.aliceDID)  #iphone  ") == Self.aliceDID)
    #expect(ForegroundMLSPushEnrichment.canonicalDID(Self.bobDID) == Self.bobDID)
    #expect(ForegroundMLSPushEnrichment.canonicalDID("   ") == nil)
    #expect(ForegroundMLSPushEnrichment.canonicalDID("#iphone") == nil)
    #expect(ForegroundMLSPushEnrichment.canonicalDID("   #iphone  ") == nil)
  }

  @Test("Notification title formats sender, group title, and generic fallback")
  func notificationTitleFormatting() {
    #expect(
      ForegroundMLSPushEnrichment.notificationTitle(senderName: "Alice", conversationTitle: "Design")
        == "Alice in Design"
    )
    #expect(
      ForegroundMLSPushEnrichment.notificationTitle(senderName: "Alice", conversationTitle: nil) == "Alice"
    )
    #expect(
      ForegroundMLSPushEnrichment.notificationTitle(senderName: nil, conversationTitle: "Design") == "Design"
    )
    #expect(
      ForegroundMLSPushEnrichment.notificationTitle(senderName: nil, conversationTitle: "") == "New Message"
    )
  }

  @Test("Decrypted userInfo preserves base fields and marks payload as decrypted")
  func decryptedUserInfoMetadata() {
    let message = ForegroundMLSDecryptedMessage(
      plaintext: "hi",
      convoId: "convo-1",
      messageId: "msg-1",
      recipientDid: Self.recipientDID,
      senderDid: Self.aliceDID,
      conversationTitle: nil,
      epoch: 1,
      seq: 2
    )
    let info = ForegroundMLSPushEnrichment.decryptedUserInfo(
      base: ["custom": "value"],
      message: message,
      canonicalSenderDid: Self.aliceDID
    )
    #expect(info["custom"] as? String == "value")
    #expect(info["_mls_decrypted"] as? Bool == true)
    #expect(info["type"] as? String == "mls_message_decrypted")
    #expect(info["convo_id"] as? String == "convo-1")
    #expect(info["recipient_did"] as? String == Self.recipientDID)
    #expect(info["message_id"] as? String == "msg-1")
    #expect(info["sender_did"] as? String == Self.aliceDID)
  }

  @Test("Sender profile resolution stops at first display name while preserving earlier avatar")
  func senderProfileResolutionOrder() async throws {
    let cachedAvatar = try #require(URL(string: "https://cdn.bsky.app/cached.jpg"))
    let memberCalls = EnrichmentCallCounter()
    let remoteCalls = EnrichmentCallCounter()

    let resolved = await ForegroundMLSPushEnrichment.resolveSenderProfile(
      canonicalSenderDid: Self.aliceDID,
      cachedProfile: { _ in ForegroundMLSSenderProfile(displayName: nil, avatarURL: cachedAvatar) },
      memberProfile: { _ in
        memberCalls.increment()
        return ForegroundMLSSenderProfile(displayName: "Alice", avatarURL: nil)
      },
      remoteProfile: { _ in
        remoteCalls.increment()
        return ForegroundMLSSenderProfile(displayName: "Remote Alice", avatarURL: nil)
      }
    )

    #expect(resolved.displayName == "Alice")
    #expect(resolved.avatarURL == cachedAvatar)
    #expect(memberCalls.count == 1)
    #expect(remoteCalls.count == 0)
  }
}
