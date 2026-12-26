import OSLog
import Petrel
import SwiftUI

/// Opened by the link in a message that asks to confirm an email address.
struct VerifyEmailIntentView: View {
  let code: String

  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  @State private var email = ""
  @State private var isConfirming = false
  @State private var isSuccess = false
  @State private var errorMessage: String?
  @State private var canReload = false

  private let logger = Logger(subsystem: "blue.catbird", category: "ExternalURLIntentViews")

  init(code: String) {
    self.code = code
  }

  var body: some View {
    IntentSheet(
      title: Text("Verify Email", comment: "Navigation bar title for email verification sheet."),
      closeTitle: isSuccess ? "Close" : "Cancel"
    ) {
      if isSuccess {
        confirmation
      } else {
        question
      }
    }
    .task {
      await loadCurrentEmail()
    }
  }

  // MARK: - Content

  @ViewBuilder
  private var question: some View {
    heading(
      Text("Confirm Email Address", comment: "Title of the email verification dialog."),
      message: prompt,
      systemImage: "envelope.badge.shield.half.filled",
      color: theme.accentChrome
    )

    if let errorMessage {
      CatbirdNotice(
        tone: .danger,
        message: Text(errorMessage),
        actionTitle: canReload ? Text("Try Again") : nil,
        action: { Task { await loadCurrentEmail() } }
      )
    }

    Button {
      Task { await confirm() }
    } label: {
      Text("Confirm Email", comment: "Primary action button to confirm the user's email address.")
    }
    .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true, isLoading: isConfirming || isLoadingEmail))
    .disabled(isConfirming || email.isEmpty)
  }

  @ViewBuilder
  private var confirmation: some View {
    heading(
      Text("Email Confirmed", comment: "Title shown after an account email address is confirmed."),
      message: Text(
        "\(email) is now confirmed.", comment: "Confirmation message — variable is the user's email address."),
      systemImage: "checkmark.circle.fill",
      color: theme.semantic(.success)
    )

    Button {
      dismiss()
    } label: {
      Text("Done", comment: "Button dismissing the email confirmation sheet.")
    }
    .buttonStyle(.catbird(.primary, size: .lg, fullWidth: true))
  }

  private var prompt: Text {
    if email.isEmpty {
      Text(
        "Confirm the email address for your account?",
        comment: "Prompt asking whether to confirm the account's email address before the address has loaded.")
    } else {
      Text(
        "Confirm **\(email)** as your email address?",
        comment: "Prompt asking whether to confirm a specific email address — variable is the email address.")
    }
  }

  private func heading(_ title: Text, message: Text, systemImage: String, color: Color) -> some View {
    VStack(spacing: Space.sm) {
      Image(systemName: systemImage)
        .catbirdSymbol(.hero)
        .foregroundStyle(color)
        .accessibilityHidden(true)
        .padding(.bottom, Space.sm)
      title
        .appFont(AppTextRole.prominentHeading)
        .foregroundStyle(theme.text(.primary))
        .accessibilityAddTraits(.isHeader)
      message
        .appFont(AppTextRole.body)
        .foregroundStyle(theme.text(.secondary))
    }
    .multilineTextAlignment(.center)
    .padding(.vertical, Space.sm)
  }

  private var isLoadingEmail: Bool {
    email.isEmpty && errorMessage == nil
  }

  // MARK: - Requests

  private func loadCurrentEmail() async {
    errorMessage = nil
    canReload = false
    guard let client = appState.atProtoClient else {
      errorMessage = signedOutMessage
      return
    }
    do {
      let (statusCode, session) = try await client.com.atproto.server.getSession()
      guard (200...299).contains(statusCode) else {
        logger.error("getSession failed with HTTP \(statusCode, privacy: .public)")
        errorMessage = String(
          localized: "Couldn’t load your account details. Try again.",
          comment: "Error shown when fetching account details for email confirmation fails.")
        canReload = true
        return
      }
      guard let sessionEmail = session?.email, !sessionEmail.isEmpty else {
        errorMessage = String(
          localized: "This account doesn’t have an email address yet. Add one in Settings.",
          comment: "Error shown when confirming email on an account with no email configured.")
        return
      }
      email = sessionEmail
    } catch {
      logger.error("getSession failed: \(error.localizedDescription, privacy: .public)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(
          localized: "load your account details", comment: "Action phrase for loading account details."))
      canReload = true
    }
  }

  private func confirm() async {
    guard let client = appState.atProtoClient else {
      errorMessage = signedOutMessage
      return
    }

    isConfirming = true
    errorMessage = nil
    defer { isConfirming = false }

    do {
      let input = ComAtprotoServerConfirmEmail.Input(email: email, token: code)
      let statusCode = try await client.com.atproto.server.confirmEmail(input: input)
      guard (200...299).contains(statusCode) else {
        logger.error("confirmEmail failed with HTTP \(statusCode, privacy: .public)")
        errorMessage = expiredLinkMessage
        return
      }

      let (sessionStatus, session) = try await client.com.atproto.server.getSession()
      guard (200...299).contains(sessionStatus), let session else {
        logger.error("getSession after confirmEmail failed with HTTP \(sessionStatus, privacy: .public)")
        errorMessage = String(
          localized: "Your email may be confirmed, but Catbird couldn’t check. Look in Settings to make sure.",
          comment: "Message shown when post-confirmation session refresh fails.")
        return
      }

      if session.emailConfirmed == true {
        isSuccess = true
      } else {
        errorMessage = expiredLinkMessage
      }
    } catch {
      logger.error("confirmEmail failed: \(error.localizedDescription, privacy: .public)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "confirm your email", comment: "Action phrase for confirming email address."))
    }
  }

  private var signedOutMessage: String {
    String(
      localized: "Sign in to confirm your email.",
      comment: "Error shown when trying to verify email while signed out.")
  }

  private var expiredLinkMessage: String {
    String(
      localized: "We couldn’t confirm your email. The link may have expired. Request a new one from Settings.",
      comment: "Error shown when an email verification token fails or is expired.")
  }
}
