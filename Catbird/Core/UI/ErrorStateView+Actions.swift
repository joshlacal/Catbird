import AuthenticationServices
import SwiftUI

extension ErrorStateView {
  var showsCustomServerRecovery: Bool {
    guard let error else { return false }
    return UserFacingError.isCustomServerAuthorizationError(
      error,
      target: serverTarget
    )
  }

  var actionMode: ErrorRecoveryActionMode {
    if let error {
      return ErrorRecoveryActionMode.resolve(
        for: error,
        canSignIn: signInAction != nil || appStateManager != nil,
        hasRetry: retryAction != nil
      )
    }
    return retryAction != nil ? .retryOnly : .none
  }

  @ViewBuilder
  var actionStack: some View {
    let hasPrimaryActions = showsCustomServerRecovery || actionMode != .none
    if hasPrimaryActions || showsSupportReportButton {
      VStack(spacing: Space.sm) {
        actionButtons
        if showsSupportReportButton {
          supportReportButton(size: .md)
        }
      }
    }
  }

  @ViewBuilder
  private var actionButtons: some View {
    if showsCustomServerRecovery {
      serverRecoveryButtons
    } else {
      switch actionMode {
      case .signInAndRetry:
        VStack(spacing: Space.sm) {
          Button("Sign In Again") {
            performSignIn()
          }
          .disabled(isSigningIn)
          .buttonStyle(.catbird(.primary, size: .md, isLoading: isSigningIn))

          if let retryAction {
            Button("Try Again") {
              retryAction()
            }
            .disabled(isSigningIn)
            .buttonStyle(.catbird(.tonal, size: .md))
          }
        }
      case .signInOnly:
        Button("Sign In Again") {
          performSignIn()
        }
        .disabled(isSigningIn)
        .buttonStyle(.catbird(.primary, size: .md, isLoading: isSigningIn))
      case .retryOnly:
        if let retryAction {
          Button("Try Again") {
            retryAction()
          }
          .buttonStyle(.catbird(.primary, size: .md))
        }
      case .none:
        EmptyView()
      }
    }
  }

  @MainActor
  func performSignIn() {
    if let signInAction {
      signInAction()
      return
    }
    guard !isSigningIn, let manager = appStateManager else { return }
    let session = webAuthenticationSession
    isSigningIn = true
    Task { @MainActor in
      defer { self.isSigningIn = false }
      await AccountReauthentication.signInActiveAccount(
        appStateManager: manager,
        webAuthenticationSession: session,
        onSignedIn: self.retryAction
      )
    }
  }
}
