//
//  CircleAccessRecoveryHelper.swift
//  Catbird
//

import AuthenticationServices
import Foundation
import Observation
import Petrel
import SwiftUI

/// Shared two-step recovery flow for Private Circles authorization and expiry.
///
/// Coordinates gateway `.circleSpaces` permission upgrades, feed reloads, and
/// AppView OAuth consent for both `.needsAuthorization` and `.expired` states,
/// fencing every suspension point against account switches, model invalidation,
/// and superseded recovery attempts.
@MainActor
@Observable
final class CircleAccessRecoveryHelper {
  enum Outcome: Equatable, Sendable {
    /// Recovery succeeded and `model.accessState` is now `.active`.
    case recovered
    /// Flow exited cleanly without error (user cancelled or gateway state changed).
    case cancelled
    /// Account switched, model was invalidated, or a newer recovery superseded this one.
    case stale
    /// Recovery did not reach `.active` and produced a user-facing error message.
    case failed(String)
  }

  @ObservationIgnored private let authCoordinator: CircleAppViewAuthCoordinator
  @ObservationIgnored private var generation: Int = 0

  init(authCoordinator: CircleAppViewAuthCoordinator = .shared) {
    self.authCoordinator = authCoordinator
  }

  /// Runs the full recovery flow using SwiftUI environment dependencies.
  func recover(
    model: CircleFeedModel,
    appState: AppState,
    appStateManager: AppStateManager,
    webAuthenticationSession: WebAuthenticationSession
  ) async -> Outcome {
    await recover(
      model: model,
      isAccountActive: { expectedDID in
        appState.userDID == expectedDID
          && AppStateManager.shared.lifecycle.userDID == expectedDID
      },
      ensureGatewayPermission: {
        try await appStateManager.authentication.ensureGatewayPermission(.circleSpaces) { authURL in
          try await webAuthenticationSession.authenticateCatbird(
            using: authURL,
            callbackRoute: .permissionCallback,
            preferredBrowserSession: .shared
          )
        }
      },
      authorizeAppView: { [authCoordinator] did in
        await authCoordinator.authorize(did: did, using: webAuthenticationSession)
      }
    )
  }

  /// Runs the two-step recovery flow with injectable gateway and AppView seams.
  func recover(
    model: CircleFeedModel,
    isAccountActive: @escaping @MainActor (String) -> Bool,
    ensureGatewayPermission: @escaping @MainActor () async throws -> Void,
    authorizeAppView: @escaping @MainActor (DID) async -> Void
  ) async -> Outcome {
    let currentDID = model.accountDID
    guard !currentDID.isEmpty,
          isAccountActive(currentDID),
          !model.isInvalidated,
          let did = try? DID(didString: currentDID) else {
      return .stale
    }

    generation += 1
    let localGeneration = generation

    // 1. Gateway progressive scope upgrade: ensure Circle Spaces permission on gateway session.
    // If already granted, ensureGatewayPermission returns immediately without prompting.
    do {
      try await ensureGatewayPermission()
    } catch is CancellationError {
      // User dismissed the consent sheet; leave retryable and do not mark as failure.
      return .cancelled
    } catch let error as GatewayPermissionError where error == .cancelled {
      // User dismissed the consent sheet; leave retryable and do not mark as failure.
      return .cancelled
    } catch let error as GatewayPermissionError where error == .stateChanged {
      // Account switched during flow; do not set error on stale account.
      return .cancelled
    } catch {
      guard isStillValid(
        generation: localGeneration,
        did: currentDID,
        model: model,
        isAccountActive: isAccountActive
      ) else {
        return .stale
      }
      return .failed(
        (error as? CircleError)?.userFacingMessage(
          action: String(localized: "authorize Circles", comment: "Action phrase when Circles authorization fails")
        ) ?? UserFacingError.message(
          for: error,
          action: String(localized: "authorize Circles", comment: "Action phrase when Circles authorization fails")
        ) ?? String(localized: "Couldn’t authorize Circles right now. Please try again.", comment: "Fallback error when Circles authorization fails")
      )
    }

    // Account / generation fence check after gateway upgrade.
    guard isStillValid(
      generation: localGeneration,
      did: currentDID,
      model: model,
      isAccountActive: isAccountActive
    ) else {
      return .stale
    }

    // If gateway upgrade granted access, reload the model first to see if access is now active.
    // If model reload succeeds, do not unnecessarily prompt AppView consent again.
    var reloadError: CircleError?
    var reloadErrorMessage: String?
    do {
      try await model.load()
    } catch {
      guard isStillValid(
        generation: localGeneration,
        did: currentDID,
        model: model,
        isAccountActive: isAccountActive
      ) else {
        return .stale
      }
      reloadError = error as? CircleError
      reloadErrorMessage = (error as? CircleError)?.userFacingMessage(
        action: String(localized: "load your Circles", comment: "Action phrase when reloading Circles fails")
      ) ?? UserFacingError.message(
        for: error,
        action: String(localized: "load your Circles", comment: "Action phrase when reloading Circles fails")
      )
    }

    // Account / generation fence check after model reload.
    guard isStillValid(
      generation: localGeneration,
      did: currentDID,
      model: model,
      isAccountActive: isAccountActive
    ) else {
      return .stale
    }

    if model.accessState == .active {
      return .recovered
    }

    guard model.accessState == .needsAuthorization || model.accessState == .expired else {
      if let reloadErrorMessage {
        return .failed(reloadErrorMessage)
      }
      return .cancelled
    }

    // 2. AppView authorization: if AppView still needs user consent, authorize it.
    var didAttemptAppViewAuth = false
    if authCoordinator.needsAuthorization(for: currentDID) {
      didAttemptAppViewAuth = true
      await authorizeAppView(did)
    }

    // Account / generation fence check after AppView authorization.
    guard isStillValid(
      generation: localGeneration,
      did: currentDID,
      model: model,
      isAccountActive: isAccountActive
    ) else {
      return .stale
    }

    if didAttemptAppViewAuth {
      switch authCoordinator.state {
      case .authorized:
        do {
          try await model.load()
          guard isStillValid(
            generation: localGeneration,
            did: currentDID,
            model: model,
            isAccountActive: isAccountActive
          ) else {
            return .stale
          }
          if model.accessState == .active {
            return .recovered
          }
          return reloadErrorMessage.map { .failed($0) } ?? .cancelled
        } catch {
          guard isStillValid(
            generation: localGeneration,
            did: currentDID,
            model: model,
            isAccountActive: isAccountActive
          ) else {
            return .stale
          }
          let typed = error as? CircleError
          if Self.isAuthorizationRefusal(typed),
             !authCoordinator.needsAuthorization(for: currentDID) {
            return .failed(CircleManagementCopy.feedConsentNotAccepted)
          }
          return .failed(
            typed?.userFacingMessage(
              action: String(localized: "load your Circles", comment: "Action phrase when reloading Circles after consent fails")
            ) ?? UserFacingError.message(
              for: error,
              action: String(localized: "load your Circles", comment: "Action phrase when reloading Circles after consent fails")
            ) ?? String(localized: "Couldn’t load your Circles right now. Please try again.", comment: "Fallback error when reloading Circles after consent fails")
          )
        }
      case .failed(let message):
        return .failed(message)
      case .idle, .authorizing:
        // User dismissed the consent sheet or another attempt took over; leave retryable.
        return .cancelled
      }
    }

    if Self.isAuthorizationRefusal(reloadError),
       !authCoordinator.needsAuthorization(for: currentDID) {
      return .failed(CircleManagementCopy.feedConsentNotAccepted)
    }
    if let reloadErrorMessage {
      return .failed(reloadErrorMessage)
    }
    return .cancelled
  }

  // MARK: - Helpers

  private func isStillValid(
    generation localGeneration: Int,
    did currentDID: String,
    model: CircleFeedModel,
    isAccountActive: @MainActor (String) -> Bool
  ) -> Bool {
    localGeneration == self.generation
      && isAccountActive(currentDID)
      && !model.isInvalidated
      && model.accountDID == currentDID
  }

  private static func isAuthorizationRefusal(_ error: CircleError?) -> Bool {
    error == .authRequired || error == .notAuthorized || error == .accessExpired
  }
}
