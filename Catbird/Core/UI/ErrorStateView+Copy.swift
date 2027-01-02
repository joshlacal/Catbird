import SwiftUI

extension ErrorStateView {
  /// A connection problem looks like one; everything else shares the warning triangle.
  var resolvedSymbol: String {
    if let systemImage {
      return systemImage
    }
    if let error, UserFacingError.kind(of: error) == .offline {
      return "wifi.exclamationmark"
    }
    return "exclamationmark.triangle.fill"
  }

  var resolvedTitle: String {
    if let title, !title.isEmpty {
      return title
    }
    return String(localized: "Something went wrong", comment: "Default full-screen error state title.")
  }

  /// Plain-language explanation of the failure.
  ///
  /// Raw error text (HTTP codes, decoder messages) stays in the logs of whoever produced the error.
  var resolvedDescription: String {
    if let messageOverride, !messageOverride.isEmpty {
      return messageOverride
    }
    guard let error else {
      return String(localized: "Please try again.", comment: "Generic fallback error state explanation.")
    }
    if let action, !action.isEmpty {
      return UserFacingError.message(for: error, action: action, serverTarget: serverTarget)
        ?? String(
          localized: "Couldn’t \(action). Try again.",
          comment: "Fallback error state explanation when error maps to nil."
        )
    }
    // Errors that carry copy written for people keep it, as they do when an action is named.
    if let description = (error as? any UserFacingLocalizedError)?.errorDescription, !description.isEmpty {
      return description
    }
    if showsCustomServerRecovery {
      return UserFacingError.customServerRecoveryMessage(target: serverTarget)
    }
    switch UserFacingError.kind(of: error) {
    case .offline:
      return String(
        localized: "You’re offline. Check your connection and try again.",
        comment: "Error state explanation when device has no internet connection."
      )
    case .timedOut:
      return String(
        localized: "This is taking longer than usual. Try again in a moment.",
        comment: "Error state explanation when network request times out."
      )
    case .rateLimited:
      return String(
        localized: "Too many requests. Wait a moment and try again.",
        comment: "Error state explanation when server rate-limits requests."
      )
    case .notFound:
      return String(
        localized: "This content isn’t available. It may have been deleted.",
        comment: "Error state explanation when requested content is 404/missing."
      )
    case .notAllowed:
      return String(
        localized: "You don’t have permission to view this.",
        comment: "Error state explanation when access is forbidden."
      )
    case .signInRequired:
      return String(
        localized: "Sign in again to continue.",
        comment: "Error state explanation when session requires re-authentication."
      )
    case .server:
      return String(
        localized: "The server is having trouble right now. Try again in a moment.",
        comment: "Error state explanation when server returns 5xx error."
      )
    case .cancelled, .other:
      // View models often wrap a bad HTTP response in an NSError whose code is the status.
      let code = (error as NSError).code
      if code == 429 {
        return String(
          localized: "Too many requests. Wait a moment and try again.",
          comment: "Error state explanation when server rate-limits requests."
        )
      }
      if (500...599).contains(code) {
        return String(
          localized: "The server is having trouble right now. Try again in a moment.",
          comment: "Error state explanation when server returns 5xx error."
        )
      }
      return String(localized: "Please try again.", comment: "Generic fallback error state explanation.")
    }
  }
}
