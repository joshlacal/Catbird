//
//  AppLockCoordinator.swift
//  Catbird
//
//  Single owner of App Lock ("Require App Unlock"): the saved preference, whether the
//  app is currently locked, inactivity relock, and the one in-flight unlock prompt.
//  Every window root reads it, so no scene can show account content while locked.
//

import Foundation
import LocalAuthentication
import OSLog
import SwiftUI

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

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

@MainActor
@Observable
final class AppLockCoordinator {
  static let preferenceKey = "biometric_auth_enabled"
  /// Time away after which the app locks again on return.
  static let relockInterval: TimeInterval = 300

  /// The saved "Require App Unlock" preference.
  private(set) var isEnabled: Bool
  /// True while account content must stay hidden. Starts true when the preference is on,
  /// before anything asynchronous runs, so cold launch fails closed.
  private(set) var isLocked: Bool {
    didSet {
      if oldValue != isLocked {
        notifyLockStateChanged()
      }
    }
  }
  /// True while the app has resigned active on iOS and must cover its window before
  /// iOS captures an App Switcher snapshot, without triggering biometric prompts.
  private(set) var isPrivacyShieldActive = false
  /// An unlock or preference-change prompt is on screen.
  private(set) var isAuthenticating = false
  /// Outcome of the last failed attempt, for user-facing messaging.
  private(set) var lastFailure: AppLockAuthOutcome?
  /// Account content has been allowed on screen at least once in this process. Until it
  /// has, a locked window mounts nothing; afterwards a relock keeps windows mounted but
  /// concealed so unsaved work survives. Never goes back to false.
  private(set) var hasUnlockedThisProcess: Bool

  @ObservationIgnored private let preferenceStore: AppLockPreferenceStore
  @ObservationIgnored private let authenticator: any AppLockAuthenticating
  @ObservationIgnored private let now: () -> Date
  @ObservationIgnored private var inactiveSince: Date?
  @ObservationIgnored private var unlockTask: Task<Bool, Never>?
  @ObservationIgnored private var lifecycleObservers: [NSObjectProtocol] = []
  @ObservationIgnored private var lockStateObservers: [UUID: @MainActor (Bool) -> Void] = [:]
  private let logger = Logger(subsystem: "blue.catbird", category: "AppLock")

  init(
    preferenceStore: AppLockPreferenceStore = .shared,
    authenticator: any AppLockAuthenticating,
    now: @escaping () -> Date = Date.init,
    observeLifecycle: Bool = false,
    honorsSavedPreference: Bool = true
  ) {
    self.preferenceStore = preferenceStore
    self.authenticator = authenticator
    self.now = now
    // Synchronous read: the very first frame already knows whether to lock.
    let enabled = honorsSavedPreference && preferenceStore.isEnabled()
    self.isEnabled = enabled
    self.isLocked = enabled
    self.hasUnlockedThisProcess = !enabled
    if observeLifecycle {
      startObservingLifecycle()
    }
  }

  /// Registers a callback invoked on the main actor whenever `isLocked` changes.
  @discardableResult
  func addLockStateObserver(_ observer: @escaping @MainActor (Bool) -> Void) -> UUID {
    let id = UUID()
    lockStateObservers[id] = observer
    return id
  }

  func removeLockStateObserver(_ id: UUID) {
    lockStateObservers.removeValue(forKey: id)
  }

  private func notifyLockStateChanged() {
    let locked = isLocked
    for observer in lockStateObservers.values {
      observer(locked)
    }
  }

  // MARK: - Unlock

  /// Prompts for device-owner authentication and unlocks on success. Concurrent callers
  /// (one per open window) share a single prompt. Failure or cancel leaves the app locked.
  @discardableResult
  func unlock(reason: String = String(localized: "Unlock Catbird")) async -> Bool {
    guard isEnabled, isLocked else { return true }
    if let unlockTask {
      return await unlockTask.value
    }
    // The task clears its own slot as its last main-actor step. No awaiting caller touches
    // `unlockTask`, so a late waiter can never clear a newer prompt, and a finished prompt
    // is never handed to a caller that arrives after a relock.
    let task = Task { @MainActor [weak self] () -> Bool in
      guard let self else { return false }
      let result = await self.performUnlock(reason: reason)
      self.unlockTask = nil
      return result
    }
    unlockTask = task
    return await task.value
  }

  private func performUnlock(reason: String) async -> Bool {
    isAuthenticating = true
    defer { isAuthenticating = false }

    if await authenticator.deviceAuthAvailability() == .notConfigured {
      // Without a passcode no prompt can ever succeed, and the device itself is open.
      // Keep the preference so the lock re-engages once a passcode is set.
      logger.warning("App Lock cannot be enforced: device has no owner authentication")
      lastFailure = nil
      isPrivacyShieldActive = false
      isLocked = false
      hasUnlockedThisProcess = true
      return true
    }

    let outcome = await authenticator.authenticate(reason: reason)
    guard outcome == .success else {
      lastFailure = outcome
      logger.info("App unlock did not succeed; staying locked")
      return false
    }
    lastFailure = nil
    inactiveSince = nil
    isPrivacyShieldActive = false
    isLocked = false
    hasUnlockedThisProcess = true
    return true
  }

  // MARK: - Preference

  /// Turns App Lock on or off. Both directions require device-owner authentication, so
  /// someone holding an unlocked device cannot quietly remove the lock.
  @discardableResult
  func setEnabled(_ enabled: Bool) async -> Bool {
    guard enabled != isEnabled else { return true }
    guard !isAuthenticating else { return false }
    isAuthenticating = true
    defer { isAuthenticating = false }

    let reason = enabled
      ? String(localized: "Turn on App Lock for Catbird")
      : String(localized: "Turn off App Lock for Catbird")
    // With no passcode at all, no prompt can succeed and unlock already lets anyone in
    // (see performUnlock). Turning the lock off then removes nothing, so it must not
    // strand the user with a setting they cannot change. Turning it on still needs a
    // successful prompt, which fails with `.notConfigured` until a passcode is set.
    let outcome: AppLockAuthOutcome
    if !enabled, await authenticator.deviceAuthAvailability() == .notConfigured {
      logger.warning("Turning App Lock off without a prompt: device has no owner authentication")
      outcome = .success
    } else {
      outcome = await authenticator.authenticate(reason: reason)
    }
    guard outcome == .success else {
      lastFailure = outcome
      logger.info("App Lock preference change rejected: authentication did not succeed")
      return false
    }
    guard preferenceStore.setEnabled(enabled) else {
      lastFailure = .failed
      logger.error("App Lock preference could not be saved to Keychain")
      return false
    }
    lastFailure = nil
    isEnabled = enabled
    // The owner just authenticated, so the current session is unlocked either way.
    isPrivacyShieldActive = false
    isLocked = false
    hasUnlockedThisProcess = true
    inactiveSince = nil
    return true
  }

  // MARK: - Privacy Shield & Inactivity

  /// iOS: app is about to resign active (App Switcher, screen lock, Control Center).
  /// Covers the window immediately before iOS captures a snapshot without prompting
  /// LocalAuthentication.
  func appWillResignActive() {
    guard isEnabled, !isAuthenticating else { return }
    isPrivacyShieldActive = true
  }

  /// iOS: app became active again. Clears the resign-active privacy shield; if the
  /// inactivity interval elapsed, `isLocked` is already true and `AppLockOverlay` stays up.
  func appDidBecomeActive() {
    isPrivacyShieldActive = false
  }

  /// iOS: entered background. macOS: app resigned active.
  func appDidBecomeInactive() {
    if inactiveSince == nil {
      inactiveSince = now()
    }
  }

  /// iOS: about to enter foreground. macOS: about to become active. Locks synchronously,
  /// before any window redraws, when the app was away longer than `relockInterval`.
  func appWillBecomeActive() {
    defer { inactiveSince = nil }
    guard isEnabled, let inactiveSince else { return }
    let elapsed = now().timeIntervalSince(inactiveSince)
    // A clock moved backwards cannot prove the user was away briefly: lock.
    if elapsed > Self.relockInterval || elapsed < 0 {
      isLocked = true
    }
  }

  private func startObservingLifecycle() {
    let center = NotificationCenter.default
    #if os(iOS)
      lifecycleObservers.append(
        center.addObserver(
          forName: UIApplication.willResignActiveNotification,
          object: nil,
          queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.appWillResignActive() }
        }
      )
      lifecycleObservers.append(
        center.addObserver(
          forName: UIApplication.didBecomeActiveNotification,
          object: nil,
          queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.appDidBecomeActive() }
        }
      )
      let inactive = UIApplication.didEnterBackgroundNotification
      let active = UIApplication.willEnterForegroundNotification
    #elseif os(macOS)
      let inactive = NSApplication.didResignActiveNotification
      let active = NSApplication.willBecomeActiveNotification
    #endif
    #if os(iOS) || os(macOS)
    lifecycleObservers.append(center.addObserver(forName: inactive, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.appDidBecomeInactive() }
    })
    lifecycleObservers.append(center.addObserver(forName: active, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.appWillBecomeActive() }
    })
    #endif
  }
}

extension AppLockCoordinator {
  /// The app-wide coordinator: real LocalAuthentication, standard defaults, and the
  /// platform background/foreground observers.
  static func makeForApp() -> AppLockCoordinator {
    var honorsSavedPreference = true
    #if DEBUG && os(macOS)
    // Runtime UI fixtures drive the Mac app unattended; they never show the lock.
    honorsSavedPreference = !CatbirdGatewayConfiguration.current.isRuntimeFixture
    #endif
    return AppLockCoordinator(
      authenticator: LocalAuthenticationAppLockAuthenticator(),
      observeLifecycle: true,
      honorsSavedPreference: honorsSavedPreference
    )
  }

  /// Whether this scene must withhold its content. Sign-in and onboarding stay reachable.
  func shouldWithholdContent(for lifecycle: AppLifecycle) -> Bool {
    guard isEnabled, isLocked else { return false }
    if case .unauthenticated = lifecycle { return false }
    return true
  }

  /// Whether this scene must display the non-interactive privacy cover (e.g. while
  /// resigning active on iOS before snapshot capture) without prompting biometrics.
  func shouldShowPrivacyShield(for lifecycle: AppLifecycle) -> Bool {
    guard isEnabled, isPrivacyShieldActive, !isLocked else { return false }
    if case .unauthenticated = lifecycle { return false }
    return true
  }

  /// Whether account content must be concealed (either locked or behind the privacy shield).
  func shouldConcealContent(for lifecycle: AppLifecycle) -> Bool {
    shouldWithholdContent(for: lifecycle) || shouldShowPrivacyShield(for: lifecycle)
  }

  /// How a window root shows its content right now.
  /// - `windowHasModalPresentation`: the window currently shows a sheet, popover, alert or
  ///   similar. Those draw above the lock screen, so such a window drops its content (which
  ///   dismisses them) instead of concealing it.
  func contentPresentation(
    for lifecycle: AppLifecycle,
    windowHasModalPresentation: Bool
  ) -> AppLockContentPresentation {
    guard shouldWithholdContent(for: lifecycle) else { return .visible }
    return hasUnlockedThisProcess && !windowHasModalPresentation ? .concealed : .withheld
  }

  /// Whether Settings shows the "Require App Unlock" toggle. Always while the lock is on,
  /// so it can be turned off even after Face ID or Touch ID is removed from the device.
  func showsPreferenceToggle(deviceHasBiometrics: Bool) -> Bool {
    isEnabled || deviceHasBiometrics
  }
}

/// What a window root renders while App Lock is (or is not) engaged.
enum AppLockContentPresentation: Equatable, Sendable {
  /// Not locked: content on screen and interactive.
  case visible
  /// Locked after content was already shown this process: content stays mounted, so unsaved
  /// work survives, but is invisible, inert and hidden from accessibility under the lock screen.
  case concealed
  /// Locked and content must not exist at all: cold launch before the first unlock, or a
  /// window whose modal presentation would draw above the lock screen.
  case withheld
}
