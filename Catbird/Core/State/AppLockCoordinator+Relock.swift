import Foundation

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension AppLockCoordinator {
  func endAuthentication() {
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

  /// How long macOS may take to reactivate the app after a prompt closes.
  nonisolated static let promptReturnGrace: TimeInterval = 2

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

  func notifyLockStateChanged() {
    let locked = isLocked
    for observer in lockStateObservers.values {
      observer(locked)
    }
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

  func hasTimedOut(since start: Date) -> Bool {
    if timeout == .immediately { return true }
    let elapsed = now().timeIntervalSince(start)
    // A clock moved backwards cannot prove the user was away briefly: lock.
    return elapsed > timeout.interval || elapsed < 0
  }

  func startObservingLifecycle() {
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
      lifecycleObservers.append(
        center.addObserver(forName: inactive, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.appDidBecomeInactive() }
        })
      lifecycleObservers.append(
        center.addObserver(forName: active, object: nil, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.appWillBecomeActive() }
        })
    #endif
  }

  /// Registers a callback invoked on the main actor whenever `isEnabled` changes.
  @discardableResult
  func addEnabledStateObserver(_ observer: @escaping @MainActor (Bool) -> Void) -> UUID {
    let id = UUID()
    enabledStateObservers[id] = observer
    return id
  }

  // periphery:ignore - AppLockSurfaceExportTests removes its observer with this.
  func removeEnabledStateObserver(_ id: UUID) {
    enabledStateObservers.removeValue(forKey: id)
  }

  func notifyEnabledStateChanged() {
    let enabled = isEnabled
    for observer in enabledStateObservers.values {
      observer(enabled)
    }
  }

  nonisolated static var defaultAllowsShorterRelock: Bool {
    #if os(macOS)
      return false
    #else
      return true
    #endif
  }

  nonisolated static var defaultAuthPromptDeactivatesApp: Bool {
    #if os(macOS)
      return true
    #else
      return false
    #endif
  }

  static func defaultIsAppAway() -> Bool {
    #if os(macOS)
      return !NSApplication.shared.isActive
    #else
      return UIApplication.shared.applicationState == .background
    #endif
  }

  static func defaultIsAppActive() -> Bool {
    #if os(macOS)
      return NSApplication.shared.isActive
    #else
      return true
    #endif
  }

  /// Auto-prompts for unlock only when the app is active and the display is awake.
  /// When called while inactive or asleep (e.g. macOS background relock or screen sleep),
  /// defers prompting until the app next becomes active so the system dialog never appears
  /// over another app or as the display sleeps.
  @discardableResult
  func autoPromptUnlockIfActive(
    reason: String = String(localized: "Unlock Catbird")
  ) async -> Bool {
    guard isEnabled, isLocked else {
      pendingAutoPromptOnActivation = false
      cancelInactivityRelockTimer()
      return true
    }
    guard !isDisplayAsleep, isAppActive() else {
      pendingAutoPromptOnActivation = true
      return false
    }
    pendingAutoPromptOnActivation = false
    return await unlock(reason: reason)
  }

  // periphery:ignore - only macOS calls this; dormant under the 5-minute fallback (#931).
  func promptPendingUnlockOnActivationIfNeeded() {
    guard pendingAutoPromptOnActivation, isEnabled, isLocked, !isDisplayAsleep else { return }
    pendingAutoPromptOnActivation = false
    Task { @MainActor [weak self] in
      _ = await self?.unlock()
    }
  }

  // periphery:ignore - only macOS calls this; dormant under the 5-minute fallback (#931).
  /// Locks immediately when the display sleeps while App Lock is enabled, deferring
  /// authentication until the display wakes and the app is active.
  func handleScreenDidSleep() {
    isDisplayAsleep = true
    guard isEnabled, allowsShorterRelock else { return }
    cancelInactivityRelockTimer()
    inactiveSince = nil
    pendingAutoPromptOnActivation = true
    isLocked = true
  }

  // periphery:ignore - only macOS calls this; dormant under the 5-minute fallback (#931).
  /// Clears display-sleep state and triggers any deferred unlock prompt if the app is active.
  func handleScreenDidWake() {
    isDisplayAsleep = false
    if isAppActive() {
      promptPendingUnlockOnActivationIfNeeded()
    }
  }

  // periphery:ignore - only macOS calls this; dormant under the 5-minute fallback (#931).
  func scheduleInactivityRelockTimerIfNeeded() {
    guard allowsShorterRelock, isEnabled, !isLocked, inactivityRelockTask == nil else { return }
    let elapsed = inactiveSince.map { now().timeIntervalSince($0) } ?? 0
    if timeout == .immediately || elapsed > timeout.interval || elapsed < 0 {
      if !isAppActive() || isDisplayAsleep {
        pendingAutoPromptOnActivation = true
      }
      isLocked = true
      return
    }
    let remaining = max(0, timeout.interval - elapsed)
    let sleeper = sleep
    inactivityRelockTask = Task { @MainActor [weak self] in
      do {
        try await sleeper(remaining)
      } catch {
        return
      }
      guard let self, !Task.isCancelled else { return }
      self.inactivityRelockTask = nil
      // Never lock underneath a system prompt; `endAuthentication` starts the timer again.
      guard self.isEnabled, self.inactiveSince != nil, !self.isAuthenticating else { return }
      if !self.isAppActive() || self.isDisplayAsleep {
        self.pendingAutoPromptOnActivation = true
      }
      self.isLocked = true
    }
  }

  func cancelInactivityRelockTimer() {
    inactivityRelockTask?.cancel()
    inactivityRelockTask = nil
  }

  #if os(macOS)
    func registerMacOSWorkspaceObservers() {
      workspaceObservers.append(
        NSWorkspace.shared.notificationCenter.addObserver(
          forName: NSWorkspace.screensDidSleepNotification,
          object: nil,
          queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.handleScreenDidSleep() }
        }
      )
      workspaceObservers.append(
        NSWorkspace.shared.notificationCenter.addObserver(
          forName: NSWorkspace.screensDidWakeNotification,
          object: nil,
          queue: .main
        ) { [weak self] _ in
          MainActor.assumeIsolated { self?.handleScreenDidWake() }
        }
      )
    }
  #endif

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

  // periphery:ignore - only macOS and the lock tests call this; the scan builds for iOS.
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
