import Foundation
import Testing

@testable import Catbird

/// The Mac's lock for now: five minutes away, whatever delay is stored, and nothing sooner.
@Suite("App Lock without the shorter relock options")
@MainActor
struct AppLockFiveMinuteOnlyTests {
  private func makeLock(
    stored: AppLockTimeout, clock: AppLockTestClock
  ) async throws -> (AppLockCoordinator, String) {
    let suite = "AppLockFiveMinuteOnlyTests.\(UUID().uuidString)"
    let store = AppLockPreferenceStore(
      keychain: FakeAppLockKeychain(), accessGroup: "test.blue.catbird.shared",
      legacyDefaults: try #require(UserDefaults(suiteName: suite)))
    store.setEnabled(true)
    store.setTimeout(stored)
    let lock = AppLockCoordinator(
      preferenceStore: store, authenticator: FakeAppLockAuthenticator(outcomes: [.success]),
      now: { clock.current }, isAppAway: { false }, allowsShorterRelock: false)
    #expect(await lock.unlock())
    return (lock, suite)
  }

  @Test("A stored shorter or longer delay has no effect", arguments: [AppLockTimeout.immediately, .oneMinute, .oneHour])
  func storedDelayIsIgnored(stored: AppLockTimeout) async throws {
    let clock = AppLockTestClock()
    let (lock, suite) = try await makeLock(stored: stored, clock: clock)
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    #expect(lock.timeout == .fiveMinutes)
    #expect(await lock.setTimeout(.immediately) == false)

    lock.appDidBecomeInactive()
    clock.advance(299)
    lock.appWillBecomeActive()
    #expect(!lock.isLocked)

    lock.appDidBecomeInactive()
    clock.advance(301)
    lock.appWillBecomeActive()
    #expect(lock.isLocked)
  }

  @Test("Lock Now and screen sleep do not lock")
  func noSoonerLock() async throws {
    let (lock, suite) = try await makeLock(stored: .fiveMinutes, clock: AppLockTestClock())
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    lock.lockNow()
    lock.handleScreenDidSleep()
    #expect(!lock.isLocked)
  }
}
