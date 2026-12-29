import AVFoundation
import Foundation
import Testing

@testable import Catbird

private struct MockScannerError: Error {}

@MainActor
struct InviteScannerTests {
  @Test("Scanner refreshes from denied to authorized and gates torch on active scanner")
  func scannerDeniedToAuthorizedAndTorchGating() {
    var state = InviteScannerState()
    var hardwareTorchCalls: [Bool] = []

    state.refreshEnvironment(
      authorizationStatus: .denied,
      scannerAvailable: false,
      torchAvailable: true
    )
    #expect(state.mode == .permissionDenied)
    #expect(state.canToggleTorch == false)
    let deniedToggleResult = state.toggleTorch { enabled in
      hardwareTorchCalls.append(enabled)
      return true
    }
    #expect(deniedToggleResult == false)
    #expect(hardwareTorchCalls.isEmpty)

    state.refreshEnvironment(
      authorizationStatus: .authorized,
      scannerAvailable: true,
      torchAvailable: true
    )
    #expect(state.mode == .activeScanner)
    #expect(state.canToggleTorch == true)
    let activeToggleResult = state.toggleTorch { enabled in
      hardwareTorchCalls.append(enabled)
      return true
    }
    #expect(activeToggleResult == true)
    #expect(hardwareTorchCalls == [true])
    #expect(state.isTorchOn == true)

    state.refreshEnvironment(
      authorizationStatus: .denied,
      scannerAvailable: false,
      torchAvailable: true
    )
    #expect(state.mode == .permissionDenied)
    #expect(state.canToggleTorch == false)
    #expect(state.isTorchOn == false)
  }

  @Test("Scanner startup failure switches to fallback and blocks torch")
  func scannerStartupFailureSwitchesToFallback() {
    var state = InviteScannerState()
    state.refreshEnvironment(
      authorizationStatus: .authorized,
      scannerAvailable: true,
      torchAvailable: true
    )
    state.setTorchOn(true)
    #expect(state.mode == .activeScanner)
    #expect(state.isTorchOn == true)

    #if os(iOS) && canImport(VisionKit)
      var failureCount = 0
      let coordinator = DataScannerRepresentable.Coordinator(
        session: state.scanSession,
        onScanned: { _ in },
        onStartupFailure: { _ in
          failureCount += 1
          state.handleStartupFailure()
        }
      )
      let started = coordinator.startSession(
        { throw MockScannerError() },
        dispatchFailure: { $0() }
      )
      #expect(started == false)
      #expect(failureCount == 1)
    #else
      state.handleStartupFailure()
    #endif

    #expect(state.mode == .unavailable)
    #expect(state.isActiveScanner == false)
    #expect(state.isTorchOn == false)
    #expect(state.canToggleTorch == false)

    var torchAttempted = false
    let failedToggleResult = state.toggleTorch { _ in
      torchAttempted = true
      return true
    }
    #expect(failedToggleResult == false)
    #expect(torchAttempted == false)
  }

  @Test("Rejected QR code surfaces error and retry restarts scan session")
  func scannerRetryAfterRejectedQRCode() {
    var state = InviteScannerState()
    state.refreshEnvironment(
      authorizationStatus: .authorized,
      scannerAvailable: true,
      torchAvailable: false
    )

    let rejected = state.handleScannedPayload("https://example.com/not-bluesky")
    #expect(rejected == nil)
    #expect(state.errorMessage != nil)
    #expect(state.scanSession == 0)

    state.retryAfterError()
    state.retryAfterError()
    #expect(state.errorMessage == nil)
    #expect(state.scanSession == 1)

    #if os(iOS) && canImport(VisionKit)
      var startCalls = 0
      let coordinator = DataScannerRepresentable.Coordinator(session: 0, onScanned: { _ in })
      coordinator.hasFoundCode = true

      let unchanged = coordinator.restartIfNeeded(
        session: 0,
        start: { startCalls += 1 },
        dispatchFailure: { $0() }
      )
      #expect(unchanged == false)
      #expect(startCalls == 0)
      #expect(coordinator.hasFoundCode == true)

      let restarted = coordinator.restartIfNeeded(
        session: state.scanSession,
        start: { startCalls += 1 },
        dispatchFailure: { $0() }
      )
      #expect(restarted == true)
      #expect(startCalls == 1)
      #expect(coordinator.hasFoundCode == false)
      #expect(coordinator.lastSession == 1)
    #endif

    let valid = state.handleScannedPayload("https://bsky.app/profile/alice.bsky.social")
    #expect(valid == "alice.bsky.social")
    #expect(state.errorMessage == nil)
  }

  @Test("Scanner restart failure after retry switches to fallback")
  func scannerRestartFailureSwitchesToFallback() {
    var state = InviteScannerState()
    state.refreshEnvironment(
      authorizationStatus: .authorized,
      scannerAvailable: true,
      torchAvailable: true
    )
    _ = state.handleScannedPayload("not-a-profile")
    state.retryAfterError()
    #expect(state.scanSession == 1)

    #if os(iOS) && canImport(VisionKit)
      var restartFailures = 0
      let coordinator = DataScannerRepresentable.Coordinator(
        session: 0,
        onScanned: { _ in },
        onStartupFailure: { _ in
          restartFailures += 1
          state.handleStartupFailure()
        }
      )
      let restarted = coordinator.restartIfNeeded(
        session: state.scanSession,
        start: { throw MockScannerError() },
        dispatchFailure: { $0() }
      )
      #expect(restarted == false)
      #expect(restartFailures == 1)
    #else
      state.handleStartupFailure()
    #endif

    #expect(state.mode == .unavailable)
    #expect(state.canToggleTorch == false)
  }
}
