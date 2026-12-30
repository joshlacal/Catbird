#if os(iOS)
  import Foundation
  import Testing
  import UserNotifications

  @testable import Catbird

  @Suite("Background push readiness")
  @MainActor
  struct BackgroundPushReadinessTests {
    private enum TestError: Error {
      case registrationFailed
    }

    private struct UnavailableCase {
      let status: NotificationManager.NotificationStatus
      let enabled: Bool
      let authStatus: UNAuthorizationStatus?
    }

    @Test("Returns true immediately when push is registered and enabled")
    func returnsTrueImmediatelyWhenRegistered() async throws {
      let (manager, suiteName) = try makeNotificationManager()
      defer { cleanup(manager: manager, suiteName: suiteName) }
      manager.setPushReadinessForTesting(
        status: .registered,
        notificationsEnabled: true,
        systemAuthorizationStatus: .authorized
      )

      let clock = ContinuousClock()
      let start = clock.now
      let ready = await BackgroundTaskReadiness.waitForPushRegistration(
        on: manager,
        timeout: .seconds(8)
      )

      #expect(ready)
      #expect(start.duration(to: clock.now) < .seconds(1))
    }

    @Test("Returns false immediately when push is disabled via master toggle")
    func returnsFalseImmediatelyWhenPushNotRequested() async throws {
      let (manager, suiteName) = try makeNotificationManager(masterPushEnabled: false)
      defer { cleanup(manager: manager, suiteName: suiteName) }

      let clock = ContinuousClock()
      let start = clock.now
      let ready = await BackgroundTaskReadiness.waitForPushRegistration(
        on: manager,
        timeout: .seconds(8)
      )

      #expect(!ready)
      #expect(start.duration(to: clock.now) < .seconds(1))
    }

    @Test("Returns false immediately for terminal unavailable push states")
    func returnsFalseImmediatelyForUnavailableStates() async throws {
      let cases: [UnavailableCase] = [
        UnavailableCase(status: .disabled, enabled: false, authStatus: .authorized),
        UnavailableCase(status: .permissionDenied, enabled: false, authStatus: .denied),
        UnavailableCase(status: .waitingForPermission, enabled: false, authStatus: .notDetermined),
        UnavailableCase(status: .unknown, enabled: false, authStatus: .notDetermined),
        UnavailableCase(
          status: .registrationFailed(TestError.registrationFailed),
          enabled: true,
          authStatus: .authorized
        )
      ]

      for unavailable in cases {
        let (manager, suiteName) = try makeNotificationManager()
        defer { cleanup(manager: manager, suiteName: suiteName) }
        manager.setPushReadinessForTesting(
          status: unavailable.status,
          notificationsEnabled: unavailable.enabled,
          systemAuthorizationStatus: unavailable.authStatus
        )

        let clock = ContinuousClock()
        let start = clock.now
        let ready = await BackgroundTaskReadiness.waitForPushRegistration(
          on: manager,
          timeout: .seconds(8)
        )

        #expect(!ready)
        #expect(start.duration(to: clock.now) < .seconds(1))
      }
    }

    @Test("Waits through cold-launch pending state and returns true on registration")
    func waitsThroughPendingUntilRegistered() async throws {
      let (manager, suiteName) = try makeNotificationManager()
      defer { cleanup(manager: manager, suiteName: suiteName) }
      #expect(manager.backgroundPushReadiness == .pending)

      let transition = Task { @MainActor in
        try await Task.sleep(for: .milliseconds(200))
        manager.setPushReadinessForTesting(
          status: .registered,
          notificationsEnabled: true,
          systemAuthorizationStatus: .authorized
        )
      }
      defer { transition.cancel() }

      let ready = await BackgroundTaskReadiness.waitForPushRegistration(
        on: manager,
        timeout: .seconds(8)
      )

      #expect(ready)
    }

    @Test("Exits early when pending transitions to permissionDenied or disabled")
    func exitsEarlyWhenPendingBecomesUnavailable() async throws {
      let terminalStates: [(NotificationManager.NotificationStatus, UNAuthorizationStatus)] = [
        (.permissionDenied, .denied),
        (.disabled, .authorized)
      ]

      for (terminalStatus, authStatus) in terminalStates {
        let (manager, suiteName) = try makeNotificationManager()
        defer { cleanup(manager: manager, suiteName: suiteName) }
        #expect(manager.backgroundPushReadiness == .pending)

        let transition = Task { @MainActor in
          try await Task.sleep(for: .milliseconds(150))
          manager.setPushReadinessForTesting(
            status: terminalStatus,
            notificationsEnabled: false,
            systemAuthorizationStatus: authStatus
          )
        }
        defer { transition.cancel() }

        let clock = ContinuousClock()
        let start = clock.now
        let ready = await BackgroundTaskReadiness.waitForPushRegistration(
          on: manager,
          timeout: .seconds(8)
        )

        #expect(!ready)
        #expect(start.duration(to: clock.now) < .seconds(2))
      }
    }

    @Test("Stops waiting promptly and returns false when cancelled while pending")
    func stopsWaitingWhenCancelledWhilePending() async throws {
      let (manager, suiteName) = try makeNotificationManager()
      defer { cleanup(manager: manager, suiteName: suiteName) }
      #expect(manager.backgroundPushReadiness == .pending)

      let clock = ContinuousClock()
      let start = clock.now
      let wait = Task { @MainActor in
        await BackgroundTaskReadiness.waitForPushRegistration(
          on: manager,
          timeout: .seconds(8)
        )
      }
      try await Task.sleep(for: .milliseconds(100))
      wait.cancel()
      let ready = await wait.value

      #expect(!ready)
      #expect(start.duration(to: clock.now) < .seconds(2))
    }

    private func makeNotificationManager(
      accountDID: String? = "did:plc:pushreadiness",
      masterPushEnabled: Bool = true
    ) throws -> (manager: NotificationManager, suiteName: String) {
      let suiteName = "BackgroundPushReadinessTests-\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: suiteName))
      if let accountDID, !masterPushEnabled {
        defaults.set(false, forKey: "masterPushNotificationsEnabled_\(accountDID)")
      }
      let manager = NotificationManager(
        notificationDefaults: defaults,
        accountDIDProvider: { accountDID },
        seedsDebugWidgetData: false
      )
      return (manager, suiteName)
    }

    private func cleanup(manager: NotificationManager, suiteName: String) {
      manager.clearPushReadinessOverrideForTesting()
      UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }
  }
#endif
