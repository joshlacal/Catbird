import AuthenticationServices
import SwiftUI

extension WebAuthenticationSession {
  /// Shows the account server's encrypted-chat permission page and returns the URL it
  /// finished on. Used by every screen that offers Allow Access.
  @MainActor
  func presentEncryptedChatConsent(_ authURL: URL) async throws -> URL {
    if #available(iOS 17.4, macOS 14.4, *) {
      return try await authenticate(
        using: authURL,
        callback: .https(host: "catbird.blue", path: "/oauth/permission-callback"),
        preferredBrowserSession: .shared,
        additionalHeaderFields: [:]
      )
    } else {
      return try await authenticate(
        using: authURL,
        callbackURLScheme: "catbird",
        preferredBrowserSession: .shared
      )
    }
  }
}
