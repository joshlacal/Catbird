import Foundation
import Security
import Testing

@testable import Catbird

#if os(iOS)
  import UIKit
#endif

final class FakeAppLockKeychain: AppLockKeychainStoring, @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String: Data] = [:]
  private(set) var lastAccessibility: String?
  private(set) var lastAccessGroup: String?
  var readError: Error?
  var writeError: Error?

  private func key(service: String, account: String, accessGroup: String?) -> String {
    "\(accessGroup ?? "")|\(service)|\(account)"
  }

  func read(service: String, account: String, accessGroup: String?) throws -> Data? {
    lock.lock()
    defer { lock.unlock() }
    if let readError { throw readError }
    return storage[key(service: service, account: account, accessGroup: accessGroup)]
  }

  func write(
    service: String,
    account: String,
    accessGroup: String?,
    data: Data,
    accessibility: String
  ) throws {
    lock.lock()
    defer { lock.unlock() }
    if let writeError { throw writeError }
    lastAccessibility = accessibility
    lastAccessGroup = accessGroup
    storage[key(service: service, account: account, accessGroup: accessGroup)] = data
  }

  func delete(service: String, account: String, accessGroup: String?) throws {
    lock.lock()
    defer { lock.unlock() }
    storage.removeValue(forKey: key(service: service, account: account, accessGroup: accessGroup))
  }
}

@MainActor
final class FakeAppLockAuthenticator: AppLockAuthenticating {
  var outcomes: [AppLockAuthOutcome]
  var availability: AppLockDeviceAuthAvailability = .available
  var holdsPrompt = false
  private(set) var promptCount = 0
  private(set) var reasons: [String] = []
  private var pending: [CheckedContinuation<AppLockAuthOutcome, Never>] = []

  init(outcomes: [AppLockAuthOutcome] = []) {
    self.outcomes = outcomes
  }

  func deviceAuthAvailability() async -> AppLockDeviceAuthAvailability { availability }

  func authenticate(reason: String) async -> AppLockAuthOutcome {
    promptCount += 1
    reasons.append(reason)
    if holdsPrompt {
      return await withCheckedContinuation { pending.append($0) }
    }
    return outcomes.isEmpty ? .failed : outcomes.removeFirst()
  }

  func finishHeldPrompts(with outcome: AppLockAuthOutcome) {
    let continuations = pending
    pending.removeAll()
    continuations.forEach { $0.resume(returning: outcome) }
  }
}

final class AppLockTestClock {
  var current = Date(timeIntervalSince1970: 1_000_000)
  func advance(_ seconds: TimeInterval) { current = current.addingTimeInterval(seconds) }
}

@MainActor
@Suite("App Lock coordinator")
final class AppLockCoordinatorTests {
  nonisolated(unsafe) private var suiteNames: [String] = []

  deinit {
    // Each test gets its own defaults domain; remove it so no plist is left behind.
    for name in suiteNames {
      UserDefaults().removePersistentDomain(forName: name)
    }
  }

  private func makeStore(
    enabled: Bool?,
    keychain: FakeAppLockKeychain = FakeAppLockKeychain()
  ) -> (AppLockPreferenceStore, UserDefaults, FakeAppLockKeychain) {
    let suite = "AppLockCoordinatorTests.\(UUID().uuidString)"
    suiteNames.append(suite)
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    let store = AppLockPreferenceStore(
      keychain: keychain,
      accessGroup: "test.blue.catbird.shared",
      legacyDefaults: defaults
    )
    if let enabled {
      store.setEnabled(enabled)
    }
    return (store, defaults, keychain)
  }

  private func makeCoordinator(
    enabled: Bool?,
    authenticator: FakeAppLockAuthenticator,
    clock: AppLockTestClock = AppLockTestClock()
  ) -> (AppLockCoordinator, AppLockPreferenceStore) {
    let (store, _, _) = makeStore(enabled: enabled)
    let coordinator = AppLockCoordinator(
      preferenceStore: store,
      authenticator: authenticator,
      now: { clock.current }
    )
    return (coordinator, store)
  }

  // MARK: - Startup

  @Test("Starts locked when the saved preference is on, before any async work")
  func startsLockedWhenPreferenceOn() {
    let auth = FakeAppLockAuthenticator()
    let (lock, _) = makeCoordinator(enabled: true, authenticator: auth)
    #expect(lock.isEnabled)
    #expect(lock.isLocked)
    #expect(lock.shouldWithholdContent(for: .launching))
    #expect(auth.promptCount == 0)
  }

  @Test("Starts unlocked when the preference is off or missing")
  func startsUnlockedWhenPreferenceOff() {
    let (off, _) = makeCoordinator(enabled: false, authenticator: FakeAppLockAuthenticator())
    let (missing, _) = makeCoordinator(enabled: nil, authenticator: FakeAppLockAuthenticator())
    #expect(!off.isLocked && !off.shouldWithholdContent(for: .launching))
    #expect(!missing.isLocked && !missing.shouldWithholdContent(for: .launching))
  }

  @Test("Sign-in stays reachable while locked")
  func signInNotGated() {
    let (lock, _) = makeCoordinator(enabled: true, authenticator: FakeAppLockAuthenticator())
    #expect(!lock.shouldWithholdContent(for: .unauthenticated))
  }

  // MARK: - Unlock

  @Test("Successful authentication unlocks")
  func unlockSucceeds() async {
    let auth = FakeAppLockAuthenticator(outcomes: [.success])
    let (lock, _) = makeCoordinator(enabled: true, authenticator: auth)
    #expect(await lock.unlock())
    #expect(!lock.isLocked)
    #expect(!lock.shouldWithholdContent(for: .launching))
  }

  @Test(
    "Failed, cancelled or errored authentication stays locked",
    arguments: [
      AppLockAuthOutcome.failed, .cancelled
    ])
  func unlockFailureStaysLocked(outcome: AppLockAuthOutcome) async {
    let auth = FakeAppLockAuthenticator(outcomes: [outcome])
    let (lock, _) = makeCoordinator(enabled: true, authenticator: auth)
    #expect(await lock.unlock() == false)
    #expect(lock.isLocked)
    #expect(lock.lastFailure == outcome)
    #expect(lock.shouldWithholdContent(for: .launching))
  }

  @Test("Concurrent unlock requests from several windows share one prompt")
  func unlockIsCoalesced() async {
    let auth = FakeAppLockAuthenticator()
    auth.holdsPrompt = true
    let (lock, _) = makeCoordinator(enabled: true, authenticator: auth)

    async let first = lock.unlock()
    async let second = lock.unlock()
    async let third = lock.unlock()
    while auth.promptCount == 0 { await Task.yield() }
    for _ in 0..<20 { await Task.yield() }
    #expect(auth.promptCount == 1)
    #expect(lock.isAuthenticating)

    auth.finishHeldPrompts(with: .success)
    let results = await [first, second, third]
    #expect(results == [true, true, true])
    #expect(auth.promptCount == 1)
    #expect(!lock.isLocked)
    #expect(!lock.isAuthenticating)
  }

  @Test("A device with no passcode cannot enforce the lock and does not trap the user")
  func noPasscodeReleasesLock() async {
    let auth = FakeAppLockAuthenticator()
    auth.availability = .notConfigured
    let (lock, _) = makeCoordinator(enabled: true, authenticator: auth)
    #expect(await lock.unlock())
    #expect(!lock.isLocked)
    #expect(lock.isEnabled, "Preference is kept so the lock returns once a passcode is set")
    #expect(auth.promptCount == 0)
  }

  // MARK: - Preference

  @Test("Disabling requires successful device-owner authentication")
  func disableRequiresAuth() async {
    let auth = FakeAppLockAuthenticator(outcomes: [.success])
    let (lock, store) = makeCoordinator(enabled: true, authenticator: auth)
    #expect(await lock.setEnabled(false))
    #expect(!lock.isEnabled)
    #expect(!lock.isLocked)
    #expect(store.isEnabled() == false)
    #expect(auth.promptCount == 1)
  }

  @Test(
    "Disabling is rejected when authentication fails or is cancelled",
    arguments: [
      AppLockAuthOutcome.failed, .cancelled, .notConfigured
    ])
  func disableRejectedWithoutAuth(outcome: AppLockAuthOutcome) async {
    let auth = FakeAppLockAuthenticator(outcomes: [outcome])
    let (lock, store) = makeCoordinator(enabled: true, authenticator: auth)
    #expect(await lock.setEnabled(false) == false)
    #expect(lock.isEnabled)
    #expect(store.isEnabled())
    #expect(lock.lastFailure == outcome)
  }

  @Test("Enabling also requires authentication and persists the preference")
  func enableRequiresAuth() async {
    let auth = FakeAppLockAuthenticator(outcomes: [.cancelled, .success])
    let (lock, store) = makeCoordinator(enabled: false, authenticator: auth)
    #expect(await lock.setEnabled(true) == false)
    #expect(!lock.isEnabled)
    #expect(await lock.setEnabled(true))
    #expect(lock.isEnabled)
    #expect(!lock.isLocked, "The owner just authenticated")
    #expect(store.isEnabled())
  }

  // MARK: - Inactivity

  @Test("Relocks after more than the inactivity interval away")
  func relocksAfterInactivity() async {
    let clock = AppLockTestClock()
    let auth = FakeAppLockAuthenticator(outcomes: [.success])
    let (lock, _) = makeCoordinator(enabled: true, authenticator: auth, clock: clock)
    await lock.unlock()
    #expect(!lock.isLocked)

    lock.appDidBecomeInactive()
    clock.advance(lock.timeout.interval + 1)
    lock.appWillBecomeActive()
    #expect(lock.isLocked)
  }

  @Test("Stays unlocked after a short absence")
  func shortAbsenceKeepsUnlocked() async {
    let clock = AppLockTestClock()
    let auth = FakeAppLockAuthenticator(outcomes: [.success])
    let (lock, _) = makeCoordinator(enabled: true, authenticator: auth, clock: clock)
    await lock.unlock()

    lock.appDidBecomeInactive()
    clock.advance(lock.timeout.interval - 1)
    lock.appWillBecomeActive()
    #expect(!lock.isLocked)
  }

  @Test("A clock that moved backwards while away locks")
  func clockRollbackLocks() async {
    let clock = AppLockTestClock()
    let auth = FakeAppLockAuthenticator(outcomes: [.success])
    let (lock, _) = makeCoordinator(enabled: true, authenticator: auth, clock: clock)
    await lock.unlock()

    lock.appDidBecomeInactive()
    clock.advance(-60)
    lock.appWillBecomeActive()
    #expect(lock.isLocked)
  }

  @Test("Inactivity measures from the first resign, not the last")
  func inactivityStartsAtFirstResign() async {
    let clock = AppLockTestClock()
    let auth = FakeAppLockAuthenticator(outcomes: [.success])
    let (lock, _) = makeCoordinator(enabled: true, authenticator: auth, clock: clock)
    await lock.unlock()

    lock.appDidBecomeInactive()
    clock.advance(lock.timeout.interval)
    lock.appDidBecomeInactive()
    clock.advance(2)
    lock.appWillBecomeActive()
    #expect(lock.isLocked)
  }

  @Test("Inactivity never locks when App Lock is off")
  func inactivityIgnoredWhenDisabled() {
    let clock = AppLockTestClock()
    let (lock, _) = makeCoordinator(enabled: false, authenticator: FakeAppLockAuthenticator(), clock: clock)
    lock.appDidBecomeInactive()
    clock.advance(AppLockTimeout.defaultTimeout.interval * 10)
    lock.appWillBecomeActive()
    #expect(!lock.isLocked)
  }
}

extension AppLockCoordinatorTests {
  // MARK: - Privacy Shield

  @Test("Resigning active engages privacy shield immediately without prompting, and brief return clears it")
  func privacyShieldEngagesAndClearsWithoutPrompt() async {
    let clock = AppLockTestClock()
    let auth = FakeAppLockAuthenticator(outcomes: [.success])
    let (lock, _) = makeCoordinator(enabled: true, authenticator: auth, clock: clock)
    #expect(await lock.unlock())
    #expect(auth.promptCount == 1)
    #expect(!lock.isPrivacyShieldActive)

    lock.appWillResignActive()
    #expect(lock.isPrivacyShieldActive)
    #expect(!lock.isLocked)
    #expect(lock.shouldShowPrivacyShield(for: .launching))
    #expect(lock.shouldConcealContent(for: .launching))
    #expect(!lock.shouldShowPrivacyShield(for: .unauthenticated))
    #expect(auth.promptCount == 1, "Privacy shield must never prompt biometrics")

    lock.appDidBecomeInactive()
    clock.advance(lock.timeout.interval - 10)
    lock.appWillBecomeActive()
    lock.appDidBecomeActive()
    #expect(!lock.isPrivacyShieldActive)
    #expect(!lock.isLocked)
    #expect(auth.promptCount == 1)
  }

  @Test("Long absence engages full lock on foreground return while clearing privacy shield")
  func longAbsenceTransitionsFromPrivacyShieldToLock() async {
    let clock = AppLockTestClock()
    let auth = FakeAppLockAuthenticator(outcomes: [.success])
    let (lock, _) = makeCoordinator(enabled: true, authenticator: auth, clock: clock)
    #expect(await lock.unlock())

    lock.appWillResignActive()
    lock.appDidBecomeInactive()
    clock.advance(lock.timeout.interval + 5)
    lock.appWillBecomeActive()
    lock.appDidBecomeActive()

    #expect(lock.isLocked)
    #expect(!lock.isPrivacyShieldActive)
    #expect(lock.shouldWithholdContent(for: .launching))
  }

  // MARK: - Keychain Preference Storage & Migration

  @Test("Legacy UserDefaults flag migrates once to Keychain and is deleted")
  func legacyUserDefaultsMigratesToKeychain() {
    let (store, defaults, keychain) = makeStore(enabled: nil)
    defaults.set(true, forKey: AppLockPreferenceStore.legacyDefaultsKey)

    let coordinator = AppLockCoordinator(
      preferenceStore: store,
      authenticator: FakeAppLockAuthenticator()
    )
    #expect(coordinator.isEnabled)
    #expect(coordinator.isLocked)
    #expect(defaults.object(forKey: AppLockPreferenceStore.legacyDefaultsKey) == nil)
    #expect(keychain.lastAccessibility == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String))
  }

  @Test("Deleting or tampering with UserDefaults does not disable Keychain-backed App Lock")
  func userDefaultsTamperingCannotDisableAppLock() {
    let (store, defaults, _) = makeStore(enabled: true)
    defaults.set(false, forKey: AppLockPreferenceStore.legacyDefaultsKey)

    let coordinator = AppLockCoordinator(
      preferenceStore: store,
      authenticator: FakeAppLockAuthenticator()
    )
    #expect(coordinator.isEnabled)
    #expect(coordinator.isLocked)
    #expect(defaults.object(forKey: AppLockPreferenceStore.legacyDefaultsKey) == nil)
  }

  @Test(
    "Keychain security and availability read errors fail closed even after legacy migration",
    arguments: [
      errSecInteractionNotAllowed,
      errSecAuthFailed,
      errSecNotAvailable,
      errSecDecode,
      errSecParam
    ]
  )
  func keychainReadErrorsFailClosedAfterMigration(status: OSStatus) {
    let keychain = FakeAppLockKeychain()
    keychain.readError = AppLockKeychainError.unexpectedStatus(status)
    let (store, defaults, _) = makeStore(enabled: nil, keychain: keychain)
    // Simulate post-migration state where legacy UserDefaults key has already been removed.
    #expect(defaults.object(forKey: AppLockPreferenceStore.legacyDefaultsKey) == nil)

    let coordinator = AppLockCoordinator(
      preferenceStore: store,
      authenticator: FakeAppLockAuthenticator()
    )
    #expect(coordinator.isEnabled)
    #expect(coordinator.isLocked)
  }

  @Test("Unexpected non-Keychain read error fails closed")
  func unexpectedReadErrorFailsClosed() {
    enum SyntheticReadError: Error { case unavailable }
    let keychain = FakeAppLockKeychain()
    keychain.readError = SyntheticReadError.unavailable
    let (store, _, _) = makeStore(enabled: nil, keychain: keychain)

    let coordinator = AppLockCoordinator(
      preferenceStore: store,
      authenticator: FakeAppLockAuthenticator()
    )
    #expect(coordinator.isEnabled)
    #expect(coordinator.isLocked)
  }

  @Test("Empty Keychain payload fails closed")
  func emptyKeychainPayloadFailsClosed() throws {
    let keychain = FakeAppLockKeychain()
    try keychain.write(
      service: AppLockPreferenceStore.keychainService,
      account: AppLockPreferenceStore.keychainAccount,
      accessGroup: "test.blue.catbird.shared",
      data: Data(),
      accessibility: AppLockPreferenceStore.accessibility
    )
    let (store, _, _) = makeStore(enabled: nil, keychain: keychain)

    let coordinator = AppLockCoordinator(
      preferenceStore: store,
      authenticator: FakeAppLockAuthenticator()
    )
    #expect(coordinator.isEnabled)
    #expect(coordinator.isLocked)
  }

  #if os(iOS)
    @Test("Modal-presented iOS scene is covered by a non-interactive overlay window on willResignActive")
    func modalPresentedSceneCoveredOnResignActive() async throws {
      let windowScene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
      )
      let hostWindow = UIWindow(windowScene: windowScene)
      let rootVC = UIViewController()
      hostWindow.rootViewController = rootVC
      hostWindow.isHidden = false
      hostWindow.layoutIfNeeded()

      let modalVC = UIViewController()
      rootVC.present(modalVC, animated: false)

      let sceneState = SceneWindowState()
      defer {
        sceneState.disconnect()
        rootVC.dismiss(animated: false)
        hostWindow.isHidden = true
        hostWindow.rootViewController = nil
      }

      sceneState.attach(to: hostWindow, presenter: rootVC)
      #expect(sceneState.hasModalPresentationForAppLock)

      let auth = FakeAppLockAuthenticator(outcomes: [.success])
      let (lock, _) = makeCoordinator(enabled: true, authenticator: auth)
      #expect(await lock.unlock())

      lock.appWillResignActive()
      #expect(lock.shouldShowPrivacyShield(for: .launching))
      sceneState.updatePrivacyShieldWindow(visible: lock.shouldShowPrivacyShield(for: .launching))

      let shieldWindow = try #require(sceneState.privacyShieldWindow)
      #expect(shieldWindow.windowScene === windowScene)
      #expect(!shieldWindow.isHidden)
      #expect(shieldWindow.windowLevel == .alert + 1)
      #expect(shieldWindow.windowLevel > hostWindow.windowLevel)
      #expect(!shieldWindow.isUserInteractionEnabled)
      #expect(
        rootVC.presentedViewController === modalVC,
        "Resign-active privacy shield must cover modals without dismissing them"
      )

      lock.appDidBecomeActive()
      sceneState.updatePrivacyShieldWindow(visible: lock.shouldShowPrivacyShield(for: .launching))
      #expect(shieldWindow.isHidden)
      #expect(rootVC.presentedViewController === modalVC)

      sceneState.disconnect()
      #expect(sceneState.privacyShieldWindow == nil)
    }

    @Test("Locked iOS scene presents an interactive overlay window above modals and disables host input")
    func lockedScenePresentsInteractiveWindowAboveModals() async throws {
      let windowScene = try #require(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
      )
      let hostWindow = UIWindow(windowScene: windowScene)
      let rootVC = UIViewController()
      hostWindow.rootViewController = rootVC
      hostWindow.isHidden = false
      hostWindow.layoutIfNeeded()

      let modalVC = UIViewController()
      rootVC.present(modalVC, animated: false)

      let sceneState = SceneWindowState()
      defer {
        sceneState.disconnect()
        rootVC.dismiss(animated: false)
        hostWindow.isHidden = true
        hostWindow.rootViewController = nil
      }

      sceneState.attach(to: hostWindow, presenter: rootVC)

      let (lock, _) = makeCoordinator(enabled: true, authenticator: FakeAppLockAuthenticator(outcomes: [.cancelled]))
      sceneState.updateAppLockOverlayWindow(mode: .lockScreen, appLock: lock, biometryType: .faceID)

      let overlayWindow = try #require(sceneState.privacyShieldWindow)
      #expect(sceneState.isShowingLockScreenWindow)
      #expect(!overlayWindow.isHidden)
      #expect(overlayWindow.windowLevel == .alert + 1)
      #expect(overlayWindow.isUserInteractionEnabled)
      #expect(!hostWindow.isUserInteractionEnabled)
      #expect(hostWindow.accessibilityElementsHidden)
      #expect(rootVC.presentedViewController === modalVC)

      sceneState.updateAppLockOverlayWindow(mode: .hidden, appLock: lock, biometryType: .faceID)
      #expect(!sceneState.isShowingLockScreenWindow)
      #expect(overlayWindow.isHidden)
      #expect(!overlayWindow.isUserInteractionEnabled)
      #expect(hostWindow.isUserInteractionEnabled)
      #expect(!hostWindow.accessibilityElementsHidden)
    }
  #endif
}

extension AppLockCoordinatorTests {
  // MARK: - Configurable Timeout & Manual Lock

  @Test("Timeout defaults to 5 minutes and persists in Keychain across restarts")
  func timeoutDefaultsAndPersistsInKeychain() async {
    let keychain = FakeAppLockKeychain()
    let (store, _, _) = makeStore(enabled: true, keychain: keychain)

    let owner = FakeAppLockAuthenticator(outcomes: [.success])
    let first = AppLockCoordinator(preferenceStore: store, authenticator: owner)
    #expect(first.timeout == .fiveMinutes)

    #expect(await first.setTimeout(.fifteenMinutes))
    #expect(owner.promptCount == 1, "A longer timeout needs the owner")
    #expect(first.timeout == .fifteenMinutes)
    #expect(store.timeout() == .fifteenMinutes)
    #expect(keychain.lastAccessibility == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String))

    let restarted = AppLockCoordinator(preferenceStore: store, authenticator: FakeAppLockAuthenticator())
    #expect(restarted.timeout == .fifteenMinutes)
  }

  @Test("Corrupted or unreadable timeout Keychain item fails closed to immediately")
  func timeoutKeychainErrorFailsClosed() throws {
    let keychain = FakeAppLockKeychain()
    try keychain.write(
      service: AppLockPreferenceStore.keychainService,
      account: AppLockPreferenceStore.timeoutKeychainAccount,
      accessGroup: "test.blue.catbird.shared",
      data: Data("corrupted".utf8),
      accessibility: AppLockPreferenceStore.accessibility
    )
    let (store, _, _) = makeStore(enabled: true, keychain: keychain)
    #expect(store.timeout() == .immediately)

    keychain.readError = AppLockKeychainError.unexpectedStatus(errSecInteractionNotAllowed)
    #expect(store.timeout() == .immediately)
  }

  @Test("Immediate timeout locks synchronously on return even after zero elapsed time")
  func immediateTimeoutRelocksImmediately() async {
    let clock = AppLockTestClock()
    let auth = FakeAppLockAuthenticator(outcomes: [.success])
    let (lock, _) = makeCoordinator(enabled: true, authenticator: auth, clock: clock)
    #expect(await lock.unlock())
    #expect(await lock.setTimeout(.immediately))

    lock.appDidBecomeInactive()
    lock.appWillBecomeActive()
    #expect(lock.isLocked)
    #expect(lock.shouldAutoPromptUnlock)
  }

  @Test("Custom timeout respects selected interval before locking")
  func customTimeoutRespectsSelectedInterval() async {
    let clock = AppLockTestClock()
    let auth = FakeAppLockAuthenticator(outcomes: [.success])
    let (lock, _) = makeCoordinator(enabled: true, authenticator: auth, clock: clock)
    #expect(await lock.unlock())
    #expect(await lock.setTimeout(.oneMinute))

    lock.appDidBecomeInactive()
    clock.advance(59)
    lock.appWillBecomeActive()
    #expect(!lock.isLocked)

    lock.appDidBecomeInactive()
    clock.advance(61)
    lock.appWillBecomeActive()
    #expect(lock.isLocked)
  }

  @Test("lockNow immediately locks when enabled, clears inactiveSince, and suppresses auto-prompt")
  func lockNowLocksWhenEnabled() async {
    let clock = AppLockTestClock()
    let auth = FakeAppLockAuthenticator(outcomes: [.success])
    let (lock, _) = makeCoordinator(enabled: true, authenticator: auth, clock: clock)
    #expect(await lock.unlock())
    #expect(!lock.isLocked)

    lock.appDidBecomeInactive()
    lock.lockNow()
    #expect(lock.isLocked)
    #expect(!lock.isPrivacyShieldActive)
    #expect(!lock.shouldAutoPromptUnlock)
    #expect(lock.lastFailure == nil)
  }

  @Test("lockNow is a no-op when App Lock is disabled")
  func lockNowIgnoredWhenDisabled() {
    let (lock, _) = makeCoordinator(enabled: false, authenticator: FakeAppLockAuthenticator())
    lock.lockNow()
    #expect(!lock.isLocked)
  }

  @Test("Starting a new unlock attempt clears lastFailure before authentication finishes")
  func unlockClearsPreviousFailureWhenRetrying() async {
    let auth = FakeAppLockAuthenticator(outcomes: [.failed])
    let (lock, _) = makeCoordinator(enabled: true, authenticator: auth)
    #expect(await lock.unlock() == false)
    #expect(lock.lastFailure == .failed)

    auth.holdsPrompt = true
    let retryTask = Task { await lock.unlock() }
    while auth.promptCount < 2 { await Task.yield() }
    #expect(lock.lastFailure == nil)

    auth.finishHeldPrompts(with: .success)
    #expect(await retryTask.value)
    #expect(lock.lastFailure == nil)
    #expect(!lock.isLocked)
  }

  @Test("AppLockOverlay maps failure outcomes to concise inline messages")
  func overlayFailureMessages() {
    #expect(AppLockOverlay.failureMessage(for: .cancelled) != nil)
    #expect(AppLockOverlay.failureMessage(for: .failed) != nil)
    #expect(AppLockOverlay.failureMessage(for: .notConfigured) != nil)
    #expect(AppLockOverlay.failureMessage(for: .success) == nil)
    #expect(AppLockOverlay.failureMessage(for: nil) == nil)
  }
}

extension AppLockCoordinatorTests {
  // MARK: - Weakening the lock & time away

  private func makeUnlocked(
    authenticator: FakeAppLockAuthenticator,
    clock: AppLockTestClock = AppLockTestClock(),
    isAppActive: @escaping @MainActor () -> Bool = { true },
    isAppAway: @escaping @MainActor () -> Bool = { false },
    authPromptDeactivatesApp: Bool = false,
    sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { _ in
      try await Task.sleep(for: .seconds(3600))
    }
  ) async -> AppLockCoordinator {
    let (store, _, _) = makeStore(enabled: true)
    let lock = AppLockCoordinator(
      preferenceStore: store,
      authenticator: authenticator,
      now: { clock.current },
      sleep: sleep,
      isAppActive: isAppActive,
      isAppAway: isAppAway,
      authPromptDeactivatesApp: authPromptDeactivatesApp
    )
    authenticator.outcomes.insert(.success, at: 0)
    await lock.unlock()
    return lock
  }

  @Test("A longer timeout is refused without the owner; a shorter one needs no prompt")
  func lengtheningTimeoutNeedsOwner() async {
    let auth = FakeAppLockAuthenticator(outcomes: [.cancelled])
    let lock = await makeUnlocked(authenticator: auth)

    #expect(await lock.setTimeout(.oneHour) == false)
    #expect(lock.timeout == .fiveMinutes)
    #expect(lock.lastFailure == .cancelled)
    #expect(auth.promptCount == 2)

    #expect(await lock.setTimeout(.immediately))
    #expect(lock.timeout == .immediately)
    #expect(auth.promptCount == 2)
  }

  @Test("A new lock drops the earlier failure so the lock screen prompts again")
  func relockClearsLastFailure() async {
    let clock = AppLockTestClock()
    let auth = FakeAppLockAuthenticator(outcomes: [.cancelled])
    let lock = await makeUnlocked(authenticator: auth, clock: clock)
    #expect(await lock.setEnabled(false) == false)
    #expect(lock.lastFailure == .cancelled)

    lock.appDidBecomeInactive()
    clock.advance(lock.timeout.interval + 1)
    lock.appWillBecomeActive()

    #expect(lock.isLocked)
    #expect(lock.lastFailure == nil)
    #expect(lock.shouldAutoPromptUnlock)
  }

  @Test("A backgrounded app past its timeout is locked for shortcuts before it returns")
  func timedOutInBackgroundIsLocked() async {
    let clock = AppLockTestClock()
    let lock = await makeUnlocked(authenticator: FakeAppLockAuthenticator(), clock: clock)

    lock.appDidBecomeInactive()
    clock.advance(lock.timeout.interval - 1)
    #expect(lock.isUnlockedNow())
    clock.advance(2)
    #expect(!lock.isUnlockedNow())
    #expect(lock.isLocked)
  }

  @Test("An unlock made while the app is away starts a new time away")
  func unlockWhileAwayStillTimesOut() async {
    let clock = AppLockTestClock()
    let auth = FakeAppLockAuthenticator(outcomes: [.success])
    var away = false
    let lock = await makeUnlocked(authenticator: auth, clock: clock, isAppAway: { away })

    away = true
    lock.appDidBecomeInactive()
    clock.advance(lock.timeout.interval + 1)
    #expect(!lock.isUnlockedNow())
    #expect(await lock.unlock())
    #expect(lock.isUnlockedNow())

    clock.advance(lock.timeout.interval + 1)
    #expect(!lock.isUnlockedNow())
  }

  @Test("The system prompt resigning the app does not relock it")
  func authPromptDoesNotRelock() async {
    let auth = FakeAppLockAuthenticator()
    var active = true
    let lock = await makeUnlocked(
      authenticator: auth, isAppActive: { active }, authPromptDeactivatesApp: true)
    #expect(await lock.setTimeout(.immediately))

    auth.holdsPrompt = true
    let change = Task { await lock.setTimeout(.oneHour) }
    while auth.promptCount < 2 { await Task.yield() }
    active = false
    lock.appDidBecomeInactive()
    #expect(!lock.isLocked)
    #expect(lock.isUnlockedNow())
    auth.finishHeldPrompts(with: .success)
    #expect(await change.value)

    active = true
    lock.appWillBecomeActive()
    #expect(!lock.isLocked)
  }

  @Test("Leaving during a prompt and not coming back still counts as time away")
  func leavingDuringPromptCountsAsAway() async {
    let auth = FakeAppLockAuthenticator()
    var active = true
    let lock = await makeUnlocked(
      authenticator: auth, isAppActive: { active }, authPromptDeactivatesApp: true,
      sleep: { duration in
        // The grace period passes at once; any later inactivity timer never fires.
        if duration > AppLockCoordinator.promptReturnGrace {
          try await Task.sleep(for: .seconds(3600))
        }
      })
    #expect(await lock.setTimeout(.immediately))

    auth.holdsPrompt = true
    let change = Task { await lock.setTimeout(.oneHour) }
    while auth.promptCount < 2 { await Task.yield() }
    active = false
    lock.appDidBecomeInactive()
    auth.finishHeldPrompts(with: .cancelled)
    #expect(await change.value == false)
    for _ in 0..<50 { await Task.yield() }

    #expect(!lock.isUnlockedNow())
  }
}

extension AppLockCoordinatorTests {
  @Test("A foreground message banner stays generic while the app is locked")
  func foregroundMessageStaysHiddenWhileLocked() async {
    let clock = AppLockTestClock()
    let auth = FakeAppLockAuthenticator(outcomes: [.success])
    let (lock, _) = makeCoordinator(enabled: true, authenticator: auth, clock: clock)
    #expect(NotificationManager.hidesMessageContent(appLock: lock))

    #expect(await lock.unlock())
    #expect(!NotificationManager.hidesMessageContent(appLock: lock))

    lock.appDidBecomeInactive()
    clock.advance(lock.timeout.interval + 1)
    #expect(NotificationManager.hidesMessageContent(appLock: lock))

    let (off, _) = makeCoordinator(enabled: false, authenticator: FakeAppLockAuthenticator())
    #expect(!NotificationManager.hidesMessageContent(appLock: off))
  }
}
