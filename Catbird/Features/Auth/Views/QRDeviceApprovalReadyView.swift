import SwiftUI

/// Truthful post-approval summary shown on the New Device before continuing into standard ATProto OAuth.
@MainActor
struct QRDeviceApprovalReadyView: View {
  let did: String
  let hasEncryptedChatHandoff: Bool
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

  @ViewBuilder
  private var approvalBanner: some View {
    if hasEncryptedChatHandoff {
      CatbirdNotice(
        tone: .success,
        title: Text(String(localized: "Device & Encrypted Chat Approved")),
        message: Text(
          String(
            localized:
              "Your existing device approved this device and staged your encrypted chat handoff for \(did).",
            comment:
              "Message shown after an existing device approves hybrid-PQ QR handoff with encrypted chat handoff staged"
          )
        )
      )
      .accessibilityIdentifier("qr-login-oauth-continue-notice")
    } else {
      CatbirdNotice(
        tone: .warning,
        title: Text(String(localized: "Sign-In Approved Without Encrypted Chat")),
        message: Text(
          String(
            localized:
              "Your existing device approved sign-in for \(did), but didn’t include an encrypted chat handoff. Start over with a new QR code to link encrypted chat, or continue signing in now.",
            comment:
              "Warning shown when an existing device approves QR sign-in without staging PartridgeAppHandoff"
          )
        ),
        actionTitle: Text(String(localized: "Start Over with New QR")),
        action: onStartOver
      )
      .accessibilityIdentifier("qr-login-handoff-missing-notice")
    }
  }

  private var summaryCard: some View {
    let handoffTone: CatbirdTone = hasEncryptedChatHandoff ? .success : .warning
    let handoffColor = handoffTone.color(in: catbirdTheme)
    return VStack(spacing: 0) {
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
        systemImage: hasEncryptedChatHandoff ? "checkmark.shield.fill" : "exclamationmark.shield.fill",
        iconColor: handoffColor,
        title: String(localized: "Encrypted Chat Handoff")
      ) {
        Text(
          hasEncryptedChatHandoff
            ? String(localized: "Verified & Staged")
            : String(localized: "Not Included")
        )
        .appFont(AppTextRole.footnote.weight(.semibold))
        .foregroundStyle(handoffColor)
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
      hasEncryptedChatHandoff
        ? String(
          localized:
            "Continue to sign in with your account server. Your encrypted chats will unlock automatically after sign-in."
        )
        : String(
          localized:
            "Continue to sign in with your account server, then approve encrypted chat from Settings > Account > Chat Backup & Recovery."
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
