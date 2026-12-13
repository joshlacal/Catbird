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
      Petrel.NetworkError.responseError(statusCode: 401)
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
      ATProtoXRPCError(error: "InternalServerError", statusCode: 500)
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
      .toast(message: "Signing in took too long. Try again.")
    ])
  }

  // MARK: - Recovery Explanations

  @Test("Every UserFacingError.Kind produces non-empty plain-language recovery copy")
  func allKindsProvideRecoveryExplanations() {
    for kind in UserFacingError.Kind.allCases {
      let copy = UserFacingError.recoveryExplanation(for: kind)
      #expect(!copy.isEmpty)
      #expect(!copy.contains("NSError"))
      #expect(!copy.contains("URLError"))
    }

    #expect(
      UserFacingError.recoveryExplanation(for: .offline)
        == "You’re offline. Check your connection and try again."
    )
    #expect(
      UserFacingError.recoveryExplanation(for: .timedOut)
        == "This is taking longer than usual. Try again in a moment."
    )
    #expect(
      UserFacingError.recoveryExplanation(for: .rateLimited)
        == "Too many requests. Wait a moment and try again."
    )
    #expect(
      UserFacingError.recoveryExplanation(for: .notFound)
        == "This content isn’t available. It may have been deleted."
    )
    #expect(
      UserFacingError.recoveryExplanation(for: .notAllowed)
        == "You don’t have permission to view this."
    )
    #expect(
      UserFacingError.recoveryExplanation(for: .signInRequired)
        == "Sign in again to continue."
    )
    #expect(
      UserFacingError.recoveryExplanation(for: .server)
        == "The server is having trouble right now. Try again in a moment."
    )
    #expect(
      UserFacingError.recoveryExplanation(for: .cancelled)
        == "Something went wrong. Try again."
    )
    #expect(
      UserFacingError.recoveryExplanation(for: .other)
        == "Something went wrong. Try again."
    )
  }

  @Test("recoveryExplanation(for: Error) maps errors and wrapped status codes without leaking raw details")
  func errorRecoveryExplanationsHideRawTechnicalDetails() {
    let rawDetail = "InternalSwiftType_DecodingError_HTTP_502_raw_detail"
    let wrappedRateLimit = NSError(
      domain: "TestViewModel",
      code: 429,
      userInfo: [NSLocalizedDescriptionKey: rawDetail]
    )
    let wrappedServerError = NSError(
      domain: "TestViewModel",
      code: 502,
      userInfo: [NSLocalizedDescriptionKey: rawDetail]
    )
    let wrappedOtherError = NSError(
      domain: "TestViewModel",
      code: 999,
      userInfo: [NSLocalizedDescriptionKey: rawDetail]
    )

    let cases: [(Error, UserFacingError.Kind)] = [
      (URLError(.notConnectedToInternet), .offline),
      (URLError(.timedOut), .timedOut),
      (Petrel.NetworkError.responseError(statusCode: 429), .rateLimited),
      (Petrel.NetworkError.responseError(statusCode: 404), .notFound),
      (Petrel.NetworkError.responseError(statusCode: 403), .notAllowed),
      (AuthenticationError.sessionExpired, .signInRequired),
      (Petrel.NetworkError.responseError(statusCode: 503), .server),
      (CancellationError(), .cancelled),
      (wrappedRateLimit, .rateLimited),
      (wrappedServerError, .server),
      (wrappedOtherError, .other)
    ]

    for (error, expectedKind) in cases {
      let explanation = UserFacingError.recoveryExplanation(for: error)
      #expect(explanation == UserFacingError.recoveryExplanation(for: expectedKind))
      #expect(!explanation.contains(rawDetail))
      #expect(!explanation.contains("429"))
      #expect(!explanation.contains("502"))
      #expect(!explanation.contains("503"))
    }
  }

  @Test("recoverySystemImage uses wifi symbol only for offline errors")
  func recoverySystemImageMatchesOfflineStatus() {
    #expect(UserFacingError.recoverySystemImage(for: .offline) == "wifi.exclamationmark")
    #expect(UserFacingError.recoverySystemImage(for: URLError(.notConnectedToInternet)) == "wifi.exclamationmark")

    for kind in UserFacingError.Kind.allCases where kind != .offline {
      #expect(UserFacingError.recoverySystemImage(for: kind) == "exclamationmark.triangle")
    }
  }
}
