import CatbirdMLSCore
import Foundation
import SwiftUI

// MARK: - P2 Hybrid-PQ QR Rendezvous Approval Sheet (2-Digit Check Code + OS Biometrics)

@MainActor
struct P2RendezvousApproveSheet: View {
  let payload: QrRendezvousQrPayload
  let rawJSON: String
  let accountDID: String
  let coordinator: MLSClientCoordinator?
  var onCompleted: (String) -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss

  @State private var approver = QRDeviceRendezvousApprover()

  private var normalizedCheckCode: String? {
    QRDeviceRendezvousConfig.normalizedTwoDigitCheckCode(approver.checkCodeInput)
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          switch approver.phase {
          case .idle, .loadingOffer:
            loadingView(String(localized: "Connecting securely to your new device…"))
          case .awaitingConfirmation(let deviceLabel):
            confirmationView(deviceLabel: deviceLabel)
          case .approving:
            loadingView(String(localized: "Verifying and approving device…"))
          case .completed(let message):
            completedView(message: message)
          case .failed(let message):
            failedView(message: message)
          }
        }
        .padding(Space.screenMargin)
      }
      .navigationTitle(String(localized: "Approve Device"))
      .modifier(BackupInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(String(localized: "Cancel"), role: .cancel) {
            Task { @MainActor in
              await approver.cancelAndDeleteChannel()
              dismiss()
            }
          }
        }
      }
    }
    .catbirdSheetChrome(detents: [.large])
    .task {
      await approver.beginResponding(
        rawQRJSON: rawJSON,
        payload: payload
      )
    }
    .onDisappear {
      Task { @MainActor in
        await approver.cancelAndDeleteChannel()
      }
    }
  }

  private func loadingView(_ text: String) -> some View {
    VStack(spacing: Space.md) {
      ProgressView()
      Text(text)
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity)
    .padding(Space.xxl)
    .catbirdCard(.embed, radius: .lg)
  }

  private func confirmationView(deviceLabel: String) -> some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      confirmationDeviceCard(deviceLabel: deviceLabel)

      if coordinator == nil {
        CatbirdNotice(
          tone: .warning,
          title: Text(String(localized: "Encrypted Chat Isn’t Active")),
          message: Text(
            String(
              localized:
                "Open Messages to initialize encrypted chat on this device before approving another device with encrypted chat handoff.",
              comment: "Warning shown in QR approval sheet when no active MLS coordinator is available"
            )
          )
        )
        .accessibilityIdentifier("p2-rendezvous-missing-coordinator-notice")
      }

      confirmationCheckCodeSection

      Button {
        guard let code = normalizedCheckCode else { return }
        Task { @MainActor in
          await approve(code: code)
        }
      } label: {
        Label(String(localized: "Approve Device"), systemImage: "faceid")
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
      .disabled(normalizedCheckCode == nil || accountDID.isEmpty)
      .accessibilityIdentifier("p2-rendezvous-approve-button")
    }
  }

  private func confirmationDeviceCard(deviceLabel: String) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        Image(systemName: "laptopcomputer.and.iphone")
          .catbirdSymbol(.row, weight: .semibold)
          .foregroundStyle(catbirdTheme.accentText)
          .accessibilityHidden(true)

        Text(deviceLabel)
          .appFont(AppTextRole.headline)
          .foregroundStyle(catbirdTheme.text(.primary))
      }

      Text(
        String(
          localized:
            "After approving, this device will sign an encrypted chat handoff so your new device unlocks encrypted chats on sign-in."
        )
      )
      .appFont(AppTextRole.footnote)
      .foregroundStyle(catbirdTheme.text(.secondary))
      .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(Space.lg)
    .catbirdCard(.embed, radius: .lg)
  }

  private var confirmationCheckCodeSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      Text("2-Digit Check Code Shown on New Device")
        .appFont(AppTextRole.footnote.weight(.semibold))
        .foregroundStyle(catbirdTheme.text(.secondary))

      BackupCodeTextField(
        text: Binding(
          get: { approver.checkCodeInput },
          set: { approver.checkCodeInput = RecoveryCodeFormatting.asciiDigitsOnly($0, maxLength: 2) }
        ),
        prompt: String(localized: "42"),
        label: String(localized: "2-digit check code"),
        leadingSystemImage: "number",
        isNumeric: true,
        submitLabel: .done,
        onSubmit: {
          if let code = normalizedCheckCode {
            Task { @MainActor in
              await approve(code: code)
            }
          }
        }
      )
      .accessibilityIdentifier("p2-rendezvous-check-code-input")

      Text("You’ll confirm with Face ID, Touch ID, or your device passcode before anything is sent.")
        .appFont(AppTextRole.caption)
        .foregroundStyle(catbirdTheme.text(.tertiary))
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func approve(code: String) async {
    let activeCoordinator = coordinator
    await approver.confirmAndSeal(
      enteredCheckCode: code,
      accountDID: accountDID
    ) { targetIdentity in
      guard let activeCoordinator, !activeCoordinator.isHandleClosed else {
        throw QRDeviceRendezvousError.encryptedChatUnavailable
      }
      guard let targetIdentity else {
        throw QRDeviceRendezvousError.missingTargetDeviceIdentity
      }
      let approval = try await activeCoordinator.buildPartridgeSiblingLeafApproval(for: targetIdentity)
      return PartridgeAppHandoff(
        partridgeEpochRoot: "",
        siblingApproveSig: approval.siblingApproveSig,
        siblingLeafCertJson: approval.siblingLeafCertJson
      )
    }
    if case .completed(let message) = approver.phase {
      onCompleted(message)
      dismiss()
    }
  }

  private func completedView(message: String) -> some View {
    VStack(spacing: Space.lg) {
      CatbirdNotice(
        tone: .success,
        title: Text(String(localized: "Device Approved")),
        message: Text(message)
      )
      Button {
        onCompleted(message)
        dismiss()
      } label: {
        Text("Done")
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
    }
  }

  private func failedView(message: String) -> some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      CatbirdNotice(
        tone: .danger,
        title: Text(String(localized: "Couldn’t Approve Device")),
        message: Text(message)
      )
      Button {
        Task { @MainActor in
          await approver.cancelAndDeleteChannel()
          dismiss()
        }
      } label: {
        Text("Close")
      }
      .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true))
    }
  }
}
