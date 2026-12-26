import Foundation
import Testing
@testable import Catbird

/// Review fixes on App Lock: relock keeps window content mounted, unlock prompt slot
/// ownership, and the Settings toggle staying reachable while the lock is on.
@MainActor
@Suite("App Lock content presentation and prompt ownership")
final class AppLockContentPresentationTests {
  nonisolated(unsafe) private var suiteNames: [String] = []

  deinit {
    for name in suiteNames {
      UserDefaults().removePersistentDomain(forName: name)
    }
  }

  private func makeCoordinator(
    enabled: Bool,
    authenticator: FakeAppLockAuthenticator,
    clock: AppLockTestClock = AppLockTestClock()
  ) -> AppLockCoordinator {
    let suite = "AppLockContentPresentationTests.\(UUID().uuidString)"
    suiteNames.append(suite)
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    let store = AppLockPreferenceStore(
      keychain: FakeAppLockKeychain(),
      accessGroup: "test.blue.catbird.shared",
      legacyDefaults: defaults
    )
    store.setEnabled(enabled)
    return AppLockCoordinator(preferenceStore: store, authenticator: authenticator, now: { clock.current })
  }

  private func relock(_ lock: AppLockCoordinator, clock: AppLockTestClock) {
    lock.appDidBecomeInactive()
    clock.advance(lock.timeout.interval + 1)
    lock.appWillBecomeActive()
  }

  /// Yields until `condition` holds, failing instead of hanging if it never does.
  private func yield(until condition: () -> Bool) async -> Bool {
    for _ in 0..<500 {
      if condition() { return true }
      await Task.yield()
    }
    return condition()
  }

  // MARK: - Content presentation

  @Test("Cold launch while locked never mounts content, even with no modal")
  func coldLaunchWithholds() {
    let lock = makeCoordinator(enabled: true, authenticator: FakeAppLockAuthenticator())
    #expect(!lock.hasUnlockedThisProcess)
    #expect(lock.contentPresentation(for: .launching, windowHasModalPresentation: false) == .withheld)
  }

  @Test("Relock after an unlock conceals mounted content instead of dropping it")
  func relockConceals() async {
    let clock = AppLockTestClock()
    let lock = makeCoordinator(enabled: true, authenticator: FakeAppLockAuthenticator(outcomes: [.success]), clock: clock)
    #expect(await lock.unlock())
    #expect(lock.hasUnlockedThisProcess)
    #expect(lock.contentPresentation(for: .launching, windowHasModalPresentation: false) == .visible)

    relock(lock, clock: clock)
    #expect(lock.isLocked)
    #expect(lock.hasUnlockedThisProcess, "Never resets within the process")
    #expect(lock.contentPresentation(for: .launching, windowHasModalPresentation: false) == .concealed)
    #expect(
      lock.contentPresentation(for: .launching, windowHasModalPresentation: true) == .withheld,
      "A sheet or popover would draw above the lock screen, so the window drops its content"
    )
  }

  @Test("Resign-active activates privacy shield for modal-presented scenes before relock withholding")
  func resignActiveCoversModalSceneBeforeRelock() async {
    let clock = AppLockTestClock()
    let lock = makeCoordinator(
      enabled: true,
      authenticator: FakeAppLockAuthenticator(outcomes: [.success]),
      clock: clock
    )
    #expect(await lock.unlock())

    lock.appWillResignActive()
    #expect(lock.shouldShowPrivacyShield(for: .launching))
    #expect(lock.shouldConcealContent(for: .launching))
    #expect(lock.contentPresentation(for: .launching, windowHasModalPresentation: true) == .visible)

    relock(lock, clock: clock)
    #expect(lock.contentPresentation(for: .launching, windowHasModalPresentation: true) == .withheld)
  }

  @Test("Lock off: content visible and counts as already shown")
  func disabledIsVisible() {
    let lock = makeCoordinator(enabled: false, authenticator: FakeAppLockAuthenticator())
    #expect(lock.hasUnlockedThisProcess)
    #expect(lock.contentPresentation(for: .launching, windowHasModalPresentation: true) == .visible)
  }

  @Test("Sign-in stays visible while locked")
  func signInVisible() {
    let lock = makeCoordinator(enabled: true, authenticator: FakeAppLockAuthenticator())
    #expect(lock.contentPresentation(for: .unauthenticated, windowHasModalPresentation: false) == .visible)
  }

  @Test("Turning the lock on, or a passcode-less release, counts as an unlock")
  func otherUnlockPathsMarkShown() async {
    let enabling = makeCoordinator(enabled: false, authenticator: FakeAppLockAuthenticator(outcomes: [.success]))
    #expect(await enabling.setEnabled(true))
    #expect(enabling.hasUnlockedThisProcess)

    let auth = FakeAppLockAuthenticator()
    auth.availability = .notConfigured
    let released = makeCoordinator(enabled: true, authenticator: auth)
    #expect(await released.unlock())
    #expect(released.hasUnlockedThisProcess)
  }

  @Test("Failed unlock does not mark content as shown")
  func failedUnlockKeepsWithheld() async {
    let lock = makeCoordinator(enabled: true, authenticator: FakeAppLockAuthenticator(outcomes: [.cancelled]))
    #expect(await lock.unlock() == false)
    #expect(!lock.hasUnlockedThisProcess)
    #expect(lock.contentPresentation(for: .launching, windowHasModalPresentation: false) == .withheld)
  }

  // MARK: - Prompt ownership

  @Test("A waiter from prompt A resuming after prompt B started does not clear B")
  func lateWaiterCannotClearNewerPrompt() async {
    let clock = AppLockTestClock()
    let auth = FakeAppLockAuthenticator()
    auth.holdsPrompt = true
    let lock = makeCoordinator(enabled: true, authenticator: auth, clock: clock)

    // Round A: an owner and a second window waiting on the same prompt.
    let ownerA = Task { await lock.unlock() }
    #expect(await yield { auth.promptCount == 1 })
    let waiterA = Task { await lock.unlock() }
    for _ in 0..<20 { await Task.yield() }
    #expect(auth.promptCount == 1)

    auth.finishHeldPrompts(with: .success)
    #expect(await yield { !lock.isLocked })

    // Relock and start round B before either round-A caller has been awaited.
    relock(lock, clock: clock)
    let ownerB = Task { await lock.unlock() }
    #expect(await yield { auth.promptCount == 2 }, "Round B must prompt, not reuse finished prompt A")

    // Round-A callers now finish; neither may disturb B.
    #expect(await ownerA.value)
    #expect(await waiterA.value)

    // Another window joining now must share B, not start a third prompt.
    let joinerB = Task { await lock.unlock() }
    for _ in 0..<20 { await Task.yield() }
    #expect(auth.promptCount == 2, "Exactly one prompt per round")
    #expect(lock.isAuthenticating)

    auth.finishHeldPrompts(with: .success)
    #expect(await ownerB.value)
    #expect(await joinerB.value)
    #expect(auth.promptCount == 2)
    #expect(!lock.isLocked)
  }

  // MARK: - Settings toggle & manual lock

  @Test("lockNow conceals mounted content after an unlock and withholds when modal is shown")
  func lockNowConcealsMountedContent() async {
    let lock = makeCoordinator(enabled: true, authenticator: FakeAppLockAuthenticator(outcomes: [.success]))
    #expect(await lock.unlock())
    #expect(lock.contentPresentation(for: .launching, windowHasModalPresentation: false) == .visible)

    lock.lockNow()
    #expect(lock.isLocked)
    #expect(lock.contentPresentation(for: .launching, windowHasModalPresentation: false) == .concealed)
    #expect(lock.contentPresentation(for: .launching, windowHasModalPresentation: true) == .withheld)
  }

  @Test("The toggle is always visible, including on passcode-only devices without biometrics")
  func toggleVisibility() {
    let enabledLock = makeCoordinator(enabled: true, authenticator: FakeAppLockAuthenticator())
    #expect(enabledLock.showsPreferenceToggle(deviceHasBiometrics: false))
    #expect(enabledLock.showsPreferenceToggle(deviceHasBiometrics: true))

    let disabledLock = makeCoordinator(enabled: false, authenticator: FakeAppLockAuthenticator())
    #expect(disabledLock.showsPreferenceToggle(deviceHasBiometrics: false))
    #expect(disabledLock.showsPreferenceToggle(deviceHasBiometrics: true))
  }

  @Test("No passcode at all: the lock can be turned off without a prompt, but not on")
  func noPasscodePreferenceRules() async {
    let auth = FakeAppLockAuthenticator(outcomes: [.notConfigured])
    auth.availability = .notConfigured
    let enabledLock = makeCoordinator(enabled: true, authenticator: auth)
    #expect(await enabledLock.setEnabled(false))
    #expect(!enabledLock.isEnabled)
    #expect(auth.promptCount == 0)

    #expect(await enabledLock.setEnabled(true) == false, "Enabling needs a passcode to exist")
    #expect(!enabledLock.isEnabled)
    #expect(enabledLock.lastFailure == .notConfigured)
  }
}
