import Foundation
import Testing
@testable import Catbird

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

  private func makeDefaults(enabled: Bool?) -> UserDefaults {
    let suite = "AppLockCoordinatorTests.\(UUID().uuidString)"
    suiteNames.append(suite)
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    if let enabled {
      defaults.set(enabled, forKey: AppLockCoordinator.preferenceKey)
    }
    return defaults
  }

  private func makeCoordinator(
    enabled: Bool?,
    authenticator: FakeAppLockAuthenticator,
    clock: AppLockTestClock = AppLockTestClock()
  ) -> (AppLockCoordinator, UserDefaults) {
    let defaults = makeDefaults(enabled: enabled)
    let coordinator = AppLockCoordinator(
      defaults: defaults,
      authenticator: authenticator,
      now: { clock.current }
    )
    return (coordinator, defaults)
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

  @Test("Failed, cancelled or errored authentication stays locked", arguments: [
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
    let (lock, defaults) = makeCoordinator(enabled: true, authenticator: auth)
    #expect(await lock.setEnabled(false))
    #expect(!lock.isEnabled)
    #expect(!lock.isLocked)
    #expect(defaults.bool(forKey: AppLockCoordinator.preferenceKey) == false)
    #expect(auth.promptCount == 1)
  }

  @Test("Disabling is rejected when authentication fails or is cancelled", arguments: [
    AppLockAuthOutcome.failed, .cancelled, .notConfigured
  ])
  func disableRejectedWithoutAuth(outcome: AppLockAuthOutcome) async {
    let auth = FakeAppLockAuthenticator(outcomes: [outcome])
    let (lock, defaults) = makeCoordinator(enabled: true, authenticator: auth)
    #expect(await lock.setEnabled(false) == false)
    #expect(lock.isEnabled)
    #expect(defaults.bool(forKey: AppLockCoordinator.preferenceKey))
    #expect(lock.lastFailure == outcome)
  }

  @Test("Enabling also requires authentication and persists the preference")
  func enableRequiresAuth() async {
    let auth = FakeAppLockAuthenticator(outcomes: [.cancelled, .success])
    let (lock, defaults) = makeCoordinator(enabled: false, authenticator: auth)
    #expect(await lock.setEnabled(true) == false)
    #expect(!lock.isEnabled)
    #expect(await lock.setEnabled(true))
    #expect(lock.isEnabled)
    #expect(!lock.isLocked, "The owner just authenticated")
    #expect(defaults.bool(forKey: AppLockCoordinator.preferenceKey))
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
    clock.advance(AppLockCoordinator.relockInterval + 1)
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
    clock.advance(AppLockCoordinator.relockInterval - 1)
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
    clock.advance(AppLockCoordinator.relockInterval)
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
    clock.advance(AppLockCoordinator.relockInterval * 10)
    lock.appWillBecomeActive()
    #expect(!lock.isLocked)
  }
}
