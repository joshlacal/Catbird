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

  /// An encrypted Circle needs both its Space and the owner's chat mailbox.
  /// Only explicit user actions may open the browser.
  static func ensurePermission(
    encrypted: Bool,
    accountDID: String,
    appState: AppState,
    manager: AppStateManager,
    using session: WebAuthenticationSession
  ) async throws {
    func checkAccount() throws {
      try Task.checkCancellation()
      guard !accountDID.isEmpty, manager.lifecycle.appState === appState,
        appState.userDID == accountDID, manager.lifecycle.userDID == accountDID
      else {
        throw GatewayPermissionError.stateChanged
      }
    }
    try checkAccount()
    let present: @MainActor (URL) async throws -> URL = { authURL in
      try await session.authenticateCatbird(
        using: authURL, callbackRoute: .permissionCallback, preferredBrowserSession: .shared
      )
    }
    if encrypted {
      try await manager.authentication.ensureEncryptedCirclePermissions(present: present)
    } else {
      try await manager.authentication.ensureGatewayPermission(.circleSpaces, present: present)
    }
    try checkAccount()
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
        try await webAuthenticationSession.authenticateCatbird(
          using: authURL,
          callbackRoute: .permissionCallback,
          preferredBrowserSession: .shared
        )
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
