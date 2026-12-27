//
//  AccountSwitcherView+Support.swift
//  Catbird
//
//  Structured error recovery, retry classification, and support report helpers
//  for AccountSwitcherView.
//

import SwiftUI

struct AccountSwitcherError: Equatable, Sendable {
  enum RetryTarget: Equatable, Sendable {
    case switchAccount(did: String)
    case reauthenticate(did: String)

    var accountDID: String {
      switch self {
      case .switchAccount(let did), .reauthenticate(let did):
        return did
      }
    }
  }

  let message: String
  let retryTarget: RetryTarget?

  init(message: String, retryTarget: RetryTarget? = nil) {
    self.message = message
    self.retryTarget = retryTarget
  }

  static func fromSwitchOutcome(
    _ outcome: AccountSwitchOutcome,
    targetDID: String,
    hasComposerTransfer: Bool = false
  ) -> AccountSwitcherError? {
    switch outcome {
    case .switched, .unchanged, .cancelled:
      return nil
    case .busy:
      return AccountSwitcherError(
        message: String(
          localized: "Another account is still switching. Try again in a moment.",
          comment: "Error when trying to switch accounts while a switch is already in progress."
        ),
        retryTarget: .switchAccount(did: targetDID)
      )
    case .blockedBySettings(let message):
      return AccountSwitcherError(message: message)
    case .failed(let message):
      return AccountSwitcherError(
        message: message,
        retryTarget: .switchAccount(did: targetDID)
      )
    case .needsReauthentication:
      guard hasComposerTransfer else { return nil }
      return AccountSwitcherError(
        message: String(
          localized: "Sign in to that account again before moving this draft to it.",
          comment: "Error when target account session is expired during a draft transfer."
        )
      )
    }
  }

  @MainActor
  static func fromReauthenticationResult(
    _ result: AccountReauthentication.Result,
    targetDID: String,
    hasLoginHandle: Bool
  ) -> AccountSwitcherError? {
    let retryTarget: RetryTarget? = hasLoginHandle ? .reauthenticate(did: targetDID) : nil
    switch result {
    case .signedIn, .cancelled:
      return nil
    case .signedInToDifferentAccount:
      return AccountSwitcherError(
        message: String(
          localized: "Sign-in finished for a different account. Try again.",
          comment: "Error when re-authentication completes for a different account than expected."
        ),
        retryTarget: retryTarget
      )
    case .failed(let message):
      return AccountSwitcherError(
        message: message,
        retryTarget: retryTarget
      )
    }
  }
}

extension AccountSwitcherView {
  var supportMLSRuntimeAllowed: Bool {
    appStateManager.lifecycle.appState?.isMLSRuntimeAllowed ?? false
  }

  func presentSupportSheet(initialContext: String? = nil) {
    supportSheetRequest = AuthSupportSheetRequest(initialContext: initialContext)
  }

  var helpActionRow: some View {
    Button {
      presentSupportSheet(initialContext: error?.message)
    } label: {
      Label("Help", systemImage: "questionmark.circle")
    }
    .disabled(isInteractionLocked)
    .accessibilityIdentifier("accountSwitcher.help")
  }

  var emptyStateHelpButton: some View {
    Button {
      presentSupportSheet(initialContext: error?.message)
    } label: {
      Label("Help", systemImage: "questionmark.circle")
    }
    .buttonStyle(.catbird(.quiet, size: .md))
    .disabled(isInteractionLocked)
    .accessibilityIdentifier("accountSwitcher.empty.help")
  }

  @ViewBuilder
  func errorSection(for activeError: AccountSwitcherError) -> some View {
    Section {
      VStack(alignment: .leading, spacing: Space.sm) {
        Text("Error")
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.semantic(.danger))

        Text(activeError.message)
          .appFont(AppTextRole.callout)
          .foregroundStyle(theme.text(.secondary))
      }
      .padding(.vertical, Space.xs)

      if let retryTarget = activeError.retryTarget {
        Button {
          Task {
            await retryError(retryTarget)
          }
        } label: {
          switch retryTarget {
          case .switchAccount:
            Label("Try Again", systemImage: "arrow.clockwise")
          case .reauthenticate:
            Label("Sign In Again", systemImage: "arrow.clockwise")
          }
        }
        .disabled(isInteractionLocked)
        .accessibilityIdentifier("accountSwitcher.error.tryAgain")
      }

      Button {
        presentSupportSheet(initialContext: activeError.message)
      } label: {
        Label("Report a Problem", systemImage: "exclamationmark.bubble")
      }
      .disabled(isInteractionLocked)
      .accessibilityIdentifier("accountSwitcher.error.reportProblem")

      Button("Dismiss") {
        error = nil
      }
      .foregroundStyle(theme.text(.secondary))
      .accessibilityIdentifier("accountSwitcher.error.dismiss")
    }
  }

  @MainActor
  func reauthenticationError(_ result: AccountReauthentication.Result, for did: String) -> AccountSwitcherError? {
    AccountSwitcherError.fromReauthenticationResult(
      result,
      targetDID: did,
      hasLoginHandle: appStateManager.authentication.loginHandle(forAccount: did) != nil
    )
  }

  @MainActor
  func retryError(_ target: AccountSwitcherError.RetryTarget) async {
    guard !isInteractionLocked, error?.retryTarget == target else { return }
    switch target {
    case .switchAccount:
      guard let account = accounts.first(where: { $0.did == target.accountDID }), !account.isActive else {
        error = nil
        return
      }
      await switchToAccount(account)
    case .reauthenticate:
      isSwitchingAccount = true
      defer { isSwitchingAccount = false }
      // A completed or cancelled browser request cannot be resumed. Start a new
      // authorization for the same account and verify the returned identity.
      await requestReauthentication(forAccount: target.accountDID)
    }
  }
}
