import Foundation

#if os(macOS)
  import AppKit
#endif

extension AppLockCoordinator {
  /// Registers a callback invoked on the main actor whenever `isEnabled` changes.
  @discardableResult
  func addEnabledStateObserver(_ observer: @escaping @MainActor (Bool) -> Void) -> UUID {
    let id = UUID()
    enabledStateObservers[id] = observer
    return id
  }

  func removeEnabledStateObserver(_ id: UUID) {
    enabledStateObservers.removeValue(forKey: id)
  }

  func notifyEnabledStateChanged() {
    let enabled = isEnabled
    for observer in enabledStateObservers.values {
      observer(enabled)
    }
  }

  /// Locks immediately when the display sleeps while App Lock is enabled.
  func handleScreenDidSleep() {
    guard isEnabled else { return }
    cancelInactivityRelockTimer()
    inactiveSince = nil
    isLocked = true
  }

  func scheduleInactivityRelockTimerIfNeeded() {
    guard isEnabled, !isLocked, inactivityRelockTask == nil else { return }
    let elapsed = inactiveSince.map { now().timeIntervalSince($0) } ?? 0
    if elapsed > Self.relockInterval || elapsed < 0 {
      isLocked = true
      return
    }
    let remaining = max(0, Self.relockInterval - elapsed)
    let sleeper = sleep
    inactivityRelockTask = Task { @MainActor [weak self] in
      do {
        try await sleeper(remaining)
      } catch {
        return
      }
      guard let self, !Task.isCancelled else { return }
      self.inactivityRelockTask = nil
      guard self.isEnabled, self.inactiveSince != nil else { return }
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
