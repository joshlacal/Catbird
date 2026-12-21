import CatbirdMLSCore
import Foundation
import Testing
import UserNotifications
import os

@testable import Catbird

/// Unit tests for `NSEMemoryHeadroomGate` and its integration with `NotificationService`
/// (`Workstream C P0-1`).
@Suite("NSE Memory Headroom Gate")
struct NSEMemoryHeadroomGateTests {
  private static let accountDID = "did:plc:nseheadroomtest01"
  private static let conversationID = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"

  @Test("Default headroom floor is 6 MiB beneath Apple's 24 MiB NSE Jetsam cap")
  func defaultFloorIsSixMiB() {
    #expect(NSEMemoryHeadroomGate.defaultMinimumHeadroomBytes == 6 * 1024 * 1024)
    #expect(NSEMemoryHeadroomGate.default.minimumRequiredBytes == 6 * 1024 * 1024)
  }

  @Test("Sufficient headroom above threshold allows decryption")
  func sufficientHeadroomAllowsDecryption() {
    let threshold = NSEMemoryHeadroomGate.defaultMinimumHeadroomBytes
    let available = threshold + 4 * 1024 * 1024
    let gate = NSEMemoryHeadroomGate(
      minimumRequiredBytes: threshold,
      availableMemoryProvider: { available }
    )

    let decision = gate.evaluate()
    #expect(decision == .allow(availableBytes: available, minimumRequiredBytes: threshold))
    #expect(decision.shouldAllowDecryption)
    #expect(gate.checkAndLogIfDeferred())
  }

  @Test("Low headroom below threshold defers decryption")
  func lowHeadroomDefersDecryption() {
    let threshold = NSEMemoryHeadroomGate.defaultMinimumHeadroomBytes
    for available in [1, 1024 * 1024, threshold - 1] {
      let gate = NSEMemoryHeadroomGate(
        minimumRequiredBytes: threshold,
        availableMemoryProvider: { available }
      )
      let decision = gate.evaluate()
      #expect(
        decision == .deferLowHeadroom(availableBytes: available, minimumRequiredBytes: threshold),
        "Expected deferLowHeadroom for \(available)B < \(threshold)B"
      )
      #expect(!decision.shouldAllowDecryption)
      #expect(!gate.checkAndLogIfDeferred())
    }
  }

  @Test("Exact boundary headroom equal to threshold allows decryption")
  func exactBoundaryAllowsDecryption() {
    let threshold = NSEMemoryHeadroomGate.defaultMinimumHeadroomBytes
    let gate = NSEMemoryHeadroomGate(
      minimumRequiredBytes: threshold,
      availableMemoryProvider: { threshold }
    )

    let decision = gate.evaluate()
    #expect(decision == .allow(availableBytes: threshold, minimumRequiredBytes: threshold))
    #expect(decision.shouldAllowDecryption)
    #expect(gate.checkAndLogIfDeferred())
  }

  @Test("Unavailable or simulator memory reading (0) fails open")
  func unavailableMemoryFailsOpen() {
    let threshold = NSEMemoryHeadroomGate.defaultMinimumHeadroomBytes
    for unavailable in [0, -1] {
      let gate = NSEMemoryHeadroomGate(
        minimumRequiredBytes: threshold,
        availableMemoryProvider: { unavailable }
      )
      let decision = gate.evaluate()
      #expect(decision == .allowUnavailable(minimumRequiredBytes: threshold))
      #expect(decision.shouldAllowDecryption)
      #expect(gate.checkAndLogIfDeferred())
    }

    #if targetEnvironment(simulator) || os(macOS)
      #expect(NSEMemoryHeadroomGate.systemAvailableMemoryBytes() == 0)
      #expect(NSEMemoryHeadroomGate.default.evaluate().shouldAllowDecryption)
    #endif
  }

  @Test("Gate re-samples available memory on every check without caching")
  func gateSamplesFreshValueEachEvaluation() {
    let threshold = NSEMemoryHeadroomGate.defaultMinimumHeadroomBytes
    let readings = OSAllocatedUnfairLock(initialState: [threshold + 1, threshold - 1, threshold])
    let gate = NSEMemoryHeadroomGate(
      minimumRequiredBytes: threshold,
      availableMemoryProvider: {
        readings.withLock { queue in
          queue.isEmpty ? 0 : queue.removeFirst()
        }
      }
    )

    #expect(gate.evaluate() == .allow(availableBytes: threshold + 1, minimumRequiredBytes: threshold))
    #expect(
      gate.evaluate()
        == .deferLowHeadroom(availableBytes: threshold - 1, minimumRequiredBytes: threshold)
    )
    #expect(gate.evaluate() == .allow(availableBytes: threshold, minimumRequiredBytes: threshold))
  }

  @Test("NotificationService allows MLS decryption when headroom exceeds threshold")
  func notificationServiceAllowsDecryptionWhenHeadroomSufficient() async throws {
    let threshold = NSEMemoryHeadroomGate.defaultMinimumHeadroomBytes
    let result = try await runWakeThroughNotificationService(
      availableBytes: threshold + 2 * 1024 * 1024,
      minimumRequiredBytes: threshold
    )

    #expect(result.processorInvocations == 1)
    #expect(result.content.title == "Robin")
    #expect(result.content.body == "See you at six")
    #expect(result.content.userInfo["convo_id"] as? String == Self.conversationID)
    #expect(result.content.userInfo["message_id"] as? String == "b0b00000-0000-4000-8000-000000000099")
  }

  @Test("NotificationService defers with generic wake fallback and skips Rust processor under low headroom")
  func notificationServiceDefersWithGenericFallbackWhenHeadroomLow() async throws {
    let threshold = NSEMemoryHeadroomGate.defaultMinimumHeadroomBytes
    let hash = try MLSAppGroupStorage.accountDidHash(for: Self.accountDID)
    let result = try await runWakeThroughNotificationService(
      availableBytes: threshold - 1,
      minimumRequiredBytes: threshold
    )

    #expect(result.processorInvocations == 0)
    #expect(result.content.title == "Catbird")
    #expect(result.content.body == MLSPushExtensionProcessor.genericFallbackBody)
    #expect(result.content.sound == PushNotificationSound.message.notificationSound)
    #expect(result.content.categoryIdentifier == "MLS_MESSAGE")
    #expect(result.content.userInfo["type"] as? String == "mls_message")
    #expect(result.content.userInfo["protocol_version"] as? String == "2")
    #expect(result.content.userInfo["convo_id"] as? String == Self.conversationID)
    #expect(result.content.userInfo["recipient_account"] as? String == hash)
    #expect(result.content.userInfo["message_id"] == nil)
    #expect(
      result.content.threadIdentifier
        == "mls-\(hash.lowercased().prefix(16))-\(Self.conversationID)"
    )
  }

  @Test("NotificationService keeps a group-change wake quiet under low headroom")
  func notificationServiceKeepsControlWakeQuietUnderLowHeadroom() async throws {
    let threshold = NSEMemoryHeadroomGate.defaultMinimumHeadroomBytes
    let result = try await runWakeThroughNotificationService(
      availableBytes: threshold - 1,
      minimumRequiredBytes: threshold,
      wakeKind: "controlTransition"
    )

    #expect(result.processorInvocations == 0)
    #expect(result.content.title == "Catbird")
    #expect(result.content.body == "Encrypted chat updated")
    #expect(result.content.body != MLSPushExtensionProcessor.genericFallbackBody)
    #expect(result.content.sound == nil)
    #expect(result.content.interruptionLevel == .passive)
    #expect(result.content.userInfo["suppressedForControlMessage"] as? Bool == true)
    #expect(result.content.userInfo["type"] == nil)
    #expect(result.content.userInfo["convo_id"] as? String == Self.conversationID)
  }

  @Test("NotificationService defers message-request wake with request fallback under low headroom")
  func notificationServiceDefersMessageRequestWakeUnderLowHeadroom() async throws {
    let threshold = NSEMemoryHeadroomGate.defaultMinimumHeadroomBytes
    let result = try await runWakeThroughNotificationService(
      availableBytes: 2 * 1024 * 1024,
      minimumRequiredBytes: threshold,
      wakeKind: "message_request"
    )

    #expect(result.processorInvocations == 0)
    #expect(result.content.title == "Message Request")
    #expect(result.content.body == MLSPushExtensionProcessor.genericFallbackBody)
    #expect(result.content.userInfo["type"] as? String == "mls_message_request")
    #expect(result.content.userInfo["convo_id"] as? String == Self.conversationID)
  }

  @Test("NotificationService allows MLS decryption at exact threshold boundary")
  func notificationServiceAllowsDecryptionAtExactBoundary() async throws {
    let threshold = NSEMemoryHeadroomGate.defaultMinimumHeadroomBytes
    let result = try await runWakeThroughNotificationService(
      availableBytes: threshold,
      minimumRequiredBytes: threshold
    )

    #expect(result.processorInvocations == 1)
    #expect(result.content.title == "Robin")
    #expect(result.content.body == "See you at six")
  }

  @Test("NotificationService fails open and invokes processor when available memory is 0 (simulator)")
  func notificationServiceFailsOpenWhenAvailableMemoryIsZero() async throws {
    let threshold = NSEMemoryHeadroomGate.defaultMinimumHeadroomBytes
    let result = try await runWakeThroughNotificationService(
      availableBytes: 0,
      minimumRequiredBytes: threshold
    )

    #expect(result.processorInvocations == 1)
    #expect(result.content.title == "Robin")
    #expect(result.content.body == "See you at six")
  }
}

extension NSEMemoryHeadroomGateTests {
  private struct WakeRunResult {
    let content: UNNotificationContent
    let processorInvocations: Int
  }

  private func makeDecryptedPreview(for wake: PushWakePayload) -> NotificationPreview {
    NotificationPreview(
      messageId: "b0b00000-0000-4000-8000-000000000099",
      conversationId: wake.conversationId,
      senderDid: "did:plc:headroomsender01",
      senderDisplayName: "Robin",
      groupTitle: nil,
      body: "See you at six",
      epoch: 3,
      seq: wake.entrySeq,
      fromCache: false,
      fallbackGeneric: false,
      darwinNotificationName: MLSAppGroupStorage.nseDidCommitDarwinNotification,
      receiptVerified: true,
      isOwnSiblingSender: false
    )
  }

  private func runWakeThroughNotificationService(
    availableBytes: Int,
    minimumRequiredBytes: Int,
    wakeKind: String = "applicationMessage"
  ) async throws -> WakeRunResult {
    let suiteName = "NSEMemoryHeadroomGateTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let tempContainer = FileManager.default.temporaryDirectory
      .appendingPathComponent("nse-headroom-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempContainer, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempContainer) }

    let hash = try MLSAppGroupStorage.accountDidHash(for: Self.accountDID)
    defaults.set([Self.accountDID], forKey: "knownAccountDIDs")

    let content = UNMutableNotificationContent()
    content.userInfo = [
      "conversationId": Self.conversationID,
      "recipientAccountHash": hash,
      "wakeKind": wakeKind,
      "entrySeq": 7,
      "messageId": "msg-7"
    ]
    let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
    let invocations = OSAllocatedUnfairLock(initialState: 0)
    let gate = NSEMemoryHeadroomGate(
      minimumRequiredBytes: minimumRequiredBytes,
      availableMemoryProvider: { availableBytes }
    )
    let service = NotificationService(
      appGroupDefaults: defaults,
      appGroupContainerProvider: { tempContainer },
      memoryHeadroomGate: gate,
      mlsPushProcessor: { _, wake, _, _, _ in
        invocations.withLock { $0 += 1 }
        return makeDecryptedPreview(for: wake)
      }
    )

    let delivered: UNNotificationContent = await withCheckedContinuation { continuation in
      service.didReceive(request) { continuation.resume(returning: $0) }
    }
    withExtendedLifetime(service) {}

    return WakeRunResult(content: delivered, processorInvocations: invocations.withLock { $0 })
  }
}
