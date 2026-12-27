import Foundation
import Testing

@testable import Catbird

private final class StubMacOSAppLockKeychain: AppLockKeychainStoring, @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String: Data] = [:]

  private func key(service: String, account: String, accessGroup: String?) -> String {
    "\(accessGroup ?? "")|\(service)|\(account)"
  }

  func read(service: String, account: String, accessGroup: String?) throws -> Data? {
    lock.lock()
    defer { lock.unlock() }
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
    storage[key(service: service, account: account, accessGroup: accessGroup)] = data
  }

  func delete(service: String, account: String, accessGroup: String?) throws {
    lock.lock()
    defer { lock.unlock() }
    storage.removeValue(forKey: key(service: service, account: account, accessGroup: accessGroup))
  }
}

@MainActor
private final class StubMacOSAppLockAuthenticator: AppLockAuthenticating {
  var outcomes: [AppLockAuthOutcome]
  private(set) var promptCount = 0

  init(outcomes: [AppLockAuthOutcome] = [.success]) {
    self.outcomes = outcomes
  }

  func deviceAuthAvailability() async -> AppLockDeviceAuthAvailability { .available }

  func authenticate(reason: String) async -> AppLockAuthOutcome {
    promptCount += 1
    return outcomes.isEmpty ? .failed : outcomes.removeFirst()
  }
}

private final class ManualRelockClock: @unchecked Sendable {
  var current = Date(timeIntervalSince1970: 1_700_000_000)

  func advance(_ seconds: TimeInterval) {
    current = current.addingTimeInterval(seconds)
  }
}

private final class ManualRelockSleeper: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Void, Error>?
  private(set) var scheduledDurations: [TimeInterval] = []
  private(set) var cancellationCount = 0

  func sleep(_ duration: TimeInterval) async throws {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { cont in
        lock.lock()
        scheduledDurations.append(duration)
        continuation = cont
        lock.unlock()
      }
    } onCancel: {
      lock.lock()
      cancellationCount += 1
      let pending = continuation
      continuation = nil
      lock.unlock()
      pending?.resume(throwing: CancellationError())
    }
  }

  var hasPendingTimer: Bool {
    lock.lock()
    defer { lock.unlock() }
    return continuation != nil
  }

  func fire() {
    lock.lock()
    let pending = continuation
    continuation = nil
    lock.unlock()
    pending?.resume()
  }
}

@MainActor
@Suite("macOS App Lock inactivity relock")
struct MacOSAppLockRelockTests {
  private struct CoordinatorFixture {
    let coordinator: AppLockCoordinator
    let authenticator: StubMacOSAppLockAuthenticator
    let defaults: UserDefaults
    let suite: String

    func cleanup() {
      defaults.removePersistentDomain(forName: suite)
    }
  }

  private func makeCoordinator(
    enabled: Bool,
    clock: ManualRelockClock = ManualRelockClock(),
    sleeper: ManualRelockSleeper = ManualRelockSleeper(),
    isAppActive: @escaping @MainActor () -> Bool = { true },
    outcomes: [AppLockAuthOutcome] = [.success]
  ) throws -> CoordinatorFixture {
    let suite = "MacOSAppLockRelockTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    let store = AppLockPreferenceStore(
      keychain: StubMacOSAppLockKeychain(),
      accessGroup: "test.blue.catbird.shared",
      legacyDefaults: defaults
    )
    store.setEnabled(enabled)
    let authenticator = StubMacOSAppLockAuthenticator(outcomes: outcomes)
    let coordinator = AppLockCoordinator(
      preferenceStore: store,
      authenticator: authenticator,
      now: { clock.current },
      sleep: { duration in try await sleeper.sleep(duration) },
      isAppActive: isAppActive,
      isAppAway: { !isAppActive() },
      allowsShorterRelock: true
    )
    return CoordinatorFixture(
      coordinator: coordinator,
      authenticator: authenticator,
      defaults: defaults,
      suite: suite
    )
  }

  #if os(macOS)
    @Test("Inactive macOS coordinator locks immediately when the timeout elapses without reactivation")
    func inactiveMacOSLocksWhenTimerFires() async throws {
      let clock = ManualRelockClock()
      let sleeper = ManualRelockSleeper()
      let fixture = try makeCoordinator(enabled: true, clock: clock, sleeper: sleeper)
      defer { fixture.cleanup() }
      let coordinator = fixture.coordinator

      #expect(await coordinator.unlock())
      #expect(!coordinator.isLocked)

      coordinator.appDidBecomeInactive()
      while !sleeper.hasPendingTimer {
        await Task.yield()
      }
      #expect(sleeper.scheduledDurations == [AppLockTimeout.defaultTimeout.interval])
      #expect(!coordinator.isLocked)

      clock.advance(AppLockTimeout.defaultTimeout.interval)
      sleeper.fire()
      while !coordinator.isLocked {
        await Task.yield()
      }

      #expect(coordinator.isLocked)
      #expect(coordinator.shouldWithholdContent(for: .launching))
      #expect(
        coordinator.contentPresentation(for: .launching, windowHasModalPresentation: false) == .concealed
      )
    }

    @Test("Becoming active before the timeout cancels the macOS inactivity timer")
    func becomingActiveCancelsTimer() async throws {
      let clock = ManualRelockClock()
      let sleeper = ManualRelockSleeper()
      let fixture = try makeCoordinator(enabled: true, clock: clock, sleeper: sleeper)
      defer { fixture.cleanup() }
      let coordinator = fixture.coordinator

      #expect(await coordinator.unlock())
      coordinator.appDidBecomeInactive()
      while !sleeper.hasPendingTimer {
        await Task.yield()
      }

      clock.advance(AppLockTimeout.defaultTimeout.interval - 10)
      coordinator.appWillBecomeActive()
      for _ in 0..<10 {
        await Task.yield()
      }

      #expect(sleeper.cancellationCount == 1)
      #expect(!coordinator.isLocked)
    }

    @Test("Disabling App Lock cancels any pending macOS inactivity timer")
    func disablingAppLockCancelsTimer() async throws {
      let sleeper = ManualRelockSleeper()
      let fixture = try makeCoordinator(
        enabled: true,
        sleeper: sleeper,
        outcomes: [.success, .success]
      )
      defer { fixture.cleanup() }
      let coordinator = fixture.coordinator

      #expect(await coordinator.unlock())
      coordinator.appDidBecomeInactive()
      while !sleeper.hasPendingTimer {
        await Task.yield()
      }

      #expect(await coordinator.setEnabled(false))
      for _ in 0..<10 {
        await Task.yield()
      }
      #expect(sleeper.cancellationCount == 1)
      #expect(!coordinator.isLocked)
    }

    @Test("Background inactivity relock suppresses auto-prompt until app becomes active")
    func backgroundRelockDefersAutoPromptUntilActivation() async throws {
      let clock = ManualRelockClock()
      let sleeper = ManualRelockSleeper()
      var appIsActive = true
      let fixture = try makeCoordinator(
        enabled: true,
        clock: clock,
        sleeper: sleeper,
        isAppActive: { appIsActive },
        outcomes: [.success, .success]
      )
      defer { fixture.cleanup() }
      let coordinator = fixture.coordinator

      #expect(await coordinator.autoPromptUnlockIfActive())
      #expect(fixture.authenticator.promptCount == 1)
      #expect(!coordinator.isLocked)

      appIsActive = false
      coordinator.appDidBecomeInactive()
      while !sleeper.hasPendingTimer {
        await Task.yield()
      }

      clock.advance(AppLockTimeout.defaultTimeout.interval)
      sleeper.fire()
      while !coordinator.isLocked {
        await Task.yield()
      }

      #expect(await coordinator.autoPromptUnlockIfActive() == false)
      #expect(fixture.authenticator.promptCount == 1, "Must not prompt while another app is active")
      #expect(coordinator.isLocked)

      appIsActive = true
      coordinator.appWillBecomeActive()
      coordinator.appDidBecomeActive()
      while coordinator.isLocked {
        await Task.yield()
      }

      #expect(fixture.authenticator.promptCount == 2)
      #expect(!coordinator.isLocked)
    }

    @Test("Display sleep suppresses auto-prompt until wake and activation")
    func displaySleepDefersAutoPromptUntilWakeAndActivation() async throws {
      var appIsActive = true
      let fixture = try makeCoordinator(
        enabled: true,
        isAppActive: { appIsActive },
        outcomes: [.success, .success]
      )
      defer { fixture.cleanup() }
      let coordinator = fixture.coordinator

      #expect(await coordinator.unlock())
      #expect(fixture.authenticator.promptCount == 1)

      coordinator.handleScreenDidSleep()
      #expect(coordinator.isLocked)
      #expect(await coordinator.autoPromptUnlockIfActive() == false)
      #expect(fixture.authenticator.promptCount == 1, "Must not prompt as the display sleeps")

      appIsActive = false
      coordinator.handleScreenDidWake()
      for _ in 0..<10 {
        await Task.yield()
      }
      #expect(fixture.authenticator.promptCount == 1, "Must not prompt on wake while inactive")

      appIsActive = true
      coordinator.appDidBecomeActive()
      while coordinator.isLocked {
        await Task.yield()
      }

      #expect(fixture.authenticator.promptCount == 2)
      #expect(!coordinator.isLocked)
    }
  #endif

  @Test("Screen sleep locks immediately when App Lock is enabled and is ignored when disabled")
  func screenSleepLocksImmediately() async throws {
    let enabledFixture = try makeCoordinator(enabled: true)
    defer { enabledFixture.cleanup() }
    #expect(await enabledFixture.coordinator.unlock())
    #expect(!enabledFixture.coordinator.isLocked)

    enabledFixture.coordinator.handleScreenDidSleep()
    #expect(enabledFixture.coordinator.isLocked)

    let disabledFixture = try makeCoordinator(enabled: false)
    defer { disabledFixture.cleanup() }
    disabledFixture.coordinator.handleScreenDidSleep()
    #expect(!disabledFixture.coordinator.isLocked)
  }
}
