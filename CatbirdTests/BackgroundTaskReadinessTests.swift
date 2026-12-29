#if os(iOS)
  import Foundation
  import Petrel
  import Testing
  import UserNotifications
  @testable import Catbird

  @Suite("Background task launch readiness")
  @MainActor
  struct BackgroundTaskReadinessTests {
    @Test("Returns the account restored while a cold launch is still in progress")
    func returnsStateRestoredDuringWait() async throws {
      let manager = AppStateManager.isolatedForTesting()
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let state = AppState(userDID: "did:plc:coldlaunch", client: client)

      let restore = Task { @MainActor in
        try await Task.sleep(for: .milliseconds(200))
        manager.setLifecycleForTesting(.authenticated(state))
      }
      defer { restore.cancel() }

      let restored = await BackgroundTaskReadiness.restoredAppState(
        from: manager,
        timeout: .seconds(10)
      )

      #expect(restored === state)
    }

    @Test("Returns nil promptly when nobody is signed in")
    func returnsNilWhenSignedOut() async {
      let manager = AppStateManager.isolatedForTesting()
      manager.setLifecycleForTesting(.unauthenticated)

      let clock = ContinuousClock()
      let start = clock.now
      let restored = await BackgroundTaskReadiness.restoredAppState(
        from: manager,
        timeout: .seconds(30)
      )

      #expect(restored == nil)
      #expect(start.duration(to: clock.now) < .seconds(10))
    }

    @Test("Gives up after the timeout when the launch never finishes")
    func returnsNilAfterTimeout() async {
      let manager = AppStateManager.isolatedForTesting()

      let clock = ContinuousClock()
      let start = clock.now
      let restored = await BackgroundTaskReadiness.restoredAppState(
        from: manager,
        timeout: .milliseconds(300)
      )

      #expect(restored == nil)
      #expect(start.duration(to: clock.now) >= .milliseconds(300))
    }

    @Test("Stops waiting as soon as the background task is cancelled")
    func stopsWaitingWhenCancelled() async throws {
      let manager = AppStateManager.isolatedForTesting()

      let clock = ContinuousClock()
      let start = clock.now
      let wait = Task { @MainActor in
        await BackgroundTaskReadiness.restoredAppState(from: manager, timeout: .seconds(30))
      }
      try await Task.sleep(for: .milliseconds(100))
      wait.cancel()
      let restored = await wait.value

      #expect(restored == nil)
      #expect(start.duration(to: clock.now) < .seconds(10))
    }

    @Test("Waits for a condition to become true and reports a timeout as false")
    func waitUntilFollowsTheCondition() async throws {
      var isReady = false
      let flip = Task { @MainActor in
        try await Task.sleep(for: .milliseconds(200))
        isReady = true
      }
      defer { flip.cancel() }

      let becameReady = await BackgroundTaskReadiness.waitUntil(timeout: .seconds(10)) { isReady }
      #expect(becameReady)

      let neverReady = await BackgroundTaskReadiness.waitUntil(timeout: .milliseconds(200)) { false }
      #expect(!neverReady)
    }

    @Test("A cold launch keeps the retry task while any account has a queued post")
    func retrySchedulingDuringLaunchConsidersEveryAccount() async throws {
      let directory = try makeQueueDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let outbox = makeOutbox(in: directory)

      // Nothing queued: a launch still in progress has nothing to retry.
      #expect(!BGTaskSchedulerManager.shouldSchedule(lifecycle: .launching, outbox: outbox))

      await enqueueAlicePost(in: outbox)

      // The saved account is not restored yet, so the queued post must keep the task alive.
      #expect(BGTaskSchedulerManager.shouldSchedule(lifecycle: .launching, outbox: outbox))
      // Once sign-in is known to be absent there is no account to post as.
      #expect(!BGTaskSchedulerManager.shouldSchedule(lifecycle: .unauthenticated, outbox: outbox))
    }

    @Test("A background drain waits for the first age lookup, then publishes")
    func drainWaitsForFirstAgeLookup() async throws {
      let directory = try makeQueueDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let outbox = makeOutbox(in: directory)
      await enqueueAlicePost(in: outbox)

      let checker = AgeAccessControlledChecker()
      let access = PlatformAgeAccess(checker: checker)
      access.startPreflight()
      await checker.waitForCalls(1)

      var publishCount = 0
      let drain = Task { @MainActor in
        await BGTaskSchedulerManager.drainWhenPublishingAllowed(
          ageAccess: access,
          timeout: .seconds(10)
        ) {
          await outbox.processAll(
            accountDID: "did:plc:alice",
            maxItems: 1,
            publish: { _ in
              try access.require(.generalContent)
              publishCount += 1
            },
            cleanupMedia: { _ in }
          )
        }
      }
      try await Task.sleep(for: .milliseconds(300))

      // Publishing now would fail the age requirement and pause the post for good.
      #expect(publishCount == 0)
      #expect(outbox.items.first?.status == .pending)

      await checker.resolve(1, with: .none)
      let didDrain = await drain.value

      #expect(didDrain)
      #expect(publishCount == 1)
      #expect(outbox.items.isEmpty)
    }

    @Test("A background drain leaves the post queued while a required age check is unanswered")
    func drainLeavesPostQueuedWithoutAgeBand() async throws {
      let directory = try makeQueueDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let outbox = makeOutbox(in: directory)
      await enqueueAlicePost(in: outbox)

      let checker = AgeAccessControlledChecker()
      let access = PlatformAgeAccess(checker: checker)
      let lookup = await ageAccessJoinedRefresh(access)
      await checker.waitForCalls(1)
      await checker.resolve(1, with: PlatformAgeSignal(requirement: .ageCheckRequired))
      await lookup.value

      var drainCount = 0
      let didDrain = await BGTaskSchedulerManager.drainWhenPublishingAllowed(
        ageAccess: access,
        timeout: .milliseconds(300)
      ) {
        drainCount += 1
        await outbox.processAll(
          accountDID: "did:plc:alice",
          maxItems: 1,
          publish: { _ in try access.require(.generalContent) },
          cleanupMedia: { _ in }
        )
      }

      #expect(!didDrain)
      #expect(drainCount == 0)
      #expect(outbox.items.first?.status == .pending)
      #expect(
        BGTaskSchedulerManager.shouldSchedule(activeAccountDID: "did:plc:alice", outbox: outbox))
    }

    private func makeQueueDirectory() throws -> URL {
      let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("BackgroundTaskReadinessTests-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      return directory
    }

    private func makeOutbox(in directory: URL) -> ComposerOutbox {
      ComposerOutbox(
        queueURL: directory.appendingPathComponent("composer_outbox.json"),
        feedbackHandler: {}
      )
    }

    private func enqueueAlicePost(in outbox: ComposerOutbox) async {
      var entry = ThreadEntry()
      entry.text = "Alice retryable post"
      _ = await outbox.enqueue(
        draft: PostComposerDraft(
          postText: entry.text,
          mediaItems: [],
          videoItem: nil,
          selectedGif: nil,
          selectedLanguages: [],
          selectedLabels: [],
          outlineTags: [],
          threadEntries: [CodableThreadEntry(from: entry, parentPost: nil, quotedPost: nil)],
          isThreadMode: false,
          currentThreadIndex: 0,
          parentPostURI: nil,
          quotedPostURI: nil
        ),
        accountDID: "did:plc:alice",
        recordKeys: ["3lalice0000001"]
      )
    }
  }

  @Suite("Background push readiness")
  @MainActor
  struct BackgroundPushReadinessTests {
    private enum TestError: Error {
      case registrationFailed
    }

    @Test("Returns true immediately when push is registered and enabled")
    func returnsTrueImmediatelyWhenRegistered() async throws {
      let (manager, suiteName) = try makeNotificationManager()
      defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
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
      defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

      let clock = ContinuousClock()
      let start = clock.now
      let ready = await BackgroundTaskReadiness.waitForPushRegistration(
        on: manager,
        timeout: .seconds(8)
      )

      #expect(!ready)
      #expect(start.duration(to: clock.now) < .seconds(1))
    }

    private struct UnavailableCase {
      let status: NotificationManager.NotificationStatus
      let enabled: Bool
      let authStatus: UNAuthorizationStatus?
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
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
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
      defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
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
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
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

    private func makeNotificationManager(
      accountDID: String? = "did:plc:pushreadiness",
      masterPushEnabled: Bool = true
    ) throws -> (manager: NotificationManager, suiteName: String) {
      let suiteName = "BackgroundTaskReadinessTests-\(UUID().uuidString)"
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
  }
#endif
