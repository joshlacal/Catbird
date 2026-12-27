//
//  AppLockAuthenticator.swift
//  Catbird
//
//  Device-owner authentication seam (biometrics with passcode fallback) used by AppLockCoordinator.
//

import Foundation
import LocalAuthentication

/// Result of one device-owner authentication attempt.
enum AppLockAuthOutcome: Equatable, Sendable {
  case success
  case failed
  case cancelled
  /// The device has no owner authentication set up (no passcode or login password).
  case notConfigured
}

/// Whether the device can run owner authentication at all.
enum AppLockDeviceAuthAvailability: Equatable, Sendable {
  case available
  /// No passcode is set, so no unlock could ever succeed.
  case notConfigured
}

/// Device-owner authentication seam (biometrics with passcode fallback). Injected so the
/// state machine is testable without LocalAuthentication.
@MainActor
protocol AppLockAuthenticating: AnyObject {
  func deviceAuthAvailability() async -> AppLockDeviceAuthAvailability
  func authenticate(reason: String) async -> AppLockAuthOutcome
}

/// LocalAuthentication-backed authenticator using `.deviceOwnerAuthentication`, so a
/// biometric lockout still lets the owner unlock with the device passcode.
@MainActor
final class LocalAuthenticationAppLockAuthenticator: AppLockAuthenticating {
  func deviceAuthAvailability() async -> AppLockDeviceAuthAvailability {
    // canEvaluatePolicy can touch the Secure Enclave; keep it off the main thread.
    await Task.detached(priority: .userInitiated) {
      var error: NSError?
      if LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) {
        return AppLockDeviceAuthAvailability.available
      }
      // Only a missing passcode counts as "cannot lock". Any other error stays locked.
      if let error, error.domain == LAError.errorDomain, error.code == LAError.Code.passcodeNotSet.rawValue {
        return .notConfigured
      }
      return .available
    }.value
  }

  func authenticate(reason: String) async -> AppLockAuthOutcome {
    let context = LAContext()
    do {
      let success = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
      return success ? .success : .failed
    } catch let error as LAError {
      switch error.code {
      case .userCancel, .appCancel, .systemCancel:
        return .cancelled
      case .passcodeNotSet:
        return .notConfigured
      default:
        return .failed
      }
    } catch {
      return .failed
    }
  }
}
