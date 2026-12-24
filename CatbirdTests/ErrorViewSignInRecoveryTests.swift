import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Error view sign-in recovery")
struct ErrorViewSignInRecoveryTests {
  // MARK: - Error Classification

  @Test("AuthenticationError.sessionExpired classifies as .signInRequired")
  func sessionExpiredClassifiesAsSignInRequired() {
    #expect(UserFacingError.kind(of: AuthenticationError.sessionExpired) == .signInRequired)
    #expect(UserFacingError.kind(of: Petrel.NetworkError.expiredToken) == .signInRequired)
    #expect(UserFacingError.kind(of: Petrel.NetworkError.responseError(statusCode: 401)) == .signInRequired)
  }

  @Test("Non-session AuthenticationError cases do not classify as .signInRequired")
  func otherAuthenticationErrorsDoNotTriggerSignInRequired() {
    #expect(UserFacingError.kind(of: AuthenticationError.invalidCredentials) == .other)
    #expect(UserFacingError.kind(of: AuthenticationError.accountSuspended) == .other)
  }

  // MARK: - Recovery Action Selection

  @Test("Sign-in-required errors select sign-in action when sign-in is available")
  func signInRequiredSelectsSignInAction() {
    let authErrors: [Error] = [
      AuthenticationError.sessionExpired,
      Petrel.NetworkError.expiredToken,
      Petrel.NetworkError.responseError(statusCode: 401),
    ]

    for error in authErrors {
      #expect(
        ErrorRecoveryActionMode.resolve(for: error, canSignIn: true, hasRetry: true)
          == .signInAndRetry
      )
      #expect(
        ErrorRecoveryActionMode.resolve(for: error, canSignIn: true, hasRetry: false)
          == .signInOnly
      )
      #expect(
        ErrorRecoveryActionMode.resolve(for: error, canSignIn: false, hasRetry: true)
          == .retryOnly
      )
      #expect(
        ErrorRecoveryActionMode.resolve(for: error, canSignIn: false, hasRetry: false)
          == .none
      )
    }
  }

  @Test("Offline and server errors keep retry-only action even when sign-in is available")
  func nonAuthErrorsSelectRetryOnly() {
    let nonAuthErrors: [Error] = [
      URLError(.notConnectedToInternet),
      Petrel.NetworkError.requestFailed,
      Petrel.NetworkError.responseError(statusCode: 503),
      ATProtoXRPCError(error: "InternalServerError", statusCode: 500),
    ]

    for error in nonAuthErrors {
      #expect(UserFacingError.kind(of: error) == .offline || UserFacingError.kind(of: error) == .server)
      #expect(
        ErrorRecoveryActionMode.resolve(for: error, canSignIn: true, hasRetry: true)
          == .retryOnly
      )
      #expect(
        ErrorRecoveryActionMode.resolve(for: error, canSignIn: true, hasRetry: false)
          == .none
      )
    }
  }

  // MARK: - Re-authentication Outcome Handling

  @Test("onSignedIn executes only when re-authentication returns .signedIn")
  @MainActor
  func onSignedInExecutesOnlyOnSignedInResult() {
    var signedInCount = 0
    var recordedFeedback: [AccountReauthentication.Feedback] = []

    let signedInHandled = AccountReauthentication.handleOutcome(
      .signedIn(did: "did:plc:aaaaaaaaaaaaaaaaaaaaaaaa"),
      applyFeedback: { recordedFeedback.append($0) },
      onSignedIn: { signedInCount += 1 }
    )
    #expect(signedInHandled == true)
    #expect(signedInCount == 1)

    let wrongAccountHandled = AccountReauthentication.handleOutcome(
      .signedInToDifferentAccount,
      applyFeedback: { recordedFeedback.append($0) },
      onSignedIn: { signedInCount += 1 }
    )
    #expect(wrongAccountHandled == false)
    #expect(signedInCount == 1)

    let cancelledHandled = AccountReauthentication.handleOutcome(
      .cancelled,
      applyFeedback: { recordedFeedback.append($0) },
      onSignedIn: { signedInCount += 1 }
    )
    #expect(cancelledHandled == false)
    #expect(signedInCount == 1)

    let failedHandled = AccountReauthentication.handleOutcome(
      .failed("Signing in took too long. Try again."),
      applyFeedback: { recordedFeedback.append($0) },
      onSignedIn: { signedInCount += 1 }
    )
    #expect(failedHandled == false)
    #expect(signedInCount == 1)

    #expect(recordedFeedback == [
      .none,
      .alert(
        title: "Couldn’t Sign In",
        message: "Sign-in finished for a different account. Try again."
      ),
      .none,
      .toast(message: "Signing in took too long. Try again."),
    ])
  }

  // MARK: - ErrorStateView Presentation & Styles

  @Test("ErrorStateView uses default title and UserFacingError copy with optional action")
  @MainActor
  func errorStateViewResolvesTitleAndActionCopy() {
    let error = URLError(.notConnectedToInternet)
    let defaultView = ErrorStateView(error: error, retryAction: {})
    #expect(defaultView.style == .fullScreen)
    #expect(defaultView.resolvedTitle == String(localized: "Something went wrong"))
    #expect(
      defaultView.resolvedDescription
        == String(localized: "You’re offline. Check your connection and try again.")
    )

    let customView = ErrorStateView(
      error: error,
      title: "Couldn’t load likes",
      action: "load likes",
      style: .compact,
      retryAction: {}
    )
    #expect(customView.style == .compact)
    #expect(customView.resolvedTitle == "Couldn’t load likes")
    #expect(customView.resolvedDescription == UserFacingError.message(for: error, action: "load likes"))
  }

  @Test("ErrorStateView message initializer defaults to compact style and preserves message copy")
  @MainActor
  func errorStateViewMessageInitializerUsesCompactStyle() {
    let message = "Couldn’t load feeds. Please try again."
    let view = ErrorStateView(message: message, retryAction: {})
    #expect(view.style == .compact)
    #expect(view.resolvedDescription == message)

    let titledView = ErrorStateView(
      message: message,
      title: "Feeds unavailable",
      style: .fullScreen,
      retryAction: {}
    )
    #expect(titledView.style == .fullScreen)
    #expect(titledView.resolvedTitle == "Feeds unavailable")
    #expect(titledView.resolvedDescription == message)
  }

  @Test("The symbol says offline only for a missing connection, unless the caller picks one")
  @MainActor
  func errorStateViewSymbol() {
    #expect(ErrorStateView(error: URLError(.notConnectedToInternet)).resolvedSymbol == "wifi.exclamationmark")
    #expect(ErrorStateView(error: URLError(.badServerResponse)).resolvedSymbol == "exclamationmark.triangle.fill")
    #expect(ErrorStateView(message: "Try again.").resolvedSymbol == "exclamationmark.triangle.fill")
    #expect(ErrorStateView(message: "Try again.", systemImage: "lock.fill").resolvedSymbol == "lock.fill")
  }

  @Test("An error written for people keeps its own words")
  @MainActor
  func errorStateViewKeepsWrittenCopy() {
    struct WrittenError: UserFacingLocalizedError {
      var errorDescription: String? { "This list is private." }
    }
    #expect(ErrorStateView(error: WrittenError()).resolvedDescription == "This list is private.")
  }
}
