//
//  LoadFailureViews.swift
//  Catbird
//

import AuthenticationServices
import SwiftUI

/// Recovery copy for thread and interaction-list load failures. Raw error
/// details belong in the log, never on screen.
enum LoadFailureCopy {
  static func suggestion(for error: Error) -> String {
    suggestion(for: UserFacingError.kind(of: error))
  }

  static func suggestion(for kind: UserFacingError.Kind) -> String {
    switch kind {
    case .offline:
      return String(localized: "Check your connection and try again.", comment: "Recovery suggestion when loading fails due to being offline")
    case .timedOut:
      return String(localized: "The server took too long to respond. Try again.", comment: "Recovery suggestion when a request times out")
    case .rateLimited:
      return String(localized: "Wait a moment and try again.", comment: "Recovery suggestion when rate limited")
    case .signInRequired:
      return String(localized: "Sign in again and try again.", comment: "Recovery suggestion when authentication has expired")
    case .server:
      return String(localized: "The server is having trouble right now. Try again later.", comment: "Recovery suggestion when the server returns an error")
    case .notFound:
      return String(localized: "This post may have been deleted.", comment: "Recovery suggestion when a post is not found")
    case .cancelled, .notAllowed, .other:
      return String(localized: "Something went wrong. Try again.", comment: "Generic recovery suggestion when loading fails")
    }
  }

  static func systemImage(for error: Error) -> String {
    UserFacingError.kind(of: error) == .offline ? "wifi.exclamationmark" : "exclamationmark.triangle"
  }
}

/// Full-screen state shown when the first page of a list fails to load.
struct ListLoadFailureView: View {
  @Environment(AppStateManager.self) private var appStateManager: AppStateManager?
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession
  @State private var isSigningIn = false

  let title: LocalizedStringKey
  let error: Error
  let signInAction: (() -> Void)?
  let onRetry: () -> Void

  init(
    title: LocalizedStringKey,
    error: Error,
    signInAction: (() -> Void)? = nil,
    onRetry: @escaping () -> Void
  ) {
    self.title = title
    self.error = error
    self.signInAction = signInAction
    self.onRetry = onRetry
  }

  var body: some View {
    ContentUnavailableView {
      Label(title, systemImage: LoadFailureCopy.systemImage(for: error))
    } description: {
      Text(LoadFailureCopy.suggestion(for: error))
    } actions: {
      if showsSignInAction {
        VStack(spacing: Space.sm) {
          Button(String(localized: "Sign In Again", comment: "Primary button to re-authenticate when a session has expired.")) {
            performSignIn()
          }
          .disabled(isSigningIn)
          .buttonStyle(.catbird(.primary, isLoading: isSigningIn))

          Button(String(localized: "Try Again", comment: "Secondary retry button shown alongside Sign In Again."), action: onRetry)
            .disabled(isSigningIn)
            .buttonStyle(.catbird(.tonal))
        }
      } else {
        Button("Try Again", action: onRetry)
          .buttonStyle(.catbird(.primary))
      }
    }
  }

  nonisolated static func showsSignInAction(
    for error: Error,
    hasSignInAction: Bool,
    hasAppStateManager: Bool
  ) -> Bool {
    ErrorStateView.showsSignInAction(
      for: error,
      hasSignInAction: hasSignInAction,
      hasAppStateManager: hasAppStateManager
    )
  }

  private var showsSignInAction: Bool {
    Self.showsSignInAction(
      for: error,
      hasSignInAction: signInAction != nil,
      hasAppStateManager: appStateManager != nil
    )
  }

  private func performSignIn() {
    guard !isSigningIn else { return }
    if let signInAction {
      signInAction()
      return
    }
    guard let manager = appStateManager else { return }
    let session = webAuthenticationSession
    isSigningIn = true
    Task { @MainActor in
      defer { self.isSigningIn = false }
      await AccountReauthentication.signInActiveAccount(
        appStateManager: manager,
        webAuthenticationSession: session,
        onSignedIn: self.onRetry
      )
    }
  }
}

/// Inline row shown when a later page fails, so already-loaded rows stay visible.
struct ListPageFailureRow: View {
  let onRetry: () -> Void

  var body: some View {
    VStack(spacing: 8) {
      Text("Couldn’t load more.")
        .appFont(AppTextRole.footnote)
        .foregroundStyle(Color.secondary)
        .multilineTextAlignment(.center)
      Button("Try Again", action: onRetry)
        .buttonStyle(.catbird(.tonal, size: .sm))
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 8)
  }
}
