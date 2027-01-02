import SwiftUI

/// A scannable code for a workspace's invite link, with the name, handle and a way to copy it.
struct WorkspaceInviteShareSheet: View {
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  let workspaceName: String
  let handle: String
  let url: URL

  @State private var didCopyLink = false
  @State private var copyResetTask: Task<Void, Never>?

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: Space.xl) {
          VStack(spacing: Space.xs) {
            Text(verbatim: workspaceName)
              .appFont(AppTextRole.title2.weight(.semibold))
              .foregroundStyle(theme.text(.primary))
            Text(verbatim: "@\(handle)")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
          }
          .multilineTextAlignment(.center)

          qrCode

          Text(
            "Scan with a camera on a device that has Catbird to open the join screen.",
            comment: "Caption below a workspace invite QR code."
          )
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
          .multilineTextAlignment(.center)

          Button(action: copyLink) {
            Label(
              didCopyLink
                ? String(localized: "Copied Invite Link", comment: "Button confirmation after copying invite URL")
                : String(localized: "Copy Invite Link", comment: "Button copying a workspace invite URL."),
              systemImage: didCopyLink ? "checkmark" : "doc.on.doc"
            )
          }
          .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
          .accessibilityIdentifier("workspaces.inviteQR.copy")
        }
        .frame(maxWidth: .infinity)
        .padding(Space.screenMargin)
      }
      .background(theme.surface(.canvas))
      .navigationTitle(Text("Invite QR Code", comment: "Title of the workspace invite QR code sheet."))
      .catbirdSheetToolbar(cancelTitle: "Done", onCancel: { dismiss() })
      .onDisappear { copyResetTask?.cancel() }
    }
    .catbirdSheetChrome(detents: [.large])
  }

  /// Scanners need dark modules on a light quiet zone in every theme.
  @ViewBuilder
  private var qrCode: some View {
    if let image = MLSInviteQRCodeSheet.generateQRCode(from: url.absoluteString) {
      Image(decorative: image, scale: 1)
        .interpolation(.none)
        .resizable()
        .scaledToFit()
        .frame(maxWidth: 240, maxHeight: 240)
        .padding(Space.lg)
        .background(CatbirdThemeColors.resolve(colorScheme: .light).surface(.canvas))
        .catbirdClip(.lg)
        .accessibilityElement()
        .accessibilityLabel(
          Text("QR code for joining \(workspaceName)", comment: "Accessibility label for an invite QR code.")
        )
        .accessibilityIdentifier("workspaces.inviteQR.image")
    }
  }

  private func copyLink() {
    PlatformApplication.copyToClipboard(url)
    didCopyLink = true
    copyResetTask?.cancel()
    copyResetTask = Task { @MainActor in
      try? await Task.sleep(for: .seconds(2))
      guard !Task.isCancelled else { return }
      didCopyLink = false
    }
  }
}
