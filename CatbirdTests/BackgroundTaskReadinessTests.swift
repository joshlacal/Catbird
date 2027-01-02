#if os(iOS)
  import Foundation
  import Petrel
  import Testing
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

    @Test("Scheduling before outbox disk hydration finishes waits instead of canceling queued posts")
    func scheduleWaitsForUnhydratedOutboxOnColdLaunch() async throws {
      let directory = try makeQueueDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }

      let writer = makeOutbox(in: directory)
      await enqueueAlicePost(in: writer)
      #expect(await writer.flushPersistence())

      let coldOutbox = makeOutbox(in: directory)
      var submitCount = 0
      var cancelCount = 0

      BGTaskSchedulerManager.schedule(
        outbox: coldOutbox,
        lifecycleProvider: { .launching },
        submitRequest: { submitCount += 1 },
        cancelRequest: { cancelCount += 1 }
      )

      let settled = await BackgroundTaskReadiness.waitUntil(timeout: .seconds(5)) {
        submitCount + cancelCount > 0
      }

      #expect(settled)
      #expect(submitCount == 1)
      #expect(cancelCount == 0)
    }

    @Test("Chat background refresh waits for cold-launch account restore and runs unread check")
    func chatRefreshWaitsForColdLaunchRestore() async throws {
      let manager = AppStateManager.isolatedForTesting()
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      let state = AppState(userDID: "did:plc:chatcold", client: client)
      state.notificationManager.setPushReadinessForTesting(
        status: .registered,
        notificationsEnabled: true
      )

      let restore = Task { @MainActor in
        try await Task.sleep(for: .milliseconds(150))
        manager.setLifecycleForTesting(.authenticated(state))
      }
      defer { restore.cancel() }

      var unreadChecks = 0
      let succeeded = await ChatBackgroundRefreshManager.performRefresh(
        from: manager,
        restoreTimeout: .seconds(5),
        pushTimeout: .seconds(2),
        checkUnreadNotifications: { _ in unreadChecks += 1 }
      )

      #expect(succeeded)
      #expect(unreadChecks == 1)
    }

    @Test("Chat and cache background refreshes report failure when cold-launch restore times out")
    func backgroundRefreshesReportFailureOnLaunchRestoreTimeout() async {
      let manager = AppStateManager.isolatedForTesting()

      let chatSucceeded = await ChatBackgroundRefreshManager.performRefresh(
        from: manager,
        restoreTimeout: .milliseconds(150),
        pushTimeout: .milliseconds(100)
      )
      let cacheSucceeded = await BackgroundCacheRefreshManager.performRefresh(
        from: manager,
        restoreTimeout: .milliseconds(150),
        pushTimeout: .milliseconds(100)
      )

      #expect(!chatSucceeded)
      #expect(!cacheSucceeded)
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
#endif
