import CatbirdMLSCore
import Foundation
import SwiftUI

// MARK: - Formatting Helpers (Pure & Unit-Testable)

enum MLSPeerRepinFormatting {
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

  var id: String { peerDID }
}

@MainActor
struct MLSPeerRepinSheet: View {
  let target: MLSPeerRepinTarget
  let coordinator: MLSClientCoordinator?
  let onConfirmed: (String) -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss

  @State private var proposal: PeerRepinProposalInfo?
  @State private var isLoading = true
  @State private var isConfirming = false
  @State private var errorMessage: String?

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          headerCard

          if let errorMessage {
            CatbirdNotice(tone: .danger, message: Text(errorMessage))
              .accessibilityIdentifier("mls-peer-repin-error")
          }

          if isLoading {
            HStack(spacing: Space.sm) {
              ProgressView()
              Text("Checking safety key…")
                .appFont(AppTextRole.subheadline)
                .foregroundStyle(catbirdTheme.text(.secondary))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Space.lg)
            .catbirdCard(.embed, radius: .lg)
          } else if let proposal {
            proposalDetails(proposal)
          }
        }
        .padding(Space.screenMargin)
      }
      .background(catbirdTheme.surface(.canvas))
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

  private var headerCard: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Image(systemName: "key.viewfinder")
          .catbirdSymbol(.row, weight: .semibold)
          .foregroundStyle(catbirdTheme.semantic(.warning))
          .accessibilityHidden(true)

        Text(target.displayName)
          .appFont(AppTextRole.headline)
          .foregroundStyle(catbirdTheme.text(.primary))
      }

      Text(verbatim: target.peerDID)
        .appFont(AppTextRole.caption2.monospaced())
        .foregroundStyle(catbirdTheme.text(.tertiary))
        .textSelection(.enabled)

      Text(
        "Compare the new safety number below with \(target.displayName) out of band (in person or on a call) before re-pinning."
      )
      .appFont(AppTextRole.footnote)
      .foregroundStyle(catbirdTheme.text(.secondary))
      .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.lg)
    .catbirdCard(.embed, radius: .lg)
  }

  @ViewBuilder
  private func proposalDetails(_ proposal: PeerRepinProposalInfo) -> some View {
    safetyNumbersCard(proposal)

    if let holdText = MLSPeerRepinFormatting.holdRemainingDescription(milliseconds: proposal.holdRemainingMs) {
      CatbirdNotice(
        tone: .info,
        title: Text(String(localized: "Waiting Period Active")),
        message: Text(
          String(
            localized:
              "Full key-chain resets wait 72 hours before they can be permanently re-pinned (\(holdText)). Check back after the hold finishes."
          )
        )
      )
      .accessibilityIdentifier("mls-peer-repin-hold-notice")
    }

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
    .disabled(
      isConfirming
        || proposal.holdRemainingMs > 0
        || MLSPeerRepinFormatting.decodeHeadHex(proposal.offeredHeadHex) == nil
    )
    .accessibilityIdentifier("mls-peer-repin-confirm-button")
  }

  private func safetyNumbersCard(_ proposal: PeerRepinProposalInfo) -> some View {
    VStack(alignment: .leading, spacing: Space.md) {
      if let oldNumber = proposal.oldSafetyNumber, !oldNumber.isEmpty {
        VStack(alignment: .leading, spacing: Space.xs) {
          Text("Previous Safety Number")
            .appFont(AppTextRole.footnote.weight(.semibold))
            .foregroundStyle(catbirdTheme.text(.secondary))
          Text(verbatim: oldNumber)
            .appFont(AppTextRole.caption.monospaced())
            .foregroundStyle(catbirdTheme.text(.secondary))
            .textSelection(.enabled)
        }
      }

      VStack(alignment: .leading, spacing: Space.xs) {
        Text("New Safety Number")
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))
        Text(verbatim: proposal.safetyNumber)
          .appFont(AppTextRole.subheadline.monospaced().weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))
          .textSelection(.enabled)
          .accessibilityIdentifier("mls-peer-repin-safety-number")
      }

      HStack(spacing: Space.sm) {
        if let previousSeq = proposal.previousSeq {
          CatbirdBadge(Text("Previous Epoch \(previousSeq)"), tone: .neutral)
        }
        CatbirdBadge(Text("New Epoch \(proposal.offeredSeq)"), tone: .warning)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.lg)
    .catbirdCard(.embed, radius: .lg)
  }

  private func loadProposal() async {
    guard let coordinator else {
      isLoading = false
      errorMessage = String(localized: "Encrypted chat isn’t ready right now. Try again in a moment.")
      return
    }
    isLoading = true
    errorMessage = nil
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
