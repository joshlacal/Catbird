import CatbirdMLSCore
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import SwiftUI

// MARK: - Formatting Helpers (Pure & Unit-Testable)

enum MLSPeerRepinFormatting {
  /// Standard 72-hour chain-reset hold duration in milliseconds.
  static let holdDurationMs: Int64 = 72 * 3_600 * 1_000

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

    let tokens = trimmed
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
  static func unlockTimestampDescription(eligibleAtMs: Int64, now: Date = Date(), calendar: Calendar = .current) -> String? {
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
    let context = CIContext()
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(payload.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage else { return nil }
    let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
    return context.createCGImage(scaled, from: scaled.extent)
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

// MARK: - Peer Safety Key Review & Re-Pin Sheet

struct MLSPeerRepinTarget: Identifiable, Equatable, Sendable {
  let peerDID: String
  let displayName: String
  var handle: String? = nil

  var id: String { peerDID }
}

private enum MLSVerificationMode: String, CaseIterable, Identifiable {
  case compareNumbers
  case scanQR

  var id: String { rawValue }

  var title: String {
    switch self {
    case .compareNumbers:
      return String(localized: "Compare Numbers", comment: "Segmented tab to verify safety key digits")
    case .scanQR:
      return String(localized: "Scan QR", comment: "Segmented tab to verify safety key via QR fingerprint")
    }
  }
}

@MainActor
struct MLSPeerRepinSheet: View {
  let target: MLSPeerRepinTarget
  let coordinator: MLSClientCoordinator?
  let onConfirmed: (String) -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dismiss) private var dismiss

  @State private var proposal: PeerRepinProposalInfo?
  @State private var isLoading = true
  @State private var isConfirming = false
  @State private var errorMessage: String?
  @State private var verificationMode: MLSVerificationMode = .compareNumbers
  @State private var verifiedBlockIndices: Set<Int> = []
  @State private var showPreviousNumber = false

  private static let gridColumns = Array(
    repeating: GridItem(.flexible(), spacing: Space.sm),
    count: 3
  )

  var body: some View {
    NavigationStack {
      TimelineView(.periodic(from: .now, by: 30)) { timeline in
        ScrollView {
          VStack(alignment: .leading, spacing: Space.lg) {
            identityHeader

            if let errorMessage {
              CatbirdNotice(tone: .danger, message: Text(errorMessage))
                .accessibilityIdentifier("mls-peer-repin-error")
            }

            if isLoading {
              loadingCard
            } else if let proposal {
              proposalDetails(proposal, now: timeline.date)
            }
          }
          .padding(Space.screenMargin)
        }
        .background(catbirdTheme.surface(.canvas))
        .safeAreaInset(edge: .bottom, spacing: 0) {
          if let proposal {
            confirmFooter(proposal, now: timeline.date)
          }
        }
      }
      .navigationTitle(String(localized: "Review Safety Key"))
      .modifier(BackupInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(String(localized: "Close"), role: .cancel) {
            dismiss()
          }
        }
      }
    }
    .catbirdSheetChrome(detents: [.large])
    .task(id: target.peerDID) {
      await loadProposal()
    }
  }

  // MARK: - Identity Header

  private var identityHeader: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(target.displayName)
            .appFont(AppTextRole.headline)
            .foregroundStyle(catbirdTheme.text(.primary))
            .lineLimit(1)

          if let subtitle = identitySubtitle {
            Text(verbatim: subtitle)
              .appFont(AppTextRole.footnote)
              .foregroundStyle(catbirdTheme.text(.secondary))
              .lineLimit(1)
              .textSelection(.enabled)
          }
        }

        Spacer(minLength: Space.sm)

        if let epochLine = epochTransitionLine {
          Text(epochLine)
            .appFont(AppTextRole.footnote)
            .monospacedDigit()
            .foregroundStyle(catbirdTheme.text(.secondary))
            .multilineTextAlignment(.trailing)
        }
      }

      CatbirdHairline()
    }
  }

  private var identitySubtitle: String? {
    if let handle = target.handle?.trimmingCharacters(in: .whitespacesAndNewlines),
       !handle.isEmpty,
       !handle.hasPrefix("did:")
    {
      return handle.hasPrefix("@") ? handle : "@\(handle)"
    }
    return target.peerDID
  }

  private var epochTransitionLine: String? {
    guard let proposal else { return nil }
    if let previousSeq = proposal.previousSeq {
      return String(
        localized: "Epoch \(previousSeq) to Epoch \(proposal.offeredSeq)",
        comment: "Quiet inline epoch transition shown in the Review Safety Key header"
      )
    }
    return String(
      localized: "Epoch \(proposal.offeredSeq)",
      comment: "Quiet inline epoch label shown in the Review Safety Key header"
    )
  }

  // MARK: - Loading Card

  private var loadingCard: some View {
    HStack(spacing: Space.sm) {
      ProgressView()
      Text("Checking safety key…")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(catbirdTheme.text(.secondary))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.lg)
    .catbirdCard(.embed, radius: .lg)
  }

  // MARK: - Proposal Content

  @ViewBuilder
  private func proposalDetails(_ proposal: PeerRepinProposalInfo, now: Date) -> some View {
    Picker(
      String(localized: "Verification Method", comment: "Accessibility label for Compare Numbers / Scan QR toggle"),
      selection: $verificationMode
    ) {
      ForEach(MLSVerificationMode.allCases) { mode in
        Text(mode.title).tag(mode)
      }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .accessibilityIdentifier("mls-peer-repin-mode-picker")

    switch verificationMode {
    case .compareNumbers:
      compareNumbersCard(proposal)
    case .scanQR:
      qrFingerprintCard(proposal)
    }

    let remainingMs = MLSPeerRepinFormatting.liveHoldRemainingMs(for: proposal, now: now)
    if remainingMs > 0 {
      holdCountdownCard(proposal, remainingMs: remainingMs, now: now)
    }
  }

  // MARK: - Compare Numbers Card

  private func compareNumbersCard(_ proposal: PeerRepinProposalInfo) -> some View {
    let currentBlocks = MLSPeerRepinFormatting.safetyNumberBlocks(from: proposal.safetyNumber)
    let previousBlocks = proposal.oldSafetyNumber.map { MLSPeerRepinFormatting.safetyNumberBlocks(from: $0) } ?? []
    let hasPrevious = !previousBlocks.isEmpty
    let changedIndices = MLSPeerRepinFormatting.changedBlockIndices(
      previous: proposal.oldSafetyNumber,
      current: proposal.safetyNumber
    )

    return VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: Space.md) {
        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
          Text(comparisonInstruction(hasChangedBlocks: !changedIndices.isEmpty, offeredSeq: proposal.offeredSeq))
            .appFont(AppTextRole.footnote)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .fixedSize(horizontal: false, vertical: true)

          Spacer(minLength: Space.xs)

          if !currentBlocks.isEmpty {
            Text("\(verifiedBlockIndices.count)/\(currentBlocks.count)")
              .appFont(AppTextRole.caption.monospaced().weight(.semibold))
              .monospacedDigit()
              .foregroundStyle(
                verifiedBlockIndices.count == currentBlocks.count
                  ? catbirdTheme.semantic(.success)
                  : catbirdTheme.text(.tertiary)
              )
              .accessibilityLabel(
                Text(
                  "\(verifiedBlockIndices.count) of \(currentBlocks.count) blocks verified",
                  comment: "VoiceOver count of verified safety number blocks"
                )
              )
          }
        }

        LazyVGrid(columns: Self.gridColumns, spacing: Space.sm) {
          ForEach(Array(currentBlocks.enumerated()), id: \.offset) { index, currentBlock in
            let isVerified = verifiedBlockIndices.contains(index)
            let isChanged = changedIndices.contains(index)
            let displayedText =
              (showPreviousNumber && index < previousBlocks.count)
              ? previousBlocks[index]
              : currentBlock

            safetyNumberTile(
              text: displayedText,
              index: index,
              isVerified: isVerified,
              isChanged: isChanged,
              showingPrevious: showPreviousNumber && hasPrevious
            )
          }
        }
        .accessibilityIdentifier("mls-peer-repin-safety-number")
      }
      .padding(Space.lg)

      if hasPrevious {
        CatbirdHairline()

        Toggle(isOn: Binding(
          get: { showPreviousNumber },
          set: { newValue in
            Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
              showPreviousNumber = newValue
            }
          }
        )) {
          Text("Show Previous Number", comment: "Toggle to view the previous safety number in the 5-digit grid")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(catbirdTheme.text(.primary))
        }
        .padding(.horizontal, Space.lg)
        .padding(.vertical, Space.md)
        .accessibilityIdentifier("mls-peer-repin-show-previous-toggle")
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.embed, radius: .lg)
  }

  private func comparisonInstruction(hasChangedBlocks: Bool, offeredSeq: UInt64) -> String {
    if hasChangedBlocks {
      return String(
        localized: "Tap each 5-digit block as you verify it with \(target.displayName). Highlighted blocks changed in Epoch \(offeredSeq).",
        comment: "Instruction above the 3x4 safety-number grid when blocks changed"
      )
    }
    return String(
      localized: "Tap each 5-digit block as you verify it with \(target.displayName) out of band.",
      comment: "Instruction above the 3x4 safety-number grid"
    )
  }

  private func safetyNumberTile(
    text: String,
    index: Int,
    isVerified: Bool,
    isChanged: Bool,
    showingPrevious: Bool
  ) -> some View {
    let tileStyle: CatbirdCardStyle =
      if isVerified {
        .notice(.success)
      } else if isChanged {
        .notice(.warning)
      } else {
        .embed
      }

    let textColor: Color =
      if isVerified {
        catbirdTheme.text(.primary)
      } else if isChanged {
        catbirdTheme.semantic(.warning)
      } else {
        catbirdTheme.text(.primary)
      }

    return Button {
      Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
        if verifiedBlockIndices.contains(index) {
          verifiedBlockIndices.remove(index)
        } else {
          verifiedBlockIndices.insert(index)
        }
      }
    } label: {
      ZStack(alignment: .topTrailing) {
        Text(verbatim: text)
          .appFont(AppTextRole.subheadline.monospaced().weight(.medium))
          .monospacedDigit()
          .foregroundStyle(textColor)
          .lineLimit(1)
          .minimumScaleFactor(0.8)
          .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget)
          .padding(.horizontal, Space.xs)

        if isVerified {
          Image(systemName: "checkmark.circle")
            .catbirdSymbol(.inline, weight: .semibold)
            .foregroundStyle(catbirdTheme.semantic(.success))
            .padding(Space.xs)
            .accessibilityHidden(true)
        }
      }
      .catbirdCard(tileStyle, radius: .sm)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(
      tileAccessibilityLabel(
        text: text,
        index: index,
        isVerified: isVerified,
        isChanged: isChanged,
        showingPrevious: showingPrevious
      )
    )
    .accessibilityAddTraits(isVerified ? .isSelected : [])
    .accessibilityIdentifier("mls-peer-repin-block-\(index)")
  }

  private func tileAccessibilityLabel(
    text: String,
    index: Int,
    isVerified: Bool,
    isChanged: Bool,
    showingPrevious: Bool
  ) -> String {
    var parts = [
      String(localized: "Block \(index + 1): \(text)", comment: "VoiceOver label for a safety number block")
    ]
    if showingPrevious {
      parts.append(String(localized: "Previous safety number", comment: "VoiceOver state when showing previous safety number"))
    }
    if isChanged {
      parts.append(String(localized: "Changed", comment: "VoiceOver state when safety number block changed"))
    }
    if isVerified {
      parts.append(String(localized: "Verified", comment: "VoiceOver state when safety number block is checked"))
    }
    return parts.joined(separator: ", ")
  }

  // MARK: - QR Fingerprint Card

  private func qrFingerprintCard(_ proposal: PeerRepinProposalInfo) -> some View {
    let payload = MLSPeerRepinFormatting.qrFingerprintPayload(
      peerDID: target.peerDID,
      offeredSeq: proposal.offeredSeq,
      offeredHeadHex: proposal.offeredHeadHex
    )
    let qrImage = MLSPeerRepinFormatting.generateQRCode(from: payload)
    let lightBackdrop = CatbirdThemeColors.resolve(colorScheme: .light).surface(.canvas)

    return VStack(spacing: Space.md) {
      Group {
        if let qrImage {
          Image(decorative: qrImage, scale: 1.0)
            .interpolation(.none)
            .resizable()
            .scaledToFit()
            .frame(width: 200, height: 200)
            .accessibilityLabel(
              Text(
                "Safety key QR fingerprint for \(target.displayName)",
                comment: "VoiceOver label for safety key QR fingerprint"
              )
            )
        } else {
          Image(systemName: "qrcode")
            .catbirdSymbol(.hero)
            .foregroundStyle(catbirdTheme.text(.tertiary))
            .frame(width: 200, height: 200)
        }
      }
      .padding(Space.lg)
      .background(lightBackdrop)
      .catbirdClip(.md)
      .overlay {
        Radius.md.shape
          .strokeBorder(catbirdTheme.border(.subtle), lineWidth: 1)
      }
      .accessibilityIdentifier("mls-peer-repin-qr-code")

      Text(
        "Have \(target.displayName) scan this fingerprint in person to confirm Epoch \(proposal.offeredSeq) without reading digits aloud.",
        comment: "Instruction below the safety key QR fingerprint"
      )
      .appFont(AppTextRole.footnote)
      .foregroundStyle(catbirdTheme.text(.secondary))
      .multilineTextAlignment(.center)
      .fixedSize(horizontal: false, vertical: true)

      if !proposal.offeredHeadHex.isEmpty {
        Text(verbatim: String(proposal.offeredHeadHex.prefix(16)).uppercased())
          .appFont(AppTextRole.caption2.monospaced())
          .foregroundStyle(catbirdTheme.text(.tertiary))
          .textSelection(.enabled)
      }
    }
    .frame(maxWidth: .infinity)
    .padding(Space.xl)
    .catbirdCard(.embed, radius: .lg)
  }

  // MARK: - Live 72-Hour Hold Countdown Card

  private func holdCountdownCard(
    _ proposal: PeerRepinProposalInfo,
    remainingMs: Int64,
    now: Date
  ) -> some View {
    let remainingText = MLSPeerRepinFormatting.holdRemainingDescription(milliseconds: remainingMs) ?? ""
    let elapsedFraction = MLSPeerRepinFormatting.holdElapsedFraction(remainingMs: remainingMs)
    let unlockText = MLSPeerRepinFormatting.unlockTimestampDescription(
      eligibleAtMs: proposal.eligibleAtMs,
      now: now
    )

    return VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
        Text(String(localized: "Waiting Period Active", comment: "Heading for active 72-hour chain-reset hold"))
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))

        Spacer(minLength: Space.sm)

        Text(verbatim: remainingText)
          .appFont(AppTextRole.caption.monospaced())
          .monospacedDigit()
          .foregroundStyle(catbirdTheme.semantic(.warning))
      }

      GeometryReader { proxy in
        ZStack(alignment: .leading) {
          Capsule(style: .continuous)
            .fill(catbirdTheme.surface(.elevated))

          Capsule(style: .continuous)
            .fill(catbirdTheme.accentChrome)
            .frame(width: max(Space.xs, proxy.size.width * elapsedFraction))
        }
      }
      .frame(height: Space.sm)
      .accessibilityHidden(true)

      if let unlockText {
        Text(verbatim: unlockText)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
      } else {
        Text("Full key-chain resets wait 72 hours before they can be permanently re-pinned.")
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.lg)
    .catbirdCard(.embed, radius: .lg)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("mls-peer-repin-hold-notice")
  }

  // MARK: - Pinned Confirm Footer

  private func confirmFooter(_ proposal: PeerRepinProposalInfo, now: Date) -> some View {
    let remainingMs = MLSPeerRepinFormatting.liveHoldRemainingMs(for: proposal, now: now)
    let isDisabled =
      isConfirming
      || remainingMs > 0
      || MLSPeerRepinFormatting.decodeHeadHex(proposal.offeredHeadHex) == nil

    return VStack(spacing: 0) {
      CatbirdHairline()

      Button {
        Task { @MainActor in
          await confirmRepin(proposal)
        }
      } label: {
        Label(
          String(localized: "Confirm & Re-Pin Safety Key"),
          systemImage: "checkmark.shield.fill"
        )
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: isConfirming))
      .disabled(isDisabled)
      .accessibilityIdentifier("mls-peer-repin-confirm-button")
      .padding(.horizontal, Space.screenMargin)
      .padding(.top, Space.md)
      .padding(.bottom, Space.lg)
    }
    .background(catbirdTheme.surface(.canvas))
  }

  // MARK: - Actions

  private func loadProposal() async {
    guard let coordinator else {
      isLoading = false
      errorMessage = String(localized: "Encrypted chat isn’t ready right now. Try again in a moment.")
      return
    }
    isLoading = true
    errorMessage = nil
    verifiedBlockIndices = []
    showPreviousNumber = false
    defer { isLoading = false }

    do {
      proposal = try await coordinator.proposePeerRepin(peerDid: target.peerDID)
    } catch {
      errorMessage =
        UserFacingError.message(
          for: error,
          action: String(localized: "check this safety key")
        ) ?? String(localized: "Couldn’t load this safety key right now. Try again in a moment.")
    }
  }

  private func confirmRepin(_ proposal: PeerRepinProposalInfo) async {
    guard let coordinator,
      let headBytes = MLSPeerRepinFormatting.decodeHeadHex(proposal.offeredHeadHex)
    else {
      return
    }
    isConfirming = true
    errorMessage = nil
    defer { isConfirming = false }

    do {
      try await coordinator.repinPeer(peerDid: target.peerDID, confirmedHead: headBytes)
      onConfirmed(target.peerDID)
      dismiss()
    } catch {
      errorMessage =
        UserFacingError.message(
          for: error,
          action: String(localized: "re-pin this safety key")
        ) ?? String(localized: "Couldn’t confirm this safety key right now. Try again in a moment.")
    }
  }
}
