import AuthenticationServices
import SwiftUI

extension WebAuthenticationSession {
  enum CatbirdOAuthCallbackRoute: Sendable {
    case oauthCallback
    case permissionCallback

    var path: String {
      switch self {
      case .oauthCallback:
        return "/oauth/callback"
      case .permissionCallback:
        return "/oauth/permission-callback"
      }
    }

    var callback: ASWebAuthenticationSession.Callback {
      .https(host: "catbird.blue", path: path)
    }
  }

  /// Runs a Catbird gateway OAuth or permission flow using the universal-link HTTPS callback.
  @MainActor
  func authenticateCatbird(
    using authURL: URL,
    callbackRoute: CatbirdOAuthCallbackRoute,
    preferredBrowserSession: BrowserSession = .shared
  ) async throws -> URL {
    try await authenticate(
      using: authURL,
      callback: callbackRoute.callback,
      preferredBrowserSession: preferredBrowserSession,
      additionalHeaderFields: [:]
    )
  }

  /// Shows the account server's encrypted-chat permission page and returns the URL it
  /// finished on. Used by every screen that offers Allow Access.
  @MainActor
  func presentEncryptedChatConsent(_ authURL: URL) async throws -> URL {
    try await authenticateCatbird(
      using: authURL,
      callbackRoute: .permissionCallback,
      preferredBrowserSession: .shared
    )
  }
}

extension AppState {
  /// Called from an explicit opt-in. Foreground and background initialization never
  /// present an account permission request on their own.
  @MainActor
  func optInToMLSChat(using session: WebAuthenticationSession) async throws {
    try await setUpEncryptedChatFromSetup(additionalScopes: []) { authURL in
      try await session.presentEncryptedChatConsent(authURL)
    }
  }
}
