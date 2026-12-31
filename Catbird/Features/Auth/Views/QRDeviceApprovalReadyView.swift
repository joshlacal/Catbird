import SwiftUI

/// Truthful post-approval summary shown on the New Device before continuing into standard ATProto OAuth.
@MainActor
struct QRDeviceApprovalReadyView: View {
  let did: String
  var onContinueSignIn: () -> Void
  var onStartOver: () -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      approvalBanner
      summaryCard
      guidanceCopy
      actionButtons
    }
  }

  private var approvalBanner: some View {
    CatbirdNotice(
      tone: .success,
      title: Text(String(localized: "Sign-In Approved")),
      message: Text(
        String(
          localized:
            "Your existing device approved sign-in for \(did). Encrypted chat is linked separately after you sign in.",
          comment:
            "Message shown on the new device after an existing device approves QR sign-in"
        )
      )
    )
    .accessibilityIdentifier("qr-login-oauth-continue-notice")
  }

  private var summaryCard: some View {
    VStack(spacing: 0) {
      summaryRow(
        systemImage: "person.badge.shield.checkmark.fill",
        iconColor: catbirdTheme.accentText,
        title: String(localized: "Account")
      ) {
        Text(verbatim: did)
          .appFont(AppTextRole.footnote.monospaced())
          .foregroundStyle(catbirdTheme.text(.secondary))
          .lineLimit(1)
          .truncationMode(.middle)
      }

      CatbirdHairline(extent: .contentInset(Space.md))

      summaryRow(
        systemImage: "lock.shield",
        iconColor: catbirdTheme.text(.secondary),
        title: String(localized: "Encrypted Chat")
      ) {
        Text(String(localized: "Link After Sign-In"))
          .appFont(AppTextRole.footnote.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.secondary))
      }
    }
    .catbirdCard(.embed, radius: .lg)
    .accessibilityIdentifier("qr-login-approval-summary-card")
  }

  private func summaryRow<Value: View>(
    systemImage: String,
    iconColor: Color,
    title: String,
    @ViewBuilder value: () -> Value
  ) -> some View {
    HStack(spacing: Space.sm) {
      Image(systemName: systemImage)
        .catbirdSymbol(.row, weight: .semibold)
        .foregroundStyle(iconColor)
        .accessibilityHidden(true)

      Text(title)
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(catbirdTheme.text(.primary))

      Spacer(minLength: Space.sm)

      value()
    }
    .padding(Space.md)
  }

  private var guidanceCopy: some View {
    Text(
      String(
        localized:
          "Continue to sign in with your account server. After signing in, open Settings > Account > Chat Backup & Recovery to link encrypted chat."
      )
    )
    .appFont(AppTextRole.footnote)
    .foregroundStyle(catbirdTheme.text(.secondary))
    .fixedSize(horizontal: false, vertical: true)
  }

  private var actionButtons: some View {
    VStack(spacing: Space.sm) {
      Button(action: onContinueSignIn) {
        Label(String(localized: "Continue Sign-In"), systemImage: "arrow.right.circle.fill")
      }
      .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
      .accessibilityIdentifier("qr-login-oauth-continue-button")

      Button(action: onStartOver) {
        Text(String(localized: "Start Over with New QR"))
      }
      .buttonStyle(.catbird(.quiet, size: .md, fullWidth: true))
      .accessibilityIdentifier("qr-login-start-over-button")
    }
  }
}
