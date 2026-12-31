#if os(iOS)
  import Foundation
  import Petrel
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
      let (manager, suiteName) = try makeNotificationManager(pushEnabled: false)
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

    @Test("Cache refresh with registrationFailed returns without waiting and still runs unread check")
    func cacheRefreshRunsUnreadCheckWithoutWaitingWhenRegistrationFailed() async {
      let (appStateManager, state) = await makeAuthenticatedManager(userDID: "did:plc:cacherefresh")
      defer { state.notificationManager.clearPushReadinessOverrideForTesting() }
      state.notificationManager.setPushReadinessForTesting(
        status: .registrationFailed(TestError.registrationFailed),
        notificationsEnabled: true,
        systemAuthorizationStatus: .authorized
      )

      var unreadCheckCount = 0
      var checkedManager: NotificationManager?
      let clock = ContinuousClock()
      let start = clock.now
      let success = await BackgroundCacheRefreshManager.performRefresh(
        from: appStateManager,
        pushTimeout: .seconds(8)
      ) { manager in
        unreadCheckCount += 1
        checkedManager = manager
      }

      #expect(success)
      #expect(unreadCheckCount == 1)
      #expect(checkedManager === state.notificationManager)
      #expect(start.duration(to: clock.now) < .seconds(1))

      state.notificationManager.setPushReadinessForTesting(
        status: .registrationFailed(TestError.registrationFailed),
        notificationsEnabled: false,
        systemAuthorizationStatus: .authorized
      )
      let disabledStart = clock.now
      let disabledSuccess = await BackgroundCacheRefreshManager.performRefresh(
        from: appStateManager,
        pushTimeout: .seconds(8)
      ) { _ in
        unreadCheckCount += 1
      }

      #expect(disabledSuccess)
      #expect(unreadCheckCount == 1)
      #expect(disabledStart.duration(to: clock.now) < .seconds(1))
    }

    @Test("Cache refresh stops without running unread check when cancelled")
    func cacheRefreshStopsWhenCancelled() async throws {
      let (appStateManager, state) = await makeAuthenticatedManager(userDID: "did:plc:cacherefreshcancel")
      defer { state.notificationManager.clearPushReadinessOverrideForTesting() }

      state.notificationManager.setPushReadinessForTesting(
        status: .unknown,
        notificationsEnabled: true,
        systemAuthorizationStatus: nil
      )
      let clock = ContinuousClock()
      let pendingStart = clock.now
      let pendingRefresh = startCacheRefreshTask(from: appStateManager)
      try await Task.sleep(for: .milliseconds(100))
      pendingRefresh.cancel()
      let (pendingSuccess, pendingUnreadChecks) = await pendingRefresh.value

      #expect(!pendingSuccess)
      #expect(pendingUnreadChecks == 0)
      #expect(pendingStart.duration(to: clock.now) < .seconds(2))

      state.notificationManager.setPushReadinessForTesting(
        status: .registrationFailed(TestError.registrationFailed),
        notificationsEnabled: true,
        systemAuthorizationStatus: .authorized
      )
      let failedRefresh = startCacheRefreshTask(from: appStateManager)
      failedRefresh.cancel()
      let (failedSuccess, failedUnreadChecks) = await failedRefresh.value

      #expect(!failedSuccess)
      #expect(failedUnreadChecks == 0)
    }

    private func makeAuthenticatedManager(
      userDID: String
    ) async -> (manager: AppStateManager, state: AppState) {
      let manager = AppStateManager.isolatedForTesting()
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let state = AppState(userDID: userDID, client: client)
      manager.setLifecycleForTesting(.authenticated(state))
      return (manager, state)
    }

    private func startCacheRefreshTask(
      from appStateManager: AppStateManager
    ) -> Task<(Bool, Int), Never> {
      Task { @MainActor in
        var unreadCheckCount = 0
        let success = await BackgroundCacheRefreshManager.performRefresh(
          from: appStateManager,
          pushTimeout: .seconds(8)
        ) { _ in
          unreadCheckCount += 1
        }
        return (success, unreadCheckCount)
      }
    }

    private func makeNotificationManager(
      accountDID: String? = "did:plc:pushreadiness",
      pushEnabled: Bool = true
    ) throws -> (manager: NotificationManager, suiteName: String) {
      let suiteName = "BackgroundPushReadinessTests-\(UUID().uuidString)"
      let defaults = try #require(UserDefaults(suiteName: suiteName))
      if let accountDID, !pushEnabled {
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
