import CatbirdMLSCore
import Foundation
import Testing

@testable import Catbird

@Suite("MLS peer re-pin formatting and diagnostics inspector")
struct MLSPeerRepinAndDiagnosticsTests {
  @Test("MLSPeerRepinFormatting splits safety numbers into 5-digit blocks, diffs changes, and tracks 72h hold")
  func peerRepinSafetyNumberBlocksDiffAndHoldCountdown() {
    let previous = "48291 04921 88302 11920 55432 90876 31245 67890 10293 84756 29384 75610"
    let current = "48291 04921 99104 11920 55432 90876 31245 12345 10293 84756 29384 75610"

    let blocks = MLSPeerRepinFormatting.safetyNumberBlocks(from: current)
    #expect(blocks.count == 12)
    #expect(blocks[0] == "48291")
    #expect(blocks[2] == "99104")
    #expect(blocks[7] == "12345")

    let compactBlocks = MLSPeerRepinFormatting.safetyNumberBlocks(
      from: current.replacingOccurrences(of: " ", with: "")
    )
    #expect(compactBlocks == blocks)

    let changed = MLSPeerRepinFormatting.changedBlockIndices(previous: previous, current: current)
    #expect(changed == Set([2, 7]))
    #expect(MLSPeerRepinFormatting.changedBlockIndices(previous: nil, current: current).isEmpty)

    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let remainingMs: Int64 = 18 * 3_600 * 1_000
    let eligibleAtMs = Int64(now.timeIntervalSince1970 * 1_000) + remainingMs
    let proposal = PeerRepinProposalInfo(
      did: "did:plc:alice",
      previousSeq: 2,
      oldSafetyNumber: previous,
      offeredSeq: 3,
      offeredHeadHex: String(repeating: "ab", count: 32),
      safetyNumber: current,
      eligibleAtMs: eligibleAtMs,
      holdRemainingMs: remainingMs
    )
    #expect(MLSPeerRepinFormatting.liveHoldRemainingMs(for: proposal, now: now) == remainingMs)
    #expect(MLSPeerRepinFormatting.holdElapsedFraction(remainingMs: remainingMs) == 0.75)
    #expect(MLSPeerRepinFormatting.holdElapsedFraction(remainingMs: 0) == 1.0)
    #expect(MLSPeerRepinFormatting.unlockTimestampDescription(eligibleAtMs: eligibleAtMs, now: now) != nil)

    let payload = MLSPeerRepinFormatting.qrFingerprintPayload(
      peerDID: "did:plc:alice",
      offeredSeq: 3,
      offeredHeadHex: String(repeating: "AB", count: 32)
    )
    #expect(payload.contains("catbird-mls-key://v1"))
    #expect(payload.contains("did=did:plc:alice"))
    #expect(payload.contains("seq=3"))
    #expect(payload.contains("head=\(String(repeating: "ab", count: 32))"))
    #expect(MLSPeerRepinFormatting.generateQRCode(from: payload) != nil)
  }

  @Test("MLSDiagnosticCategory filters events and MLSDiagnosticInspector pairs newest-first failures with recoveries")
  func diagnosticFilteringAndRecoveryPairing() {
    #expect(MLSDiagnosticCategory.all.matches(.sendFailed))
    #expect(MLSDiagnosticCategory.failures.matches(.sendFailed))
    #expect(!MLSDiagnosticCategory.failures.matches(.streamPaused))
    #expect(MLSDiagnosticCategory.pauses.matches(.streamPaused))
    #expect(MLSDiagnosticCategory.pauses.matches(.rejoinWaiting))
    #expect(MLSDiagnosticCategory.recoveries.matches(.sendRecovered))
    #expect(MLSDiagnosticCategory.recoveries.matches(.streamResumed))

    let firstFailureTime = Date(timeIntervalSince1970: 1_700_000_000)
    let firstRecoveryTime = firstFailureTime.addingTimeInterval(45)
    let pauseTime = firstFailureTime.addingTimeInterval(120)
    let resumeTime = firstFailureTime.addingTimeInterval(150)

    // Newest-first order matching MLSDiagnostics.recent(limit:)
    let records = [
      MLSDiagnosticRecord(
        event: .streamResumed,
        code: "stream_ok",
        conversationIDPrefix: nil,
        occurredAt: resumeTime
      ),
      MLSDiagnosticRecord(
        event: .streamPaused,
        code: "stream_drop",
        conversationIDPrefix: nil,
        occurredAt: pauseTime
      ),
      MLSDiagnosticRecord(
        event: .sendRecovered,
        code: "send_ok",
        conversationIDPrefix: "convo123",
        occurredAt: firstRecoveryTime
      ),
      MLSDiagnosticRecord(
        event: .sendFailed,
        code: "send_timeout",
        conversationIDPrefix: "convo123",
        occurredAt: firstFailureTime
      )
    ]

    let pairings = MLSDiagnosticInspector.computePairings(for: records)
    #expect(pairings[0]?.role == .recoveryResolution)
    #expect(pairings[0]?.summary.contains("30s") == true)
    #expect(pairings[1]?.role == .recoveredOrigin)
    #expect(pairings[2]?.role == .recoveryResolution)
    #expect(pairings[2]?.summary.contains("45s") == true)
    #expect(pairings[3]?.role == .recoveredOrigin)
  }

  @MainActor
  @Test("markPeerRepinned clears peerKeyChangeDIDs for canonicalized peer DID")
  func markPeerRepinnedClearsKeyChangeDIDs() {
    let controller = MLSConversationDetailController(conversationId: "convo-1")
    controller.peerKeyChangeDIDs = ["did:plc:alice#device1", "did:plc:bob"]
    controller.markPeerRepinned("did:plc:alice")
    #expect(controller.peerKeyChangeDIDs == ["did:plc:bob"])
  }
}
