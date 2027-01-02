import Foundation
import OSLog

#if os(iOS)
  import BackgroundTasks
  import UIKit
  enum ChatBackgroundRefreshManager {
    private static let taskIdentifier = "blue.catbird.chat.refresh"
    private static let logger = Logger(subsystem: "blue.catbird", category: "ChatBackgroundRefresh")
    private static var didRegister = false
    private static var lastScheduleTime: Date?

    @MainActor
    static func registerIfNeeded() {
      guard !didRegister else {
        logger.debug("Chat BGTask already registered")
        return
      }

      guard
        let identifiers = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String],
        identifiers.contains(taskIdentifier)
      else {
        logger.error("Missing chat BGTask identifier in Info.plist")
        return
      }

      BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
        guard let refreshTask = task as? BGAppRefreshTask else {
          logger.error("Received unexpected task type: \(type(of: task))")
          task.setTaskCompleted(success: false)
          return
        }
        handle(task: refreshTask)
      }

      didRegister = true
      logger.info("Registered chat background refresh task")
    }
    @MainActor
    static func cancel() {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
    }

    @MainActor
    static func schedule() {
      if !didRegister {
        logger.info("Lazily registering chat BGTask before scheduling")
        registerIfNeeded()
      }

      let now = Date()
      if let lastSubmission = lastScheduleTime, now.timeIntervalSince(lastSubmission) < 60 {
        logger.debug("Skipping chat BGTask reschedule due to throttle window")
        return
      }

      lastScheduleTime = now

      let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
      request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)

      do {
        try BGTaskScheduler.shared.submit(request)
        logger.debug("Scheduled chat background refresh task")
      } catch {
        logger.error("Failed to submit chat BGTask: \(error.localizedDescription)")
      }
    }

    private static func handle(task: BGAppRefreshTask) {
      logger.info("Chat BGTask started")

      // While running in background, ensure GRDB connections are resumed for the duration
      // of this task, and re-suspended once it completes to avoid 0xdead10cc termination.
      GRDBSuspensionCoordinator.beginBackgroundWork(reason: "Chat BGTask \(taskIdentifier)")

      // RAII background task assertion — auto-released on scope exit
      let bgTask = CatbirdBackgroundTask(name: "BGTask-\(taskIdentifier)")

      Task { @MainActor in
        schedule()
      }

      let refreshWork = Task<Bool, Never> {
        await performRefresh()
      }

      task.expirationHandler = {
        logger.warning("Chat BGTask expired")
        refreshWork.cancel()
      }

      Task {
        let success = await refreshWork.value
        GRDBSuspensionCoordinator.endBackgroundWork(reason: "Chat BGTask \(taskIdentifier)")
        bgTask.end()
        task.setTaskCompleted(success: success)
      }
    }

    @MainActor
    static func performRefresh(
      from appStateManager: AppStateManager? = nil,
      restoreTimeout: Duration = .seconds(15),
      pushTimeout: Duration = .seconds(8),
      checkUnreadNotifications: (@MainActor (NotificationManager) async -> Void)? = nil
    ) async -> Bool {
      let manager = appStateManager ?? .shared
      let activeState = await BackgroundTaskReadiness.restoredAppState(
        from: manager,
        timeout: restoreTimeout
      )
      if Task.isCancelled { return false }

      guard let appState = activeState else {
        if manager.lifecycle == .launching {
          logger.warning("Deferring chat refresh - cold launch restore still in progress")
          return false
        }
        logger.info("Skipping chat refresh - user not authenticated")
        return true
      }

      guard appState.isAuthenticated else {
        logger.info("Skipping chat refresh - user not authenticated")
        return true
      }

      // After a cold launch, push registration can finish shortly after the account.
      let pushReady = await BackgroundTaskReadiness.waitForPushRegistration(
        on: appState.notificationManager,
        timeout: pushTimeout
      )

      // P186: In-memory chat conversations are discarded on background task completion;
      // only persistable state (notifications/badges) is updated in background.
      if Task.isCancelled { return false }
      guard pushReady else {
        logger.info("Skipping chat refresh - push notifications not ready")
        return true
      }

      if let checkUnreadNotifications {
        await checkUnreadNotifications(appState.notificationManager)
      } else {
        await appState.notificationManager.checkUnreadNotifications()
      }

      if Task.isCancelled { return false }
      logger.info("Chat BGTask finished successfully")
      return true
    }
  }
#endif
