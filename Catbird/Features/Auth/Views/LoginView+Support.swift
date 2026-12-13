//
//  LoginView+Support.swift
//  Catbird
//
//  Signed-out support report entry points and sheet presentation helpers for LoginView.
//

import SwiftUI

extension LoginView {
  struct SupportSheetRequest: Identifiable {
    let id = UUID()
    let initialNotes: String
  }

  func presentSupportSheet(initialContext: String? = nil) {
    let trimmed = initialContext?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let redacted = trimmed.isEmpty ? "" : DiagnosticBundleRedactor.redact(trimmed)
    supportSheetRequest = SupportSheetRequest(initialNotes: redacted)
  }

  func supportReportSheet(for request: SupportSheetRequest) -> some View {
    SupportReportSheet(
      mlsRuntimeAllowed: false,
      initialCategory: .account,
      initialNotes: request.initialNotes
    )
  }

  @ViewBuilder
  func signInErrorActions(
    errorMessage: String,
    hasExpiredAccount: Bool,
    onPrimaryAction: @escaping () -> Void
  ) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Space.sm) {
        signInErrorActionButtons(
          errorMessage: errorMessage,
          hasExpiredAccount: hasExpiredAccount,
          onPrimaryAction: onPrimaryAction
        )
      }
      VStack(spacing: Space.sm) {
        signInErrorActionButtons(
          errorMessage: errorMessage,
          hasExpiredAccount: hasExpiredAccount,
          onPrimaryAction: onPrimaryAction
        )
      }
    }
    .padding(.top, Space.xs)
  }

  @ViewBuilder
  private func signInErrorActionButtons(
    errorMessage: String,
    hasExpiredAccount: Bool,
    onPrimaryAction: @escaping () -> Void
  ) -> some View {
    Button(hasExpiredAccount ? "Sign In Again" : "Try Again", action: onPrimaryAction)
      .buttonStyle(.catbird(.tonal, size: .md))

    Button {
      presentSupportSheet(initialContext: errorMessage)
    } label: {
      Text("Report a Problem")
    }
    .buttonStyle(.catbird(.quiet, size: .md))
    .accessibilityIdentifier("login.error.reportProblem")
  }

  func expiredSessionReportProblemButton(errorContext: String?) -> some View {
    Button {
      let fallback = String(
        localized: "Session expired while signing in.",
        comment: "Default diagnostic context when reporting a problem from the expired-session card."
      )
      presentSupportSheet(initialContext: errorContext ?? fallback)
    } label: {
      Label("Report a Problem", systemImage: "ladybug")
    }
    .buttonStyle(.catbird(.quiet, size: .md, fullWidth: true))
    .accessibilityIdentifier("login.expired.reportProblem")
  }

  func helpFooterButton(errorContext: String?) -> some View {
    Button {
      presentSupportSheet(initialContext: errorContext)
    } label: {
      Text("Help")
    }
    .buttonStyle(.plain)
    .frame(minHeight: ControlHeight.minHitTarget)
    .accessibilityIdentifier("login.help")
  }
}
