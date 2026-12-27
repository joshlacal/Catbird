import Foundation
import Testing

@testable import Catbird

#if canImport(UIKit)
  import UIKit
#endif

private actor RecordingAgeChecker: AgeRegulatoryChecking {
  private(set) var callCount = 0
  let requirement: PlatformAgeSignal.Requirement

  init(requirement: PlatformAgeSignal.Requirement = .ageCheckRequired) {
    self.requirement = requirement
  }

  func preflight() async -> PlatformAgeSignal {
    callCount += 1
    return PlatformAgeSignal(requirement: requirement)
  }

  #if canImport(UIKit)
    @MainActor
    func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? {
      Issue.record("A background intent must never raise the age prompt")
      return nil
    }
  #endif
}

@Suite("IntentClientProvider App Lock enforcement")
struct IntentClientProviderAppLockTests {
  private let testAccountDID = "did:plc:intentapplock000000000000"

  private struct PreferenceFixture {
    let store: AppLockPreferenceStore
    let defaults: UserDefaults
    let suite: String

    func cleanup() {
      defaults.removePersistentDomain(forName: suite)
    }
  }

  private func makePreferenceStore(enabled: Bool) throws -> PreferenceFixture {
    let suite = "IntentClientProviderAppLockTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    let store = AppLockPreferenceStore(
      keychain: FakeAppLockKeychain(),
      accessGroup: "test.blue.catbird.shared",
      legacyDefaults: defaults
    )
    store.setEnabled(enabled)
    return PreferenceFixture(store: store, defaults: defaults, suite: suite)
  }

  @Test(
    "client(for:purpose:) throws IntentError.appLocked for every purpose when locked",
    arguments: [
      IntentClientProvider.Purpose.coveredUse,
      IntentClientProvider.Purpose.safety,
      IntentClientProvider.Purpose.removal
    ]
  )
  func clientThrowsAppLockedWhenLocked(purpose: IntentClientProvider.Purpose) async throws {
    let fixture = try makePreferenceStore(enabled: true)
    defer { fixture.cleanup() }

    let checker = RecordingAgeChecker(requirement: .ageCheckRequired)
    let provider = IntentClientProvider(
      regulatoryChecker: checker,
      requireAppUnlocked: {
        try await AppLockIntentGuard.requireUnlocked(
          reason: "Unlock Catbird to test shortcut",
          preferenceStore: fixture.store,
          isCoordinatorUnlocked: { false },
          authenticate: { false }
        )
      }
    )

    do {
      _ = try await provider.client(for: testAccountDID, purpose: purpose)
      Issue.record("Expected IntentError.appLocked when App Lock is enabled and locked")
    } catch let error as IntentError {
      guard case .appLocked = error else {
        Issue.record("Expected IntentError.appLocked, got \(error)")
        return
      }
    }
    #expect(await checker.callCount == 0, "Age preflight and client bootstrap must not run while locked")
  }

  @Test("client(for:purpose:) proceeds past App Lock once unlock succeeds")
  func clientProceedsAfterUnlock() async throws {
    let fixture = try makePreferenceStore(enabled: true)
    defer { fixture.cleanup() }

    let checker = RecordingAgeChecker(requirement: .ageCheckRequired)
    let provider = IntentClientProvider(
      regulatoryChecker: checker,
      requireAppUnlocked: {
        try await AppLockIntentGuard.requireUnlocked(
          reason: "Unlock Catbird to test shortcut",
          preferenceStore: fixture.store,
          isCoordinatorUnlocked: { false },
          authenticate: { true }
        )
      }
    )

    do {
      _ = try await provider.client(for: testAccountDID, purpose: .coveredUse)
      Issue.record("Expected downstream age-check boundary after passing App Lock")
    } catch let error as IntentError {
      guard case .serviceUnavailable = error else {
        Issue.record("Expected IntentError.serviceUnavailable after unlock, got \(error)")
        return
      }
    }
    #expect(await checker.callCount == 1, "Downstream boundary should execute once unlock succeeds")
  }

  @Test("AppLockIntentGuard.requireUnlocked allows access when coordinator is already unlocked or lock is disabled")
  func guardAllowsUnlockedOrDisabled() async throws {
    let fixture = try makePreferenceStore(enabled: true)
    defer { fixture.cleanup() }

    try await AppLockIntentGuard.requireUnlocked(
      reason: "Unlock Catbird",
      preferenceStore: fixture.store,
      isCoordinatorUnlocked: { true },
      authenticate: { false }
    )

    fixture.store.setEnabled(false)
    try await AppLockIntentGuard.requireUnlocked(
      reason: "Unlock Catbird",
      preferenceStore: fixture.store,
      isCoordinatorUnlocked: { false },
      authenticate: { false }
    )
  }

  @MainActor
  @Test("A shortcut does not run when the app timed out in the background")
  func guardEvaluatesTimeAway() async throws {
    let fixture = try makePreferenceStore(enabled: true)
    defer { fixture.cleanup() }

    let clock = AppLockTestClock()
    let auth = FakeAppLockAuthenticator(outcomes: [.success, .cancelled])
    let lock = AppLockCoordinator(
      preferenceStore: fixture.store,
      authenticator: auth,
      now: { clock.current },
      isAppAway: { false }
    )
    #expect(await lock.unlock())
    lock.appDidBecomeInactive()
    clock.advance(lock.timeout.interval + 1)

    await #expect(throws: IntentError.self) {
      try await AppLockIntentGuard.requireUnlocked(preferenceStore: fixture.store, coordinator: lock)
    }
    #expect(auth.promptCount == 2, "The shortcut must ask for the owner again")
  }
}
