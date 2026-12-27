import CatbirdMLSCore
import CoreGraphics
import Foundation
import SwiftUI

// MARK: - Comparison, QR, and Hold Countdown Cards

extension MLSPeerRepinSheet {
  func compareNumbersCard(_ proposal: PeerRepinProposalInfo) -> some View {
    let currentBlocks = MLSPeerRepinFormatting.safetyNumberBlocks(from: proposal.safetyNumber)
    let previousBlocks = proposal.oldSafetyNumber.map { MLSPeerRepinFormatting.safetyNumberBlocks(from: $0) } ?? []
    let changedIndices = MLSPeerRepinFormatting.changedBlockIndices(
      previous: proposal.oldSafetyNumber,
      current: proposal.safetyNumber
    )

    return VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: Space.md) {
        compareNumbersHeader(
          blockCount: currentBlocks.count,
          hasChangedBlocks: !changedIndices.isEmpty,
          offeredSeq: proposal.offeredSeq
        )
        safetyNumberGrid(
          currentBlocks: currentBlocks,
          previousBlocks: previousBlocks,
          changedIndices: changedIndices
        )
      }
      .padding(Space.lg)

      if !previousBlocks.isEmpty {
        previousNumberToggleRow
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.embed, radius: .lg)
  }

  private func compareNumbersHeader(
    blockCount: Int,
    hasChangedBlocks: Bool,
    offeredSeq: UInt64
  ) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
      Text(comparisonInstruction(hasChangedBlocks: hasChangedBlocks, offeredSeq: offeredSeq))
        .appFont(AppTextRole.footnote)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)

      Spacer(minLength: Space.xs)

      if blockCount > 0 {
        Text("\(verifiedBlockIndices.count)/\(blockCount)")
          .appFont(AppTextRole.caption.monospaced().weight(.semibold))
          .monospacedDigit()
          .foregroundStyle(
            verifiedBlockIndices.count == blockCount
              ? catbirdTheme.semantic(.success)
              : catbirdTheme.text(.tertiary)
          )
          .accessibilityLabel(
            Text(
              "\(verifiedBlockIndices.count) of \(blockCount) blocks verified",
              comment: "VoiceOver count of verified safety number blocks"
            )
          )
      }
    }
  }

  private func safetyNumberGrid(
    currentBlocks: [String],
    previousBlocks: [String],
    changedIndices: Set<Int>
  ) -> some View {
    let hasPrevious = !previousBlocks.isEmpty
    return LazyVGrid(columns: Self.gridColumns, spacing: Space.sm) {
      ForEach(Array(currentBlocks.enumerated()), id: \.offset) { index, currentBlock in
        let displayedText =
          (showPreviousNumber && index < previousBlocks.count)
          ? previousBlocks[index]
          : currentBlock
        safetyNumberTile(
          text: displayedText,
          index: index,
          isVerified: verifiedBlockIndices.contains(index),
          isChanged: changedIndices.contains(index),
          showingPrevious: showPreviousNumber && hasPrevious
        )
      }
    }
    .accessibilityIdentifier("mls-peer-repin-safety-number")
  }

  private var previousNumberToggleRow: some View {
    VStack(spacing: 0) {
      CatbirdHairline()
      Toggle(
        isOn: Binding(
          get: { showPreviousNumber },
          set: { newValue in
            Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
              showPreviousNumber = newValue
            }
          }
        )
      ) {
        Text("Show Previous Number", comment: "Toggle to view the previous safety number in the 5-digit grid")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.text(.primary))
      }
      .padding(.horizontal, Space.lg)
      .padding(.vertical, Space.md)
      .accessibilityIdentifier("mls-peer-repin-show-previous-toggle")
    }
  }

  private func comparisonInstruction(hasChangedBlocks: Bool, offeredSeq: UInt64) -> String {
    if hasChangedBlocks {
      return String(
        localized:
          "Tap each 5-digit block as you verify it with \(target.displayName). Highlighted blocks changed in Epoch \(offeredSeq).",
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
    let tileStyle: CatbirdCardStyle = isVerified ? .notice(.success) : (isChanged ? .notice(.warning) : .embed)
    let textColor: Color = (!isVerified && isChanged) ? catbirdTheme.semantic(.warning) : catbirdTheme.text(.primary)

    return Button {
      toggleBlockVerified(at: index)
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

  private func toggleBlockVerified(at index: Int) {
    Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
      if verifiedBlockIndices.contains(index) {
        verifiedBlockIndices.remove(index)
      } else {
        verifiedBlockIndices.insert(index)
      }
    }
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
      parts.append(
        String(localized: "Previous safety number", comment: "VoiceOver state when showing previous safety number")
      )
    }
    if isChanged {
      parts.append(String(localized: "Changed", comment: "VoiceOver state when safety number block changed"))
    }
    if isVerified {
      parts.append(String(localized: "Verified", comment: "VoiceOver state when safety number block is checked"))
    }
    return parts.joined(separator: ", ")
  }

  func qrFingerprintCard(_ proposal: PeerRepinProposalInfo) -> some View {
    let lightBackdrop = CatbirdThemeColors.resolve(colorScheme: .light).surface(.canvas)
    return VStack(spacing: Space.md) {
      qrCodeGraphic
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

  @ViewBuilder
  private var qrCodeGraphic: some View {
    if let cachedQRImage {
      Image(decorative: cachedQRImage, scale: 1.0)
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

  func holdCountdownCard(
    _ proposal: PeerRepinProposalInfo,
    remainingMs: Int64,
    now: Date
  ) -> some View {
    let remainingText = MLSPeerRepinFormatting.holdRemainingDescription(milliseconds: remainingMs) ?? ""
    let elapsedFraction = MLSPeerRepinFormatting.holdElapsedFraction(remainingMs: remainingMs)
    let unlockText = MLSPeerRepinFormatting.unlockTimestampDescription(eligibleAtMs: proposal.eligibleAtMs, now: now)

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

      Text(
        verbatim: unlockText
          ?? String(localized: "Full key-chain resets wait 72 hours before they can be permanently re-pinned.")
      )
      .appFont(AppTextRole.footnote)
      .foregroundStyle(catbirdTheme.text(.secondary))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.lg)
    .catbirdCard(.embed, radius: .lg)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("mls-peer-repin-hold-notice")
  }
}
