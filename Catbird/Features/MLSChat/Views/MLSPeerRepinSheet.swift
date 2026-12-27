import CatbirdMLSCore
import CoreGraphics
import Foundation
import SwiftUI

private enum MLSVerificationMode: String, CaseIterable, Identifiable {
  case compareNumbers
  case showQR

  var id: String { rawValue }

  var title: String {
    switch self {
    case .compareNumbers:
      return String(localized: "Compare Numbers", comment: "Segmented tab to verify safety key digits")
    case .showQR:
      return String(localized: "Show QR", comment: "Segmented tab to verify safety key via QR fingerprint")
    }
  }
}

@MainActor
struct MLSPeerRepinSheet: View {
  let target: MLSPeerRepinTarget
  let coordinator: MLSClientCoordinator?
  let isReviewCurrent: @MainActor () -> Bool
  let onConfirmed: (String) -> Void

  @Environment(\.catbirdTheme) var catbirdTheme
  @Environment(\.accessibilityReduceMotion) var reduceMotion
  @Environment(\.dismiss) private var dismiss

  @State private var proposal: PeerRepinProposalInfo?
  @State var cachedQRImage: CGImage?
  @State private var reviewingCoordinatorID: ObjectIdentifier?
  @State private var isLoading = true
  @State private var isConfirming = false
  @State private var errorMessage: String?
  @State private var verificationMode: MLSVerificationMode = .compareNumbers
  @State var comparedBlockIndices: Set<Int> = []
  @State var showPreviousNumber = false

  static let gridColumns = Array(
    repeating: GridItem(.flexible(), spacing: Space.sm),
    count: 3
  )

  var body: some View {
    NavigationStack {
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
            proposalDetails(proposal)
          }
        }
        .padding(Space.screenMargin)
      }
      .background(catbirdTheme.surface(.canvas))
      .safeAreaInset(edge: .bottom, spacing: 0) {
        if let proposal {
          confirmFooterContainer(proposal)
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

  @ViewBuilder
  private func proposalDetails(_ proposal: PeerRepinProposalInfo) -> some View {
    Picker(
      String(localized: "Verification Method", comment: "Accessibility label for Compare Numbers / Show QR toggle"),
      selection: $verificationMode
    ) {
      ForEach(MLSVerificationMode.allCases) { mode in
        Text(mode.title).tag(mode)
      }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .accessibilityIdentifier("mls-peer-repin-mode-picker")
    .onChange(of: verificationMode) { _, _ in showPreviousNumber = false }

    switch verificationMode {
    case .compareNumbers:
      compareNumbersCard(proposal)
    case .showQR:
      qrFingerprintCard(proposal)
    }

    if proposal.holdRemainingMs > 0 {
      TimelineView(.periodic(from: .now, by: 30)) { timeline in
        let remainingMs = MLSPeerRepinFormatting.liveHoldRemainingMs(for: proposal, now: timeline.date)
        if remainingMs > 0 {
          holdCountdownCard(proposal, remainingMs: remainingMs, now: timeline.date)
        }
      }
    }
  }

  @ViewBuilder
  private func confirmFooterContainer(_ proposal: PeerRepinProposalInfo) -> some View {
    if proposal.holdRemainingMs > 0 {
      TimelineView(.periodic(from: .now, by: 30)) { timeline in
        confirmFooter(proposal, now: timeline.date)
      }
    } else {
      confirmFooter(proposal, now: Date())
    }
  }

  private func confirmFooter(_ proposal: PeerRepinProposalInfo, now: Date) -> some View {
    let head = MLSPeerRepinFormatting.confirmableHead(
      for: proposal, peerDID: target.peerDID, showingPrevious: showPreviousNumber, now: now
    )
    let isDisabled = isConfirming || head == nil || !isReviewCurrent()

    return VStack(spacing: 0) {
      CatbirdHairline()
      Button {
        Task { @MainActor in
          await confirmRepin(proposal)
        }
      } label: {
        Label(String(localized: "Confirm & Re-Pin Safety Key"), systemImage: "checkmark.shield.fill")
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

  private func loadProposal() async {
    proposal = nil
    reviewingCoordinatorID = nil
    guard let coordinator, isReviewCurrent(), !coordinator.isClosedForSession, !coordinator.isHandleClosed else {
      isLoading = false
      errorMessage = String(localized: "Encrypted chat isn’t ready right now. Try again in a moment.")
      return
    }
    isLoading = true
    errorMessage = nil
    cachedQRImage = nil
    comparedBlockIndices = []
    showPreviousNumber = false
    defer { isLoading = false }

    do {
      let loaded = try await coordinator.proposePeerRepin(peerDid: target.peerDID)
      guard !Task.isCancelled, isReviewCurrent(), loaded.did == target.peerDID else {
        errorMessage = String(localized: "This review is no longer current. Close it and reopen the conversation.")
        return
      }
      reviewingCoordinatorID = ObjectIdentifier(coordinator)
      proposal = loaded
      let payload = MLSPeerRepinFormatting.qrFingerprintPayload(
        peerDID: target.peerDID,
        offeredSeq: loaded.offeredSeq,
        offeredHeadHex: loaded.offeredHeadHex
      )
      cachedQRImage = MLSPeerRepinFormatting.generateQRCode(from: payload)
    } catch {
      errorMessage =
        UserFacingError.message(
          for: error,
          action: String(localized: "check this safety key")
        ) ?? String(localized: "Couldn’t load this safety key right now. Try again in a moment.")
    }
  }

  private func confirmRepin(_ proposal: PeerRepinProposalInfo) async {
    guard !isConfirming, !Task.isCancelled, isReviewCurrent(), let coordinator,
      reviewingCoordinatorID == ObjectIdentifier(coordinator),
      !coordinator.isClosedForSession, !coordinator.isHandleClosed,
      self.proposal?.offeredHeadHex == proposal.offeredHeadHex,
      let headBytes = MLSPeerRepinFormatting.confirmableHead(
        for: proposal, peerDID: target.peerDID, showingPrevious: showPreviousNumber
      )
    else { return }
    isConfirming = true
    errorMessage = nil
    defer { isConfirming = false }

    do {
      try await coordinator.repinPeer(peerDid: target.peerDID, confirmedHead: headBytes)
      guard !Task.isCancelled, isReviewCurrent() else { return }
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
