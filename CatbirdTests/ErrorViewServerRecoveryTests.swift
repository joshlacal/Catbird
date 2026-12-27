import Foundation
import Petrel
import Testing

@testable import Catbird

extension ErrorViewSignInRecoveryTests {
  // MARK: - Custom Server Authorization Recovery

  @Test(
    "HTTP 401 and 403 surface custom-server recovery only for the mismatching server and preserve sign-in/retry actions"
  )
  @MainActor
  func customServerMismatchTargetsMatchingServerAndPreservesActions() {
    let appViewMismatch = CatbirdOAuthScopes.CustomServerAuthorizationMismatch(
      appViewUnsupported: true,
      chatUnsupported: false
    )
    let authErrors: [(error: Error, expectedMode: ErrorRecoveryActionMode)] = [
      (Petrel.NetworkError.responseError(statusCode: 401), .signInAndRetry),
      (Petrel.NetworkError.responseError(statusCode: 403), .retryOnly),
      (ATProtoXRPCError(error: "AuthRequired", statusCode: 401), .signInAndRetry),
      (ATProtoXRPCError(error: "Forbidden", statusCode: 403), .retryOnly)
    ]

    for (error, expectedMode) in authErrors {
      // Matches only when the failing request targeted the mismatching server (.appView).
      #expect(UserFacingError.isCustomServerAuthorizationError(error, target: .appView, mismatch: appViewMismatch))
      #expect(!UserFacingError.isCustomServerAuthorizationError(error, target: .chat, mismatch: appViewMismatch))
      #expect(!UserFacingError.isCustomServerAuthorizationError(error, target: nil, mismatch: appViewMismatch))

      let matchingMessage = UserFacingError.message(
        for: error,
        action: "load your timeline",
        serverTarget: .appView,
        mismatch: appViewMismatch
      )
      #expect(matchingMessage != nil)
      #expect(matchingMessage?.contains("custom server") == true)
      #expect(matchingMessage?.contains("Servers") == true)
      #expect(matchingMessage?.contains("401") == false)
      #expect(matchingMessage?.contains("403") == false)
      #expect(matchingMessage?.contains("transition:") == false)

      let wrongServerMessage = UserFacingError.message(
        for: error,
        action: "load messages",
        serverTarget: .chat,
        mismatch: appViewMismatch
      )
      #expect(wrongServerMessage?.contains("custom server") == false)

      let untargetedMessage = UserFacingError.message(
        for: error,
        action: "load videos",
        mismatch: appViewMismatch
      )
      #expect(untargetedMessage?.contains("custom server") == false)

      // Sign In Again and Try Again remain available instead of being replaced.
      #expect(
        ErrorRecoveryActionMode.resolve(
          for: error,
          canSignIn: true,
          hasRetry: true
        ) == expectedMode
      )
    }

  }

  @Test("The error view offers custom-server recovery only for the server that refused")
  @MainActor
  func errorViewScopesCustomServerRecovery() {
    let appViewMismatch = CatbirdOAuthScopes.CustomServerAuthorizationMismatch(
      appViewUnsupported: true,
      chatUnsupported: false
    )

    // Verify ErrorStateView scopes showsCustomServerRecovery to the mismatching server while keeping actionMode intact.
    let accountDID = "did:plc:errorstateview-test"
    defer { CatbirdOAuthScopes.clearActiveServerAuthorizationContext(for: accountDID) }
    CatbirdOAuthScopes.updateActiveServerAuthorizationContext(
      accountDID: accountDID,
      appViewDID: "did:web:custom.example.org#bsky_appview",
      chatDID: CatbirdOAuthScopes.defaultBlueskyChatDID,
      grantedScopes: Set(CatbirdOAuthScopes.granularSignInScopes)
    )

    let error401 = Petrel.NetworkError.responseError(statusCode: 401)
    let appViewErrorView = ErrorStateView(
      error: error401,
      serverTarget: .appView,
      retryAction: {},
      signInAction: {}
    )
    #expect(appViewErrorView.showsCustomServerRecovery == true)
    #expect(appViewErrorView.actionMode == .signInAndRetry)

    let chatErrorView = ErrorStateView(
      error: error401,
      serverTarget: .chat,
      retryAction: {},
      signInAction: {}
    )
    #expect(chatErrorView.showsCustomServerRecovery == false)
    #expect(chatErrorView.actionMode == .signInAndRetry)

    let untargetedErrorView = ErrorStateView(
      error: error401,
      retryAction: {},
      signInAction: {}
    )
    #expect(untargetedErrorView.showsCustomServerRecovery == false)
    #expect(untargetedErrorView.actionMode == .signInAndRetry)

    // Non-auth errors (e.g. 503 or offline) never trigger custom-server recovery.
    let serverError = Petrel.NetworkError.responseError(statusCode: 503)
    #expect(!UserFacingError.isCustomServerAuthorizationError(serverError, target: .appView, mismatch: appViewMismatch))
    let serverMessage = UserFacingError.message(
      for: serverError,
      action: "load your timeline",
      serverTarget: .appView,
      mismatch: appViewMismatch
    )
    #expect(serverMessage?.contains("custom server") == false)
  }

  @Test("ChatManager maps HTTP 401/403 to customServerUnauthorized when custom chat server is uncovered")
  @MainActor
  func chatManagerMaps401And403ToCustomServerUnauthorized() {
    let chatManager = ChatManager()
    let chatMismatch = CatbirdOAuthScopes.CustomServerAuthorizationMismatch(
      appViewUnsupported: false,
      chatUnsupported: true
    )

    #expect(chatManager.chatAuthorizationError(forStatusCode: 401, mismatch: chatMismatch) == .customServerUnauthorized)
    #expect(chatManager.chatAuthorizationError(forStatusCode: 403, mismatch: chatMismatch) == .customServerUnauthorized)
    #expect(chatManager.chatAuthorizationError(forStatusCode: 500, mismatch: chatMismatch) == .networkError(code: 500))
    #expect(chatManager.chatAuthorizationError(forStatusCode: 401, mismatch: nil) == .networkError(code: 401))
    #expect(chatManager.chatAuthorizationError(forStatusCode: 403, mismatch: nil) == .networkError(code: 403))

    let description = ChatManager.ChatError.customServerUnauthorized.errorDescription ?? ""
    #expect(description.contains("custom chat server"))
    #expect(description.contains("Servers"))
    #expect(!description.contains("401"))
    #expect(!description.contains("403"))
  }

  @Test("ChatManager background poll shows customServerUnauthorized at most once per account and server")
  @MainActor
  func chatManagerBackgroundPollDeduplicatesCustomServerAlertPerAccountAndServer() {
    let chatManager = ChatManager()
    let accountAServer1 = ChatManager.CustomServerAlertKey(
      accountDID: "did:plc:alice",
      chatDID: "did:web:chat-a.example.org#bsky_chat"
    )
    let accountAServer2 = ChatManager.CustomServerAlertKey(
      accountDID: "did:plc:alice",
      chatDID: "did:web:chat-b.example.org#bsky_chat"
    )
    let accountBServer1 = ChatManager.CustomServerAlertKey(
      accountDID: "did:plc:bob",
      chatDID: "did:web:chat-a.example.org#bsky_chat"
    )

    // First background poll for (alice, chat-a) surfaces the alert.
    #expect(chatManager.surfaceCustomServerUnauthorized(isBackgroundPoll: true, key: accountAServer1) == true)
    #expect(chatManager.errorState == .customServerUnauthorized)

    // User dismisses the alert; subsequent background polls for the same account + server stay silent.
    chatManager.errorState = nil
    #expect(chatManager.surfaceCustomServerUnauthorized(isBackgroundPoll: true, key: accountAServer1) == false)
    #expect(chatManager.errorState == nil)

    // Switching to a different custom chat server for the same account surfaces once.
    #expect(chatManager.surfaceCustomServerUnauthorized(isBackgroundPoll: true, key: accountAServer2) == true)
    #expect(chatManager.errorState == .customServerUnauthorized)
    chatManager.errorState = nil
    #expect(chatManager.surfaceCustomServerUnauthorized(isBackgroundPoll: true, key: accountAServer2) == false)
    #expect(chatManager.errorState == nil)

    // Switching to a different account on the first custom chat server surfaces once.
    #expect(chatManager.surfaceCustomServerUnauthorized(isBackgroundPoll: true, key: accountBServer1) == true)
    #expect(chatManager.errorState == .customServerUnauthorized)
    chatManager.errorState = nil
    #expect(chatManager.surfaceCustomServerUnauthorized(isBackgroundPoll: true, key: accountBServer1) == false)
    #expect(chatManager.errorState == nil)

    // Explicit user-initiated actions still surface the error even after background dismissal.
    #expect(chatManager.surfaceCustomServerUnauthorized(isBackgroundPoll: false, key: accountAServer1) == true)
    #expect(chatManager.errorState == .customServerUnauthorized)
  }
}
