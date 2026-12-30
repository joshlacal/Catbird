import CatbirdMLSCore
import CoreGraphics
import Foundation
import SwiftUI

/// New Device hybrid-PQ QR rendezvous sign-in & Partridge handoff sheet.
///
/// Displays a hybrid-PQ (`ML-KEM-768 + X25519`) QR offer for an Existing Device to scan,
/// transitions to a 2-digit check code once the Existing Device replies, stages any
/// Partridge E2EE handoff bundle, and continues into standard ATProto PAR/PKCE OAuth
/// pre-filled with the account DID (with Partridge/Spaces scopes bundled upfront).
@MainActor
struct QRDeviceLoginSheet: View {
  var onContinueWithStandardSignIn: (String) -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss

  @State private var controller = QRDeviceRendezvousInitiatorController()
  @State private var qrImage: CGImage?
  @State private var now = Date()
  @State private var copiedPayload = false

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.lg) {
          switch controller.phase {
          case .idle, .creatingChannel:
            loadingCard(message: String(localized: "Preparing secure sign-in QR code…"))
          case .showingQR(let qrJSON, let expiresAt):
            showingQRContent(qrJSON: qrJSON, expiresAt: expiresAt)
          case .showingCheckCode(let checkCode, let expiresAt):
            showingCheckCodeContent(checkCode: checkCode, expiresAt: expiresAt)
          case .completingHandoff:
            loadingCard(message: String(localized: "Receiving encrypted chat handoff…"))
          case .readyForStandardSignIn(let did):
            readyForStandardSignInContent(did: did)
          case .cancelledOrRejected:
            cancelledOrRejectedContent
          case .expired:
            expiredContent
          case .failed(let message):
            failedContent(message: message)
          }
        }
        .padding(Space.screenMargin)
      }
      .navigationTitle(String(localized: "Sign In with Another Device"))
      .modifier(BackupInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(String(localized: "Cancel"), role: .cancel) {
            Task { @MainActor in
              await controller.cancel()
              dismiss()
            }
          }
        }
      }
    }
    .catbirdSheetChrome(detents: [.large])
    .task {
      await startRendezvous()
    }
    .task {
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(1))
        now = Date()
      }
    }
    .onDisappear {
      Task { @MainActor in
        await controller.cancel()
      }
    }
  }

  private func startRendezvous() async {
    copiedPayload = false
    await controller.start()
  }

  private func remainingCountdown(until expiresAt: Date) -> String {
    let remaining = max(0, Int(expiresAt.timeIntervalSince(now).rounded(.down)))
    let minutes = remaining / 60
    let seconds = remaining % 60
    return String(format: "%d:%02d", minutes, seconds)
  }

  private func loadingCard(message: String) -> some View {
    VStack(spacing: Space.md) {
      ProgressView()
      Text(message)
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity)
    .padding(Space.xxl)
    .catbirdCard(.embed, radius: .lg)
  }

  private func showingQRContent(qrJSON: String, expiresAt: Date) -> some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      Text(
        "On a device where you’re already signed in to Catbird, open Settings > Account > Chat Backup & Recovery > Link Another Device and scan this QR code."
      )
      .appFont(AppTextRole.subheadline)
      .foregroundStyle(catbirdTheme.text(.secondary))
      .fixedSize(horizontal: false, vertical: true)

      qrCodeCard(qrJSON: qrJSON, expiresAt: expiresAt)

      CatbirdNotice(
        tone: .info,
        message: Text(
          String(
            localized:
              "No camera on your other device? Copy the pairing payload above, or sign in with your handle and use the 6-digit code in Link Another Device.",
            comment: "Guidance for no-camera pairing fallback"
          )
        )
      )
    }
  }

  private func qrCodeCard(qrJSON: String, expiresAt: Date) -> some View {
    VStack(spacing: Space.lg) {
      if let qrImage {
        Image(decorative: qrImage, scale: 1.0)
          .interpolation(.none)
          .resizable()
          .scaledToFit()
          .frame(maxWidth: 232, maxHeight: 232)
          .catbirdClip(.md)
          .overlay {
            Radius.md.shape
              .strokeBorder(catbirdTheme.border(.subtle), lineWidth: 1)
          }
          .accessibilityLabel(String(localized: "Device sign-in QR code"))
          .accessibilityIdentifier("qr-login-code-image")
      } else {
        ProgressView()
          .frame(width: 232, height: 232)
      }

      HStack(spacing: Space.xs) {
        ProgressView()
          .controlSize(.small)
        Text(
          String(
            localized: "Expires in \(remainingCountdown(until: expiresAt)) · Waiting for scan…",
            comment: "Countdown while waiting for an existing device to scan the login QR code"
          )
        )
        .appFont(AppTextRole.footnote.monospacedDigits())
        .foregroundStyle(catbirdTheme.text(.secondary))
      }

      qrActionButtons(qrJSON: qrJSON)
    }
    .frame(maxWidth: .infinity)
    .padding(Space.lg)
    .catbirdCard(.embed, radius: .lg)
    .task(id: qrJSON) {
      qrImage = PairingQRImageGenerator.makeCGImage(for: qrJSON)
    }
  }

  private func qrActionButtons(qrJSON: String) -> some View {
    HStack(spacing: Space.sm) {
      Button {
        BackupClipboard.copy(qrJSON)
        copiedPayload = true
      } label: {
        Label(
          copiedPayload ? String(localized: "Copied") : String(localized: "Copy Pairing Payload"),
          systemImage: copiedPayload ? "checkmark" : "doc.on.doc"
        )
      }
      .buttonStyle(.catbird(.outline, size: .sm))
      .accessibilityIdentifier("qr-login-copy-payload")

      Button {
        Task { @MainActor in await startRendezvous() }
      } label: {
        Label(String(localized: "New QR"), systemImage: "arrow.clockwise")
      }
      .buttonStyle(.catbird(.tonal, size: .sm))
    }
  }

  private func showingCheckCodeContent(checkCode: String, expiresAt: Date) -> some View {
    VStack(spacing: Space.lg) {
      VStack(spacing: Space.md) {
        Image(systemName: "checkmark.shield.fill")
          .catbirdSymbol(.hero, weight: .semibold, renderingMode: .hierarchical)
          .foregroundStyle(catbirdTheme.accentText)
          .accessibilityHidden(true)

        Text("Enter This Code on Your Other Device")
          .appFont(AppTextRole.title3.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))
          .multilineTextAlignment(.center)

        Text(verbatim: checkCode)
          .appFont(AppTextRole.display.monospaced().weight(.bold))
          .foregroundStyle(catbirdTheme.text(.primary))
          .accessibilityIdentifier("qr-login-check-code")

        Text(
          "Type these 2 digits and confirm with Face ID, Touch ID, or your passcode on your existing device to approve sign-in."
        )
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)

        HStack(spacing: Space.xs) {
          ProgressView()
            .controlSize(.small)
          Text(
            String(
              localized: "Expires in \(remainingCountdown(until: expiresAt)) · Waiting for confirmation…",
              comment: "Countdown while waiting for existing device to confirm 2-digit check code"
            )
          )
          .appFont(AppTextRole.footnote.monospacedDigits())
          .foregroundStyle(catbirdTheme.text(.secondary))
        }
      }
      .frame(maxWidth: .infinity)
      .padding(Space.xl)
      .catbirdCard(.embed, radius: .lg)
    }
  }

  private func readyForStandardSignInContent(did: String) -> some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      CatbirdNotice(
        tone: .success,
        title: Text(String(localized: "Device Approved")),
        message: Text(
          String(
            localized:
              "Your existing device approved this sign-in for \(did). Continue to sign in with your account server — encrypted chat permissions will be requested upfront.",
            comment:
              "Message shown after an existing device approves hybrid-PQ QR handoff before standard OAuth sign-in"
          )
        )
      )
      .accessibilityIdentifier("qr-login-oauth-continue-notice")

      Button {
        onContinueWithStandardSignIn(did)
        dismiss()
      } label: {
        Label(String(localized: "Continue Sign-In"), systemImage: "arrow.right.circle.fill")
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
      .accessibilityIdentifier("qr-login-oauth-continue-button")
    }
  }
}

extension QRDeviceLoginSheet {
  private var cancelledOrRejectedContent: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      CatbirdNotice(
        tone: .warning,
        title: Text(String(localized: "Approval Cancelled or Code Mismatched")),
        message: Text(
          String(
            localized:
              "The 2-digit check code didn’t match or approval was cancelled on your other device. Generate a new QR code to try again.",
            comment:
              "Shown on the new device when the existing device deletes the rendezvous channel after Stage 2"
          )
        ),
        actionTitle: Text(String(localized: "Get New QR Code"))
      ) {
        Task { @MainActor in await startRendezvous() }
      }
      .accessibilityIdentifier("qr-login-cancelled-or-rejected-notice")
    }
  }

  private var expiredContent: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      CatbirdNotice(
        tone: .warning,
        title: Text(String(localized: "QR Code Expired")),
        message: Text(String(localized: "Generate a fresh QR code to continue signing in from another device.")),
        actionTitle: Text(String(localized: "Get New QR Code"))
      ) {
        Task { @MainActor in await startRendezvous() }
      }
    }
  }

  private func failedContent(message: String) -> some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      CatbirdNotice(
        tone: .danger,
        title: Text(String(localized: "Couldn’t Complete QR Sign-In")),
        message: Text(message),
        actionTitle: Text(String(localized: "Try Again"))
      ) {
        Task { @MainActor in await startRendezvous() }
      }
    }
  }
}
