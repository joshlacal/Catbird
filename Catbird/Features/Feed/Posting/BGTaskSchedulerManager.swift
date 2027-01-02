import Foundation
import os

#if os(iOS)
  import BackgroundTasks
  import UIKit

  enum BGTaskSchedulerManager {
    static let taskIdentifier = "blue.catbird.posting.retry"
    private static let logger = Logger(subsystem: "blue.catbird", category: "BGTasks")
    private static var didRegister = false
    private static var lastScheduleTime: Date?

    @MainActor
    static func registerIfNeeded() {
      // Simple guard - called from main thread during app init
      guard !didRegister else {
        logger.debug("BGTask registration skipped - already registered")
        return
      }

      // Validate Info.plist configuration to avoid runtime assertion
      guard
        let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String],
        permitted.contains(taskIdentifier)
      else {
        logger.error("BGTask not permitted – missing \(taskIdentifier) in BGTaskSchedulerPermittedIdentifiers")
        return
      }

      logger.info("Attempting BGTask registration for identifier: \(taskIdentifier)")

      // Register at app init as recommended by Apple - must be before app finishes launching
      // The register method asserts on failure, no try/catch needed
      BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
        guard let refreshTask = task as? BGAppRefreshTask else {
          logger.error("BGTask handler called with unexpected task type: \(type(of: task))")
          task.setTaskCompleted(success: false)
          return
        }
        handle(task: refreshTask)
      }

      didRegister = true
      logger.info("BGTask registration completed for identifier: \(taskIdentifier)")
    }
    @MainActor
    static func cancel() {
      lastScheduleTime = nil
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
    }

    /// Whether a retry task is worth keeping for the app's current lifecycle.
    @MainActor
    static func shouldSchedule(outbox: ComposerOutbox = .shared) -> Bool {
      shouldSchedule(lifecycle: AppStateManager.shared.lifecycle, outbox: outbox)
    }

    /// Whether the specified authenticated account currently has retryable outbox items.
    @MainActor
    static func shouldSchedule(
      activeAccountDID: String?,
      outbox: ComposerOutbox = .shared
    ) -> Bool {
      guard let activeAccountDID, !activeAccountDID.isEmpty else {
        return false
      }
      return outbox.hasRetryableItems(for: activeAccountDID)
    }

    /// Whether a retry task is worth keeping for `lifecycle`.
    ///
    /// While the launch is still restoring the account nobody can tell whose posts are
    /// active, so a queued post from any account keeps the task.
    @MainActor
    static func shouldSchedule(lifecycle: AppLifecycle, outbox: ComposerOutbox) -> Bool {
      if case .launching = lifecycle {
        return outbox.hasRetryableItems
      }
      return shouldSchedule(activeAccountDID: lifecycle.userDID, outbox: outbox)
    }

    @MainActor
    static func schedule() {
      schedule(outbox: .shared)
    }

    @MainActor
    static func schedule(
      outbox: ComposerOutbox,
      lifecycleProvider: @MainActor @escaping () -> AppLifecycle = { AppStateManager.shared.lifecycle },
      submitRequest: @MainActor @escaping () -> Void = { submitRetryRequest() },
      cancelRequest: @MainActor @escaping () -> Void = { cancel() }
    ) {
      guard outbox.isLoaded else {
        Task { @MainActor in
          await outbox.ensureLoaded()
          applyScheduleDecision(
            lifecycle: lifecycleProvider(),
            outbox: outbox,
            submitRequest: submitRequest,
            cancelRequest: cancelRequest
          )
        }
        return
      }
      applyScheduleDecision(
        lifecycle: lifecycleProvider(),
        outbox: outbox,
        submitRequest: submitRequest,
        cancelRequest: cancelRequest
      )
    }

    @MainActor
    private static func applyScheduleDecision(
      lifecycle: AppLifecycle,
      outbox: ComposerOutbox,
      submitRequest: @MainActor () -> Void,
      cancelRequest: @MainActor () -> Void
    ) {
      if shouldSchedule(lifecycle: lifecycle, outbox: outbox) {
        submitRequest()
      } else {
        cancelRequest()
        logger.debug("BGTask not scheduled: no retryable outbox items")
      }
    }

    @MainActor
    private static func submitRetryRequest() {
      // Only schedule if we successfully registered
      if !didRegister {
        logger.info("BGTask scheduling - lazily registering task")
        registerIfNeeded()
      }
      // Throttle scheduling to avoid too frequent submissions
      let now = Date()
      if let lastTime = lastScheduleTime, now.timeIntervalSince(lastTime) < 60 {
        logger.debug("BGTask scheduling throttled - last scheduled \(Int(now.timeIntervalSince(lastTime)))s ago")
        return
      }

      lastScheduleTime = now

      let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
      request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)

      do {
        try BGTaskScheduler.shared.submit(request)
        logger.debug("BGTask scheduled successfully")
      } catch {
        logger.error("BGTask submit failed: \(error.localizedDescription)")
      }
    }

    @MainActor
    @discardableResult
    static func schedule(
      activeAccountDID: String?,
      outbox: ComposerOutbox,
      submitRequest: () -> Void,
      cancelRequest: () -> Void
    ) -> Bool {
      guard shouldSchedule(activeAccountDID: activeAccountDID, outbox: outbox) else {
        cancelRequest()
        logger.debug("BGTask not scheduled: active account has no retryable outbox items")
        return false
      }
      submitRequest()
      return true
    }

    /// Runs `drain` once the account's age gate allows publishing, and reports whether it ran.
    /// A cold launch has no age answer yet, and publishing without one fails with a terminal
    /// error that pauses the queued post, so an unanswered gate leaves the queue untouched.
    @MainActor
    static func drainWhenPublishingAllowed(
      ageAccess: PlatformAgeAccess,
      timeout: Duration = .seconds(8),
      drain: @MainActor () async -> Void
    ) async -> Bool {
      let isAllowed = await BackgroundTaskReadiness.waitUntil(timeout: timeout) {
        ageAccess.allows(.generalContent)
      }
      // The wait succeeds at once on an open gate, even when the task has already expired.
      guard isAllowed, !Task.isCancelled else { return false }
      await drain()
      return true
    }

    private static func handle(task: BGAppRefreshTask) {
      logger.info("BGTask started: \(task.identifier)")

      // While running in background, ensure GRDB connections are resumed for the duration
      // of this task, and re-suspended once it completes to avoid 0xdead10cc termination.
      GRDBSuspensionCoordinator.beginBackgroundWork(reason: "Posting BGTask \(taskIdentifier)")

      // RAII background task assertion — auto-released on scope exit.
      let bgTask = CatbirdBackgroundTask(name: "BGTask-\(taskIdentifier)")

      // Process outbox items with bounded work and cancellation support.
      let retryWork = Task<Bool, Never> {
        guard let activeState = await BackgroundTaskReadiness.restoredAppState() else {
          logger.warning("BGTask - no active state available")
          return false
        }
        if Task.isCancelled { return false }

        await ComposerOutbox.shared.ensureLoaded()
        if Task.isCancelled { return false }

        // Signal-style background defense: keep batches small while backgrounded.
        let didDrain = await drainWhenPublishingAllowed(ageAccess: activeState.ageAccess) {
          await ComposerOutbox.shared.processAll(appState: activeState, maxItems: 1)
        }
        guard didDrain else {
          logger.info("BGTask - cannot publish yet; leaving queued posts pending")
          return false
        }
        if Task.isCancelled { return false }

        logger.info("BGTask completed successfully")
        return true
      }

      task.expirationHandler = {
        logger.warning("BGTask expired before completion; canceling retry work")
        retryWork.cancel()
      }

      Task {
        let success = await retryWork.value
        // Ensure outbox hydration and any pending disk writes complete before rescheduling
        // and handing control back to the system.
        await ComposerOutbox.shared.flushPersistence()
        // Decided after the work, when the account is restored and the queue is current:
        // keep a next run only while retryable items remain (P186/P314).
        await MainActor.run {
          schedule()
        }
        GRDBSuspensionCoordinator.endBackgroundWork(reason: "Posting BGTask \(taskIdentifier)")
        bgTask.end()
        task.setTaskCompleted(success: success)
      }
    }
  }
#endif
