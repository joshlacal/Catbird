import AuthenticationServices
import Foundation
import SwiftUI

/// Grants the Circle Spaces permission for the active account, then checks Circles again.
///
/// Sign-in does not ask for this permission, so an account that never granted it reads
/// as Circles-unknown. The composer and the feeds drawer offer this flow where the
/// user looks for Circles, instead of only in Settings > Account.
@MainActor
enum CircleEnablement {
  enum Outcome: Equatable {
    /// The permission is granted and this account's servers support Circles.
    case enabled
    /// The permission is granted, but this account's server does not support Circles.
    case unavailable
    /// The permission is granted, but the check could not confirm Circles yet.
    case unconfirmed
    /// The user closed the permission request.
    case cancelled
    /// The active account changed while the flow ran; its result belongs to no one.
    case superseded
  }

  /// Requests the permission (skipped when already granted) and re-runs the capability probe.
  /// Throws only failures the user should see; cancellation and account changes are outcomes.
  static func enable(
    appState: AppState,
    using webAuthenticationSession: WebAuthenticationSession
  ) async throws -> Outcome {
    let manager = AppStateManager.shared
    guard manager.lifecycle.appState === appState else { return .superseded }
    let accountDID = appState.userDID
    do {
      try await manager.authentication.ensureGatewayPermission(.circleSpaces) { authURL in
        if #available(iOS 17.4, macOS 14.4, *) {
          return try await webAuthenticationSession.authenticate(
            using: authURL,
            callback: .https(host: "catbird.blue", path: "/oauth/permission-callback"),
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
    } catch is CancellationError {
      return .cancelled
    } catch GatewayPermissionError.cancelled {
      return .cancelled
    } catch GatewayPermissionError.stateChanged {
      return .superseded
    }
    guard manager.lifecycle.appState === appState, appState.userDID == accountDID else {
      return .superseded
    }
    await appState.probeCircleCapabilities()
    guard manager.lifecycle.appState === appState, appState.userDID == accountDID else {
      return .superseded
    }
    switch appState.circleCapability {
    case .supported: return .enabled
    case .unsupported: return .unavailable
    case .unknown:
      appState.noteCircleEnablementUnconfirmed()
      return .unconfirmed
    }
  }

  /// Text for an outcome the user should hear about, or nil when there is nothing to say.
  static func message(for outcome: Outcome) -> String? {
    switch outcome {
    case .enabled, .cancelled, .superseded:
      return nil
    case .unavailable:
      return String(
        localized: "Circles is unavailable on this account’s server.",
        comment: "Shown after granting Circles permission when the account's server does not support Circles."
      )
    case .unconfirmed:
      return String(
        localized: "Couldn’t confirm Circles availability. Check your connection and try again.",
        comment: "Shown after granting Circles permission when the availability check was inconclusive."
      )
    }
  }
}
