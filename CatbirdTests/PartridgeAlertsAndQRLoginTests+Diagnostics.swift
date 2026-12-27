import CatbirdMLS
import CatbirdMLSCore
import CryptoKit
import Foundation
import Petrel
import Testing

@testable import Catbird

extension PartridgeAlertsAndQRLoginTests {
  @Test("MLSPeerRepinFormatting splits safety numbers into 5-digit blocks, diffs changes, and tracks 72h hold")
  func peerRepinSafetyNumberBlocksDiffAndHoldCountdown() {
    let previous = "48291 04921 88302 11920 55432 90876 31245 67890 10293 84756 29384 75610"
    let current = "48291 04921 99104 11920 55432 90876 31245 12345 10293 84756 29384 75610"

    let blocks = MLSPeerRepinFormatting.safetyNumberBlocks(from: current)
    #expect(blocks.count == 12)
    #expect(blocks[0] == "48291")
    #expect(blocks[2] == "99104")
    #expect(blocks[7] == "12345")

    let compactBlocks = MLSPeerRepinFormatting.safetyNumberBlocks(from: current.replacingOccurrences(of: " ", with: ""))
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

    // The review presents every digit, including leading zeroes, in the order supplied by the SDK.
    #expect(MLSPeerRepinFormatting.safetyNumberBlocks(from: proposal.safetyNumber).joined(separator: " ") == current)
    #expect(MLSPeerRepinFormatting.safetyNumberBlocks(from: proposal.oldSafetyNumber ?? "")[1] == "04921")
    #expect(MLSPeerRepinFormatting.safetyNumberBlocks(from: "01234-56789-01234-56789-01234-56789").count == 6)
  }

  @Test("Peer review requires a pending change and never marks other peers as reviewed")
  @MainActor
  func peerReviewOnlyTargetsChangedMembers() {
    let controller = MLSConversationDetailController(conversationId: "convo-1")
    #expect(!controller.hasPendingPeerKeyChange("did:plc:alice"))
    controller.peerKeyChangeDIDs = ["did:plc:alice", "did:plc:bob"]
    #expect(controller.hasPendingPeerKeyChange("did:plc:alice#phone"))
    #expect(!controller.hasPendingPeerKeyChange("did:plc:carol"))
    controller.markPeerRepinned("did:plc:alice#phone")
    #expect(!controller.hasPendingPeerKeyChange("did:plc:alice"))
    #expect(controller.hasPendingPeerKeyChange("did:plc:bob"))
  }

  @Test("Only an unlocked current safety number for the selected peer can be confirmed")
  func peerReviewChecksTargetAndHold() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let unlocked = now.addingTimeInterval(1)
    let proposal = PeerRepinProposalInfo(
      did: "did:plc:alice",
      previousSeq: 2,
      oldSafetyNumber: "12345",
      offeredSeq: 3,
      offeredHeadHex: String(repeating: "ab", count: 32),
      safetyNumber: "54321",
      eligibleAtMs: 1_700_000_001_000,
      holdRemainingMs: 1_000
    )
    func head(_ peer: String, previous: Bool = false, at date: Date) -> Data? {
      MLSPeerRepinFormatting.confirmableHead(for: proposal, peerDID: peer, showingPrevious: previous, now: date)
    }
    #expect(head(proposal.did, at: now) == nil)
    #expect(head("did:plc:bob", at: unlocked) == nil)
    #expect(head(proposal.did, previous: true, at: unlocked) == nil)
    #expect(head(proposal.did, at: unlocked) == Data(repeating: 0xab, count: 32))
    var empty = proposal
    empty.safetyNumber = "  "
    #expect(MLSPeerRepinFormatting.confirmableHead(for: empty, peerDID: empty.did, showingPrevious: false) == nil)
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

    let sendFailedAt = Date(timeIntervalSince1970: 1_700_000_000)
    let sendRecoveredAt = sendFailedAt.addingTimeInterval(45)
    let pausedAt = sendFailedAt.addingTimeInterval(120)
    let resumedAt = sendFailedAt.addingTimeInterval(150)

    // Newest-first order matching MLSDiagnostics.recent(limit:)
    let records = [
      MLSDiagnosticRecord(event: .streamResumed, code: "stream_ok", conversationIDPrefix: nil, occurredAt: resumedAt),
      MLSDiagnosticRecord(event: .streamPaused, code: "stream_drop", conversationIDPrefix: nil, occurredAt: pausedAt),
      MLSDiagnosticRecord(
        event: .sendRecovered, code: "send_ok", conversationIDPrefix: "convo123", occurredAt: sendRecoveredAt),
      MLSDiagnosticRecord(
        event: .sendFailed, code: "send_timeout", conversationIDPrefix: "convo123", occurredAt: sendFailedAt)
    ]

    let pairings = MLSDiagnosticInspector.computePairings(for: records)
    #expect(pairings[0]?.role == .recoveryResolution)
    #expect(pairings[0]?.summary.contains("30s") == true)
    #expect(pairings[1]?.role == .recoveredOrigin)
    #expect(pairings[2]?.role == .recoveryResolution)
    #expect(pairings[2]?.summary.contains("45s") == true)
    #expect(pairings[3]?.role == .recoveredOrigin)
  }
}
