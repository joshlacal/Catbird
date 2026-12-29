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

  @Test("Direct per-conversation sender lookup matches messageId and ignores invalid senders")
  func selectSenderByMessageId() {
    let candidates = [
      MLSMessageSenderCandidate(messageId: "msg-1", epoch: 1, seq: 1, senderDid: "unknown"),
      MLSMessageSenderCandidate(messageId: "msg-2", epoch: 1, seq: 2, senderDid: Self.aliceDID),
      MLSMessageSenderCandidate(messageId: "msg-3", epoch: 1, seq: 3, senderDid: "")
    ]

    #expect(
      ForegroundMLSPushEnrichment.selectSenderDID(from: candidates, messageId: "msg-2")
        == Self.aliceDID
    )
    #expect(
      ForegroundMLSPushEnrichment.selectSenderDID(from: candidates, messageId: "msg-1") == nil
    )
    #expect(
      ForegroundMLSPushEnrichment.selectSenderDID(from: candidates, messageId: "msg-3") == nil
    )
  }

  @Test("Direct per-conversation sender lookup falls back to epoch and seq")
  func selectSenderFallsBackToEpochAndSeq() {
    let candidates = [
      MLSMessageSenderCandidate(messageId: "stored-id", epoch: 4, seq: 12, senderDid: Self.bobDID)
    ]

    let sender = ForegroundMLSPushEnrichment.selectSenderDID(
      from: candidates,
      messageId: "different-push-id",
      epoch: 4,
      seq: 12
    )

    #expect(sender == Self.bobDID)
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
}
