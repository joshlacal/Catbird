//
//  AppLockCoordinator.swift
//  Catbird
//
//  Single owner of App Lock ("Require App Unlock"): the saved preference, whether the
//  app is currently locked, inactivity relock, and the one in-flight unlock prompt.
//  Every window root reads it, so no scene can show account content while locked.
//

import Foundation
import OSLog
import SwiftUI

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

@MainActor
@Observable
final class AppLockCoordinator {
  static let preferenceKey = "biometric_auth_enabled"

  /// The saved "Require App Unlock" preference.
  private(set) var isEnabled: Bool {
    didSet {
      if oldValue != isEnabled {
        notifyEnabledStateChanged()
      }
    }
  }
  /// The saved Auto-Lock inactivity timeout preference.
  private(set) var timeout: AppLockTimeout
  /// True while account content must stay hidden. Starts true when the preference is on,
  /// before anything asynchronous runs, so cold launch fails closed.
  var isLocked: Bool {
    didSet {
      if oldValue != isLocked {
        // A new lock starts clean: an error left over from an earlier prompt must not
        // stop the lock screen from prompting again.
        if isLocked {
          lastFailure = nil
          shouldAutoPromptUnlock = true
        }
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
  /// Whether `AppLockOverlay` should trigger an automatic system prompt on appear.
  /// False right after manual `lockNow()` so the device does not immediately re-unlock.
  private(set) var shouldAutoPromptUnlock = true
  /// Account content has been allowed on screen at least once in this process. Until it
  /// has, a locked window mounts nothing; afterwards a relock keeps windows mounted but
  /// concealed so unsaved work survives. Never goes back to false.
  private(set) var hasUnlockedThisProcess: Bool

  @ObservationIgnored private let preferenceStore: AppLockPreferenceStore
  @ObservationIgnored private let authenticator: any AppLockAuthenticating
  @ObservationIgnored let now: () -> Date
  @ObservationIgnored let sleep: @Sendable (TimeInterval) async throws -> Void
  @ObservationIgnored let isAppActive: @MainActor () -> Bool
  /// Whether the app is away right now (iOS: in the background; macOS: not active).
  @ObservationIgnored private let isAppAway: @MainActor () -> Bool
  /// macOS resigns active while the system's authentication dialog is up.
  @ObservationIgnored private let authPromptDeactivatesApp: Bool
  /// The app resigned active because of our own prompt; not yet counted as time away.
  @ObservationIgnored private var deactivatedByAuthPrompt = false
  @ObservationIgnored private var promptReturnTask: Task<Void, Never>?
  /// How long macOS may take to reactivate the app after a prompt closes.
  nonisolated static let promptReturnGrace: TimeInterval = 2
  @ObservationIgnored var inactiveSince: Date?
  @ObservationIgnored var pendingAutoPromptOnActivation = false
  @ObservationIgnored var isDisplayAsleep = false
  @ObservationIgnored private var unlockTask: Task<Bool, Never>?
  @ObservationIgnored nonisolated(unsafe) var inactivityRelockTask: Task<Void, Never>?
  @ObservationIgnored private var lifecycleObservers: [NSObjectProtocol] = []
  #if os(macOS)
    @ObservationIgnored nonisolated(unsafe) var workspaceObservers: [NSObjectProtocol] = []
  #endif
  @ObservationIgnored private var lockStateObservers: [UUID: @MainActor (Bool) -> Void] = [:]
  @ObservationIgnored var enabledStateObservers: [UUID: @MainActor (Bool) -> Void] = [:]
  private let logger = Logger(subsystem: "blue.catbird", category: "AppLock")

  init(
    preferenceStore: AppLockPreferenceStore = .shared,
    authenticator: any AppLockAuthenticating,
    now: @escaping () -> Date = Date.init,
    sleep: @escaping @Sendable (TimeInterval) async throws -> Void = {
      try await Task.sleep(for: .seconds($0))
    },
    isAppActive: @escaping @MainActor () -> Bool = AppLockCoordinator.defaultIsAppActive,
    isAppAway: @escaping @MainActor () -> Bool = AppLockCoordinator.defaultIsAppAway,
    authPromptDeactivatesApp: Bool = AppLockCoordinator.defaultAuthPromptDeactivatesApp,
    observeLifecycle: Bool = false,
    honorsSavedPreference: Bool = true
  ) {
    self.preferenceStore = preferenceStore
    self.authenticator = authenticator
    self.now = now
    self.sleep = sleep
    self.isAppActive = isAppActive
    self.isAppAway = isAppAway
    self.authPromptDeactivatesApp = authPromptDeactivatesApp
    // Synchronous read: the very first frame already knows whether to lock.
    let enabled = honorsSavedPreference && preferenceStore.isEnabled()
    self.isEnabled = enabled
    self.timeout = preferenceStore.timeout()
    self.isLocked = enabled
    self.hasUnlockedThisProcess = !enabled
    if observeLifecycle {
      startObservingLifecycle()
    }
  }

  deinit {
    inactivityRelockTask?.cancel()
    #if os(macOS)
      for observer in workspaceObservers {
        NSWorkspace.shared.notificationCenter.removeObserver(observer)
      }
    #endif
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
    guard isEnabled, isLocked else {
      cancelInactivityRelockTimer()
      return true
    }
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
    pendingAutoPromptOnActivation = false
    isAuthenticating = true
    lastFailure = nil
    defer { endAuthentication() }

    if await authenticator.deviceAuthAvailability() == .notConfigured {
      // Without a passcode no prompt can ever succeed, and the device itself is open.
      // Keep the preference so the lock re-engages once a passcode is set.
      logger.warning("App Lock cannot be enforced: device has no owner authentication")
      cancelInactivityRelockTimer()
      lastFailure = nil
      shouldAutoPromptUnlock = true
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
    cancelInactivityRelockTimer()
    lastFailure = nil
    shouldAutoPromptUnlock = true
    // An unlock while the app is away (a shortcut, say) starts a new time away.
    inactiveSince = !deactivatedByAuthPrompt && isAppAway() ? now() : nil
    isPrivacyShieldActive = false
    isLocked = false
    hasUnlockedThisProcess = true
    return true
  }

  private func endAuthentication() {
    isAuthenticating = false
    guard deactivatedByAuthPrompt else {
      if inactiveSince != nil, !isAppActive() {
        #if os(macOS)
          scheduleInactivityRelockTimerIfNeeded()
        #endif
      }
      return
    }
    if isAppActive() {
      deactivatedByAuthPrompt = false
      return
    }
    // macOS usually reactivates the app a moment after the dialog closes. If it doesn't,
    // the person left during the prompt and that counts as time away.
    let sleeper = sleep
    promptReturnTask?.cancel()
    promptReturnTask = Task { @MainActor [weak self] in
      do {
        try await sleeper(AppLockCoordinator.promptReturnGrace)
      } catch {
        return
      }
      guard let self, !Task.isCancelled, self.deactivatedByAuthPrompt else { return }
      self.deactivatedByAuthPrompt = false
      self.appDidBecomeInactive()
    }
  }

  // MARK: - Preference

  /// Turns App Lock on or off. Both directions require device-owner authentication, so
  /// someone holding an unlocked device cannot quietly remove the lock.
  @discardableResult
  func setEnabled(_ enabled: Bool) async -> Bool {
    guard enabled != isEnabled else { return true }
    guard !isAuthenticating else { return false }
    isAuthenticating = true
    defer { endAuthentication() }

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
    cancelInactivityRelockTimer()
    pendingAutoPromptOnActivation = false
    lastFailure = nil
    shouldAutoPromptUnlock = true
    isEnabled = enabled
    // The owner just authenticated, so the current session is unlocked either way.
    isPrivacyShieldActive = false
    isLocked = false
    hasUnlockedThisProcess = true
    inactiveSince = nil
    return true
  }

  /// Persists the selected Auto-Lock timeout in Keychain storage. A longer timeout weakens
  /// the lock, so while the lock is on it requires device-owner authentication first.
  /// A rejected prompt sets `lastFailure`; a failed save does not.
  @discardableResult
  func setTimeout(_ timeout: AppLockTimeout) async -> Bool {
    guard timeout != self.timeout else { return true }
    guard !isAuthenticating else { return false }
    lastFailure = nil
    if isEnabled, timeout.interval > self.timeout.interval {
      isAuthenticating = true
      defer { endAuthentication() }
      if await authenticator.deviceAuthAvailability() != .notConfigured {
        let outcome = await authenticator.authenticate(
          reason: String(localized: "Change how soon Catbird locks"))
        guard outcome == .success else {
          lastFailure = outcome
          logger.info("App Lock timeout change rejected: authentication did not succeed")
          return false
        }
      }
    }
    guard preferenceStore.setTimeout(timeout) else {
      logger.error("App Lock timeout preference could not be saved to Keychain")
      return false
    }
    self.timeout = timeout
    return true
  }

  // MARK: - Privacy Shield & Inactivity

  /// Immediately locks all open windows when App Lock is enabled.
  func lockNow() {
    guard isEnabled else { return }
    cancelInactivityRelockTimer()
    pendingAutoPromptOnActivation = false
    inactiveSince = nil
    isPrivacyShieldActive = false
    isLocked = true
    lastFailure = nil
    shouldAutoPromptUnlock = false
  }

  /// Whether account data may be used right now, for callers that run without the app
  /// coming to the foreground (App Intents). Locks first if the timeout has passed while
  /// the app was away, which `appWillBecomeActive` would otherwise only notice on return.
  func isUnlockedNow() -> Bool {
    if isEnabled, let inactiveSince, hasTimedOut(since: inactiveSince) {
      isLocked = true
    }
    return !isLocked
  }

  private func hasTimedOut(since start: Date) -> Bool {
    if timeout == .immediately { return true }
    let elapsed = now().timeIntervalSince(start)
    // A clock moved backwards cannot prove the user was away briefly: lock.
    return elapsed > timeout.interval || elapsed < 0
  }

  /// iOS: app is about to resign active (App Switcher, screen lock, Control Center).
  /// Covers the window immediately before iOS captures a snapshot without prompting
  /// LocalAuthentication.
  func appWillResignActive() {
    guard isEnabled, !isAuthenticating else { return }
    isPrivacyShieldActive = true
  }

  /// App became active again. Clears the resign-active privacy shield on iOS, and on macOS
  /// runs any auto-prompt that was deferred while the app was inactive or the display slept.
  func appDidBecomeActive() {
    isPrivacyShieldActive = false
    #if os(macOS)
      promptPendingUnlockOnActivationIfNeeded()
    #endif
  }

  /// iOS: entered background. macOS: app resigned active.
  func appDidBecomeInactive() {
    if authPromptDeactivatesApp, isAuthenticating {
      deactivatedByAuthPrompt = true
      return
    }
    if inactiveSince == nil {
      inactiveSince = now()
    }
    #if os(macOS)
      scheduleInactivityRelockTimerIfNeeded()
    #endif
  }

  /// iOS: about to enter foreground. macOS: about to become active. Locks synchronously,
  /// before any window redraws, when the app was away longer than `timeout`.
  func appWillBecomeActive() {
    cancelInactivityRelockTimer()
    deactivatedByAuthPrompt = false
    promptReturnTask?.cancel()
    defer { inactiveSince = nil }
    guard isEnabled, let inactiveSince, hasTimedOut(since: inactiveSince) else { return }
    isLocked = true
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
      lifecycleObservers.append(
        center.addObserver(
          forName: NSApplication.didBecomeActiveNotification,
          object: nil,
          queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.appDidBecomeActive() }
        }
      )
      let inactive = NSApplication.didResignActiveNotification
      let active = NSApplication.willBecomeActiveNotification
      registerMacOSWorkspaceObservers()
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
