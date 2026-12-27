import CatbirdMLSCore
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import SwiftUI

// MARK: - Formatting Helpers (Pure & Unit-Testable)

enum MLSPeerRepinFormatting {
  /// Standard 72-hour chain-reset hold duration in milliseconds.
  static let holdDurationMs: Int64 = 72 * 3_600 * 1_000

  private static let qrContext = CIContext()

  /// Parses a 64-character hexadecimal SHA-256 head into 32 raw bytes.
  static func decodeHeadHex(_ hex: String) -> Data? {
    let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count == 64 else { return nil }
    var data = Data()
    data.reserveCapacity(32)
    var index = trimmed.startIndex
    while index < trimmed.endIndex {
      let next = trimmed.index(index, offsetBy: 2)
      guard let byte = UInt8(trimmed[index..<next], radix: 16) else { return nil }
      data.append(byte)
      index = next
    }
    return data.count == 32 ? data : nil
  }

  /// Splits a safety number into grouped 5-digit blocks (typically 12 blocks for 60 digits).
  static func safetyNumberBlocks(from safetyNumber: String) -> [String] {
    let trimmed = safetyNumber.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }

    let tokens =
      trimmed
      .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-")))
      .filter { !$0.isEmpty }

    if tokens.count > 1 && tokens.allSatisfy({ $0.count == 5 }) {
      return tokens
    }

    let compact = trimmed.filter { $0.isNumber || $0.isLetter }
    guard !compact.isEmpty else { return tokens }

    var blocks: [String] = []
    blocks.reserveCapacity((compact.count + 4) / 5)
    var index = compact.startIndex
    while index < compact.endIndex {
      let end = compact.index(index, offsetBy: 5, limitedBy: compact.endIndex) ?? compact.endIndex
      blocks.append(String(compact[index..<end]))
      index = end
    }
    return blocks
  }

  /// Returns the zero-based indices of blocks that changed between the previous and current safety numbers.
  static func changedBlockIndices(previous: String?, current: String) -> Set<Int> {
    guard let previous, !previous.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return []
    }
    let oldBlocks = safetyNumberBlocks(from: previous)
    let newBlocks = safetyNumberBlocks(from: current)
    guard !oldBlocks.isEmpty, !newBlocks.isEmpty else { return [] }

    var changed: Set<Int> = []
    for index in newBlocks.indices {
      if index >= oldBlocks.count || oldBlocks[index] != newBlocks[index] {
        changed.insert(index)
      }
    }
    return changed
  }

  /// Live remaining hold milliseconds derived from `eligibleAtMs` without weakening hold enforcement.
  static func liveHoldRemainingMs(for proposal: PeerRepinProposalInfo, now: Date = Date()) -> Int64 {
    guard proposal.holdRemainingMs > 0 else { return 0 }
    if proposal.eligibleAtMs > 0 {
      let nowMs = Int64(now.timeIntervalSince1970 * 1_000)
      return max(0, proposal.eligibleAtMs - nowMs)
    }
    return proposal.holdRemainingMs
  }

  /// Confirm only the current proposal for the peer whose key changed.
  static func confirmableHead(
    for proposal: PeerRepinProposalInfo, peerDID: String, showingPrevious: Bool, now: Date = Date()
  ) -> Data? {
    guard !showingPrevious, !peerDID.isEmpty, proposal.did == peerDID,
      liveHoldRemainingMs(for: proposal, now: now) == 0
    else { return nil }
    return decodeHeadHex(proposal.offeredHeadHex)
  }

  /// Clamped 0...1 elapsed progress fraction across the 72-hour chain-reset hold.
  static func holdElapsedFraction(remainingMs: Int64, totalMs: Int64 = holdDurationMs) -> Double {
    guard totalMs > 0 else { return 1.0 }
    let clampedRemaining = min(max(remainingMs, 0), totalMs)
    return 1.0 - (Double(clampedRemaining) / Double(totalMs))
  }

  /// Human-readable remaining hold duration when the 72-hour chain-reset hold is active.
  static func holdRemainingDescription(milliseconds: Int64) -> String? {
    guard milliseconds > 0 else { return nil }
    let totalMinutes = max(1, Int((milliseconds + 59_999) / 60_000))
    let hours = totalMinutes / 60
    let minutes = totalMinutes % 60
    if hours >= 24 {
      let days = hours / 24
      let remHours = hours % 24
      if remHours > 0 {
        return String(
          localized: "\(days)d \(remHours)h remaining",
          comment: "Remaining 72-hour hold time in days and hours before peer re-pin is allowed"
        )
      }
      return String(
        localized: "\(days)d remaining",
        comment: "Remaining 72-hour hold time in days before peer re-pin is allowed"
      )
    }
    if hours > 0 {
      return String(
        localized: "\(hours)h \(minutes)m remaining",
        comment: "Remaining hold time in hours and minutes before peer re-pin is allowed"
      )
    }
    return String(
      localized: "\(minutes)m remaining",
      comment: "Remaining hold time in minutes before peer re-pin is allowed"
    )
  }

  /// Human-readable unlock timestamp for the 72-hour hold (e.g. "Unlocks tomorrow at 4:15 PM").
  static func unlockTimestampDescription(
    eligibleAtMs: Int64,
    now: Date = Date(),
    calendar: Calendar = .current
  ) -> String? {
    guard eligibleAtMs > 0 else { return nil }
    let unlockDate = Date(timeIntervalSince1970: TimeInterval(eligibleAtMs) / 1_000)
    let timeText = unlockDate.formatted(date: .omitted, time: .shortened)
    if calendar.isDate(unlockDate, inSameDayAs: now) {
      return String(
        localized: "Unlocks today at \(timeText)",
        comment: "Unlock timestamp when the 72-hour safety key hold ends today"
      )
    }
    if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
      calendar.isDate(unlockDate, inSameDayAs: tomorrow)
    {
      return String(
        localized: "Unlocks tomorrow at \(timeText)",
        comment: "Unlock timestamp when the 72-hour safety key hold ends tomorrow"
      )
    }
    let fullText = unlockDate.formatted(date: .abbreviated, time: .shortened)
    return String(
      localized: "Unlocks \(fullText)",
      comment: "Unlock timestamp when the 72-hour safety key hold ends on a future date"
    )
  }

  /// Encodes the offered peer safety key head into a structured QR fingerprint payload.
  static func qrFingerprintPayload(peerDID: String, offeredSeq: UInt64, offeredHeadHex: String) -> String {
    let trimmedHead = offeredHeadHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    var components = URLComponents()
    components.scheme = "catbird-mls-key"
    components.host = "v1"
    components.queryItems = [
      URLQueryItem(name: "did", value: peerDID),
      URLQueryItem(name: "seq", value: String(offeredSeq)),
      URLQueryItem(name: "head", value: trimmedHead)
    ]
    return components.string ?? "catbird-mls-key://v1?did=\(peerDID)&seq=\(offeredSeq)&head=\(trimmedHead)"
  }

  /// Generates a crisp QR code image from the given safety key fingerprint payload.
  static func generateQRCode(from payload: String) -> CGImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(payload.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage else { return nil }
    let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
    return qrContext.createCGImage(scaled, from: scaled.extent)
  }
}

// MARK: - Reusable Non-Blocking Thread Security Banners (iOS & macOS)

struct MLSConversationSecurityBanners: View {
  let unexpectedOwnLeafDeviceIDs: [String]
  let peerKeyChangeDIDs: [String]
  let peerDisplayName: (String) -> String
  let onReviewDevices: () -> Void
  let onReviewPeerKey: (String) -> Void

  var body: some View {
    VStack(spacing: Space.sm) {
      if !unexpectedOwnLeafDeviceIDs.isEmpty {
        CatbirdNotice(
          tone: .danger,
          title: Text(
            String(
              localized: "Unrecognized Device Joined This Chat",
              comment: "Thread banner title when an unrecognized own-account device leaf joins the conversation."
            )
          ),
          message: Text(
            String(
              localized:
                "A device on your account that this device doesn’t recognize was added to this conversation. Review and revoke it immediately if it isn’t yours.",
              comment: "Thread banner message when an unrecognized own-account leaf joins the conversation."
            )
          ),
          actionTitle: Text(
            String(
              localized: "Review & Revoke",
              comment: "Thread banner button opening device management to revoke an unrecognized device."
            )
          ),
          action: onReviewDevices
        )
        .accessibilityIdentifier("mls-unexpected-own-leaf-banner")
      }

      ForEach(peerKeyChangeDIDs, id: \.self) { peerDID in
        let name = peerDisplayName(peerDID)
        CatbirdNotice(
          tone: .warning,
          title: Text(
            String(
              localized: "\(name)’s Safety Key Changed",
              comment: "Thread banner title when a conversation peer's identity/safety key changes."
            )
          ),
          message: Text(
            String(
              localized:
                "You can keep chatting, or review and re-pin \(name)’s new safety key to confirm it’s really them.",
              comment: "Thread banner body explaining non-blocking peer safety key review and re-pin."
            )
          ),
          actionTitle: Text(
            String(
              localized: "Review Safety Key",
              comment: "Thread banner button opening the peer safety key re-pin sheet."
            )
          ),
          action: { onReviewPeerKey(peerDID) }
        )
        .accessibilityIdentifier("mls-peer-key-changed-banner-\(peerDID)")
      }
    }
  }
}

// MARK: - Peer Safety Key Target

struct MLSPeerRepinTarget: Identifiable, Equatable, Sendable {
  let peerDID: String
  let displayName: String
  var handle: String?

  var id: String { peerDID }
}
