import CatbirdMLSCore
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Full-screen scannable QR code sheet for sharing an encrypted group invite link (`Spec §7.1`, `§7.4`).
struct MLSInviteQRCodeSheet: View {
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  let groupTitle: String
  let inviteURLString: String
  let mode: InviteLinkModeDto
  var restrictedByAllowlist: Bool = false

  @State private var didCopyLink = false
  @State private var copyResetTask: Task<Void, Never>?

  private var qrCGImage: CGImage? {
    Self.generateQRCode(from: inviteURLString)
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: Space.xl) {
          VStack(spacing: Space.sm) {
            Text(groupTitle.isEmpty ? String(localized: "Encrypted Group", comment: "Fallback title on QR code sheet") : groupTitle)
              .appFont(AppTextRole.title2.weight(.semibold))
              .foregroundStyle(theme.text(.primary))
              .multilineTextAlignment(.center)

            HStack(spacing: Space.sm) {
              if mode == .approvalRequired {
                CatbirdBadge("Requires admin approval", systemImage: "person.badge.shield.checkmark", tone: .warning)
              } else {
                CatbirdBadge("Open invite", systemImage: "lock.open.fill", tone: .success)
              }

              if restrictedByAllowlist {
                CatbirdBadge("Invite-only", systemImage: "checkmark.seal", tone: .accent)
              }
            }
          }

          VStack(spacing: Space.md) {
            qrCodeDisplay
              .padding(Space.lg)
              .background(qrLightBackdrop)
              .catbirdClip(.lg)
              .overlay {
                Radius.lg.shape
                  .strokeBorder(theme.border(.subtle), lineWidth: 1)
              }

            Text("Scan with any camera or Catbird to join this end-to-end encrypted group.", comment: "Helper caption below group invite QR code")
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
              .multilineTextAlignment(.center)
          }
          .padding(Space.xl)
          .frame(maxWidth: .infinity)
          .catbirdCard(.panel)

          VStack(spacing: Space.md) {
            Button {
              PlatformApplication.copySensitiveToClipboard(inviteURLString)
              didCopyLink = true
              copyResetTask?.cancel()
              copyResetTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                didCopyLink = false
              }
            } label: {
              Label(
                didCopyLink
                  ? String(localized: "Copied Invite Link", comment: "Button confirmation after copying invite URL")
                  : String(localized: "Copy Invite Link", comment: "Button to copy encrypted group invite URL"),
                systemImage: didCopyLink ? "checkmark" : "doc.on.doc"
              )
            }
            .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
            .accessibilityIdentifier("mlsInviteQR.copyButton")

            if let shareURL = URL(string: inviteURLString) {
              Button {
                PlatformApplication.presentSharing(items: [shareURL], from: nil)
              } label: {
                Label("Share Invite Link", systemImage: "square.and.arrow.up")
              }
              .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))
              .accessibilityIdentifier("mlsInviteQR.shareButton")
            }
          }
        }
        .padding(Space.screenMargin)
      }
      .navigationTitle(Text("Group QR Code", comment: "Navigation bar title for encrypted group QR code sheet"))
      .modifier(QRInlineTitleModifier())
      .catbirdSheetToolbar(cancelTitle: "Done", onCancel: { dismiss() })
      .onDisappear {
        copyResetTask?.cancel()
        copyResetTask = nil
      }
    }
    .catbirdSheetChrome(detents: [.large])
  }

  /// QR scanners require dark modules on a light quiet-zone background regardless of Dark/Dim/True Black mode.
  private var qrLightBackdrop: Color {
    CatbirdThemeColors.resolve(colorScheme: .light).surface(.canvas)
  }

  @ViewBuilder
  private var qrCodeDisplay: some View {
    if let qrCGImage {
      Image(decorative: qrCGImage, scale: 1.0)
        .interpolation(.none)
        .resizable()
        .scaledToFit()
        .frame(width: 220, height: 220)
        .accessibilityLabel(Text("QR code for joining \(groupTitle)", comment: "Accessibility label for group invite QR code"))
        .accessibilityIdentifier("mlsInviteQR.image")
    } else {
      Image(systemName: "qrcode")
        .catbirdSymbol(.hero)
        .foregroundStyle(theme.text(.tertiary))
        .frame(width: 220, height: 220)
    }
  }

  static func generateQRCode(from string: String) -> CGImage? {
    let context = CIContext()
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(string.utf8)
    filter.correctionLevel = "M"
    guard let output = filter.outputImage else { return nil }
    let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
    return context.createCGImage(scaled, from: scaled.extent)
  }
}

private struct QRInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.navigationBarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}
