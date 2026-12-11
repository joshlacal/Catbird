import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Error view sign-in recovery")
@MainActor
struct ErrorViewSignInRecoveryTests {
  // MARK: - Error Classification

  @Test("AuthenticationError.sessionExpired classifies as signInRequired")
  func sessionExpiredClassifiesAsSignInRequired() {
    #expect(UserFacingError.kind(of: AuthenticationError.sessionExpired) == .signInRequired)
    #expect(UserFacingError.kind(of: AuthenticationError.invalidCredentials) == .other)
    #expect(UserFacingError.kind(of: AuthenticationError.accountSuspended) == .other)
  }

  // MARK: - Sign-In Action Selection

  @Test("Sign In Again action is shown for signInRequired errors when a sign-in path exists")
  func showsSignInActionForAuthErrors() {
    let authErrors: [Error] = [
      AuthenticationError.sessionExpired,
      Petrel.NetworkError.expiredToken,
      Petrel.NetworkError.responseError(statusCode: 401)
    ]

    for error in authErrors {
      #expect(
        ErrorStateView.showsSignInAction(
          for: error, hasSignInAction: false, hasAppStateManager: true
        )
      )
      #expect(
        ErrorStateView.showsSignInAction(
          for: error, hasSignInAction: true, hasAppStateManager: false
        )
      )
      #expect(
        !ErrorStateView.showsSignInAction(
          for: error, hasSignInAction: false, hasAppStateManager: false
        )
      )

      #expect(
        ListLoadFailureView.showsSignInAction(
          for: error, hasSignInAction: false, hasAppStateManager: true
        )
      )
      #expect(
        ListLoadFailureView.showsSignInAction(
          for: error, hasSignInAction: true, hasAppStateManager: false
        )
      )
      #expect(
        !ListLoadFailureView.showsSignInAction(
          for: error, hasSignInAction: false, hasAppStateManager: false
        )
      )
    }
  }

  @Test("Sign In Again action is hidden for offline and server errors")
  func hidesSignInActionForNonAuthErrors() {
    let nonAuthErrors: [Error] = [
      URLError(.notConnectedToInternet),
      Petrel.NetworkError.responseError(statusCode: 503)
    ]

    for error in nonAuthErrors {
      #expect(
        !ErrorStateView.showsSignInAction(
          for: error, hasSignInAction: true, hasAppStateManager: true
        )
      )
      #expect(
        !ListLoadFailureView.showsSignInAction(
          for: error, hasSignInAction: true, hasAppStateManager: true
        )
      )
    }
  }

  // MARK: - Active Account Re-authentication Dispatch

  @Test("onSignedIn runs only when re-authentication succeeds for the active account")
  func onSignedInRunsOnlyOnSignedIn() async {
    let did = "did:plc:aaaaaaaaaaaaaaaaaaaaaaaa"

    var signedInCalls = 0
    var recordedFeedback: [AccountReauthentication.Feedback] = []
    let success = await AccountReauthentication.signInActiveAccount(
      userDID: did,
      performSignIn: { requestedDID in
        #expect(requestedDID == did)
        return .signedIn(did: did)
      },
      applyFeedback: { recordedFeedback.append($0) },
      onSignedIn: { signedInCalls += 1 }
    )
    #expect(success == .signedIn(did: did))
    #expect(signedInCalls == 1)
    #expect(recordedFeedback == [.none])

    let nonSuccessResults: [AccountReauthentication.Result] = [
      .cancelled,
      .signedInToDifferentAccount,
      .failed("Signing in took too long. Try again.")
    ]

    for expected in nonSuccessResults {
      var retryCount = 0
      var feedback: AccountReauthentication.Feedback?
      let result = await AccountReauthentication.signInActiveAccount(
        userDID: did,
        performSignIn: { _ in expected },
        applyFeedback: { feedback = $0 },
        onSignedIn: { retryCount += 1 }
      )
      #expect(result == expected)
      #expect(retryCount == 0)
      #expect(feedback == expected.feedback)
    }
  }

  @Test("Missing active userDID skips sign-in and retry while surfacing failure feedback")
  func missingUserDIDSkipsSignInAndRetry() async {
    for missingDID in [nil, ""] {
      var signInStarted = false
      var retryCount = 0
      var feedback: AccountReauthentication.Feedback?

      let result = await AccountReauthentication.signInActiveAccount(
        userDID: missingDID,
        performSignIn: { _ in
          signInStarted = true
          return .signedIn(did: "did:plc:unexpected")
        },
        applyFeedback: { feedback = $0 },
        onSignedIn: { retryCount += 1 }
      )

      #expect(!signInStarted)
      #expect(retryCount == 0)
      if case .failed(let message) = result {
        #expect(!message.isEmpty)
        #expect(feedback == .toast(message: message))
      } else {
        Issue.record("Expected .failed result when userDID is missing, got \(result)")
      }
    }
  }
}
