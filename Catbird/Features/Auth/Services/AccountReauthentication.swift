import AuthenticationServices
import OSLog
import SwiftUI

// MARK: - Account Re-authentication

/// Signs in again to a saved account whose session expired, using the same browser
/// sign-in and gateway callback handling as adding an account.
@MainActor
enum AccountReauthentication {
  enum Feedback: Equatable {
    case alert(title: String, message: String)
    case toast(message: String)
    case none
  }

  enum Result: Equatable {
    /// Signed in to the requested account. The auth observer finishes the switch.
    case signedIn(did: String)
    /// Signed in, but to a different account than requested.
    case signedInToDifferentAccount
    case cancelled
    case failed(String)

    /// Feedback for the scene-root flow, which has no picker error field.
    var feedback: Feedback {
      switch self {
      case .signedInToDifferentAccount:
        return .alert(
          title: String(
            localized: "Couldn’t Sign In",
            comment: "Alert title when re-authentication completes for the wrong account."
          ),
          message: String(
            localized: "Sign-in finished for a different account. Try again.",
            comment: "Alert message when re-authentication completes for a different account than requested."
          )
        )
      case .failed(let message):
        return .toast(message: message)
      case .signedIn, .cancelled:
        return .none
      }
    }
  }

  private static let logger = Logger(subsystem: "blue.catbird", category: "AccountReauthentication")
  nonisolated private static let timeout: Duration = .seconds(120)

  /// Re-authenticates the currently active account and runs `onSignedIn` when sign-in succeeds.
  @discardableResult
  static func signInActiveAccount(
    appStateManager: AppStateManager,
    webAuthenticationSession: WebAuthenticationSession,
    onSignedIn: (() -> Void)? = nil
  ) async -> Result {
    guard let did = appStateManager.lifecycle.userDID else {
      logger.error("Active-account re-authentication skipped: no active account DID")
      let result = Result.failed(
        String(
          localized: "Sign in again to continue.",
          comment: "Error shown when re-authentication is triggered without an active account."
        )
      )
      handleOutcome(
        result,
        applyFeedback: { applyFeedback($0, to: appStateManager) },
        onSignedIn: onSignedIn
      )
      return result
    }

    let result = await signIn(
      toAccount: did,
      appStateManager: appStateManager,
      webAuthenticationSession: webAuthenticationSession
    )
    handleOutcome(
      result,
      applyFeedback: { applyFeedback($0, to: appStateManager) },
      onSignedIn: onSignedIn
    )
    return result
  }

  /// Applies `result.feedback` and invokes `onSignedIn` only when sign-in succeeded for the
  /// requested account.
  @discardableResult
  static func handleOutcome(
    _ result: Result,
    applyFeedback: (Feedback) -> Void,
    onSignedIn: (() -> Void)? = nil
  ) -> Bool {
    applyFeedback(result.feedback)
    guard case .signedIn = result else { return false }
    onSignedIn?()
    return true
  }

  /// Applies feedback from a re-authentication result to the scene-root alert or active toast host.
  static func applyFeedback(_ feedback: Feedback, to appStateManager: AppStateManager) {
    switch feedback {
    case .alert(let title, let message):
      // The callback may transition to another account, replacing its toast host.
      appStateManager.authentication.pendingAuthAlert = AuthenticationManager.AuthAlert(
        title: title, message: message
      )
    case .toast(let message):
      appStateManager.lifecycle.appState?.toastManager.show(
        ToastItem(message: message, icon: "exclamationmark.triangle.fill")
      )
    case .none:
      break
    }
  }

  /// Starts browser sign-in for `did`, prefilled with its saved handle.
  static func signIn(
    toAccount did: String,
    appStateManager: AppStateManager,
    webAuthenticationSession: WebAuthenticationSession
  ) async -> Result {
    let authentication = appStateManager.authentication
    guard let handle = authentication.loginHandle(forAccount: did) else {
      logger.error("Re-authentication has no saved handle for the account")
      appStateManager.discardExpiredAccountIfInactive(did)
      return .failed(
        String(
          localized: "Catbird couldn’t find this account’s handle. Remove the account and add it again.",
          comment: "Error shown when a saved account has no handle stored for re-authentication."
        )
      )
    }
    do {
      let authURL = try await authentication.login(handle: handle)
      let request = AppState.ReauthenticationRequest(handle: handle, did: did, authURL: authURL)
      return await complete(
        request, appStateManager: appStateManager, webAuthenticationSession: webAuthenticationSession
      )
    } catch {
      logger.error("Re-authentication could not start: \(error.localizedDescription)")
      await settleAbandonedSignIn(for: did, appStateManager: appStateManager)
      return .failed(AuthenticationManager.userFacingMessage(for: error))
    }
  }

  /// Finishes a sign-in whose authorization URL already exists.
  static func complete(
    _ request: AppState.ReauthenticationRequest,
    appStateManager: AppStateManager,
    webAuthenticationSession: WebAuthenticationSession
  ) async -> Result {
    let authentication = appStateManager.authentication
    do {
      let callbackURL = try await authenticate(
        using: request.authURL, webAuthenticationSession: webAuthenticationSession
      )
      try await authentication.handleGatewayCallback(callbackURL)
      guard authentication.state.userDID == request.did else {
        logger.warning("Re-authentication finished for a different account")
        return .signedInToDifferentAccount
      }
      logger.info("Re-authentication finished")
      return .signedIn(did: request.did)
    } catch is ASWebAuthenticationSessionError {
      logger.notice("Re-authentication was cancelled")
      await authentication.cancelGatewayOAuthFlow()
      await settleAbandonedSignIn(for: request.did, appStateManager: appStateManager)
      return .cancelled
    } catch AuthError.timeout {
      logger.error("Re-authentication timed out")
      await authentication.cancelGatewayOAuthFlow()
      await settleAbandonedSignIn(for: request.did, appStateManager: appStateManager)
      return .failed(
        String(
          localized: "Signing in took too long. Try again.",
          comment: "Error shown when browser sign-in times out."
        )
      )
    } catch {
      logger.error("Re-authentication failed: \(error.localizedDescription)")
      await settleAbandonedSignIn(for: request.did, appStateManager: appStateManager)
      return .failed(AuthenticationManager.userFacingMessage(for: error))
    }
  }

  /// Opens the browser sign-in, giving up after `timeout`.
  private static func authenticate(
    using authURL: URL,
    webAuthenticationSession: WebAuthenticationSession
  ) async throws -> URL {
    try await withThrowingTaskGroup(of: URL.self) { group in
      group.addTask { @MainActor in
        if #available(iOS 17.4, macOS 14.4, *) {
          return try await webAuthenticationSession.authenticate(
            using: authURL,
            callback: .https(host: "catbird.blue", path: "/oauth/callback"),
            preferredBrowserSession: .shared,
            additionalHeaderFields: [:]
          )
        } else {
          return try await webAuthenticationSession.authenticate(
            using: authURL,
            callbackURLScheme: "catbird",
            preferredBrowserSession: .shared
          )
        }
      }
      group.addTask {
        try await Task.sleep(for: timeout)
        throw AuthError.timeout
      }
      defer { group.cancelAll() }
      guard let callbackURL = try await group.next() else { throw AuthError.timeout }
      return callbackURL
    }
  }

  /// Puts authentication back on the active account and forgets the abandoned target.
  private static func settleAbandonedSignIn(for did: String, appStateManager: AppStateManager) async {
    await appStateManager.restoreActiveAccountAfterAbandonedSignIn()
    appStateManager.discardExpiredAccountIfInactive(did)
  }
}

// MARK: - Session Expired Prompt

/// Presents `AppStateManager.pendingReauthenticationPrompt` above an account's content.
/// It stays hidden while a sign-out alert is up and on the sign-in screen, which has its own flow.
struct AccountReauthenticationPromptModifier: ViewModifier {
  let appStateManager: AppStateManager
  @Environment(\.webAuthenticationSession) private var webAuthenticationSession

  private var isPresented: Binding<Bool> {
    Binding(
      get: {
        appStateManager.pendingReauthenticationPrompt != nil
          && appStateManager.authentication.pendingAuthAlert == nil
          && appStateManager.lifecycle.appState != nil
      },
      set: { _ in
        // The buttons resolve the prompt; dismissing alone must not lose it.
      }
    )
  }

  func body(content: Content) -> some View {
    content
      .alert(
        "Session Expired",
        isPresented: isPresented,
        presenting: appStateManager.pendingReauthenticationPrompt
      ) { prompt in
        Button("Sign In Again") {
          signIn(prompt)
        }
        Button("Cancel", role: .cancel) {
          appStateManager.cancelReauthenticationPrompt()
        }
      } message: { prompt in
        Text(prompt.message)
      }
  }

  private func signIn(_ prompt: AppStateManager.ReauthenticationPrompt) {
    appStateManager.pendingReauthenticationPrompt = nil
    let manager = appStateManager
    let session = webAuthenticationSession
    Task { @MainActor in
      let result = await AccountReauthentication.signIn(
        toAccount: prompt.did, appStateManager: manager, webAuthenticationSession: session
      )
      AccountReauthentication.applyFeedback(result.feedback, to: manager)
    }
  }
}
