//
//  InviteScannerState.swift
//  Catbird
//
//  Testable state machine managing camera authorization, availability,
//  startup failures, torch gating, and retry sessions for InviteScannerView.
//

import AVFoundation
import Foundation

/// Presentation mode for `InviteScannerView`.
enum InviteScannerMode: Equatable, Sendable {
  case permissionDenied
  case unavailable
  case activeScanner
}

/// Pure state transitions for `InviteScannerView`, testable without camera hardware.
struct InviteScannerState: Equatable, Sendable {
  private(set) var cameraPermission: AVAuthorizationStatus = .notDetermined
  private(set) var isScannerAvailable: Bool = false
  private(set) var hasStartupFailure: Bool = false
  private(set) var isTorchAvailable: Bool = false
  private(set) var isTorchOn: Bool = false
  private(set) var errorMessage: String?
  /// Incremented to restart scanning after an unrecognized QR code.
  private(set) var scanSession: Int = 0

  var mode: InviteScannerMode {
    if cameraPermission == .denied || cameraPermission == .restricted {
      return .permissionDenied
    }
    guard isActiveScanner else {
      return .unavailable
    }
    return .activeScanner
  }

  /// True only when camera access is authorized, the scanner is available,
  /// and no startup or restart failure has occurred.
  var isActiveScanner: Bool {
    cameraPermission == .authorized && isScannerAvailable && !hasStartupFailure
  }

  /// Torch may only be toggled while the authorized live scanner is active.
  var canToggleTorch: Bool {
    isActiveScanner && isTorchAvailable
  }

  mutating func refreshEnvironment(
    authorizationStatus: AVAuthorizationStatus,
    scannerAvailable: Bool,
    torchAvailable: Bool
  ) {
    let wasAuthorized = cameraPermission == .authorized
    cameraPermission = authorizationStatus
    isScannerAvailable = scannerAvailable
    isTorchAvailable = torchAvailable

    if !wasAuthorized, authorizationStatus == .authorized {
      hasStartupFailure = false
    }

    if !canToggleTorch {
      isTorchOn = false
    }
  }

  mutating func handleStartupFailure() {
    hasStartupFailure = true
    isTorchOn = false
  }

  mutating func setTorchOn(_ isOn: Bool) {
    isTorchOn = canToggleTorch && isOn
  }

  /// Attempts to toggle the hardware torch only when the authorized scanner is active.
  /// Returns the resulting torch state.
  @discardableResult
  mutating func toggleTorch(applyHardwareTorch: (Bool) -> Bool) -> Bool {
    guard canToggleTorch else {
      isTorchOn = false
      return false
    }
    let targetState = !isTorchOn
    let applied = applyHardwareTorch(targetState)
    isTorchOn = targetState && applied
    return isTorchOn
  }

  /// Validates a scanned QR payload. Returns the parsed handle or DID on success,
  /// or sets `errorMessage` and returns `nil` when rejected.
  mutating func handleScannedPayload(_ payload: String) -> String? {
    guard let handleOrDID = InviteURLHelper.parseProfilePayload(payload) else {
      errorMessage = String(
        localized: "This QR code doesn’t link to a Bluesky profile.",
        comment: "Alert message when a scanned QR code is not a valid Bluesky profile."
      )
      return nil
    }
    errorMessage = nil
    return handleOrDID
  }

  mutating func setErrorMessage(_ message: String) {
    errorMessage = message
  }

  /// Clears any active error alert and advances `scanSession` once so the scanner restarts.
  mutating func retryAfterError() {
    guard errorMessage != nil else { return }
    errorMessage = nil
    scanSession += 1
  }
}
