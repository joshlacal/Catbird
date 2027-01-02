//
//  BackgroundCacheRefreshManager.swift
//  Catbird
//
//  Created by Claude on 10/31/25.
//

import Foundation
import OSLog
import Petrel
import SwiftData

#if os(iOS)
  import BackgroundTasks
  import UIKit
  enum BackgroundCacheRefreshManager {
    private static let taskIdentifier = "blue.catbird.cache.refresh"
    private static let logger = Logger(subsystem: "blue.catbird", category: "BackgroundCacheRefresh")
    private static var didRegister = false
    private static var lastScheduleTime: Date?

    @MainActor
    static func registerIfNeeded() {
      guard !didRegister else {
        logger.debug("Cache BGTask already registered")
        return
      }

      guard
        let identifiers = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String],
        identifiers.contains(taskIdentifier)
      else {
        logger.error("Missing cache BGTask identifier in Info.plist")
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
      logger.info("Registered cache background refresh task")
    }
    @MainActor
    static func cancel() {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
    }

    @MainActor
    static func schedule() {

      if !didRegister {
        logger.info("Lazily registering cache BGTask before scheduling")
        registerIfNeeded()
      }

      let now = Date()
      if let lastSubmission = lastScheduleTime, now.timeIntervalSince(lastSubmission) < 60 {
        logger.debug("Skipping cache BGTask reschedule due to throttle window")
        return
      }

      lastScheduleTime = now

      let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
      // Run every 30 minutes for cache updates
      request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)

      do {
        try BGTaskScheduler.shared.submit(request)
        logger.debug("Scheduled cache background refresh task")
      } catch {
        logger.error("Failed to submit cache BGTask: \(error.localizedDescription)")
      }
    }

    private static func handle(task: BGAppRefreshTask) {
      logger.info("Cache BGTask started")

      // While running in background, ensure GRDB connections are resumed for the duration
      // of this task, and re-suspended once it completes to avoid 0xdead10cc termination.
      GRDBSuspensionCoordinator.beginBackgroundWork(reason: "Cache BGTask \(taskIdentifier)")

      // RAII background task assertion — auto-released on scope exit
      let bgTask = CatbirdBackgroundTask(name: "BGTask-\(taskIdentifier)")

      // Schedule next refresh
      Task { @MainActor in
        schedule()
      }

      let refreshWork = Task<Bool, Never> {
        await performRefresh()
      }

      task.expirationHandler = {
        logger.warning("Cache BGTask expired")
        refreshWork.cancel()
      }

      Task {
        let success = await refreshWork.value
        GRDBSuspensionCoordinator.endBackgroundWork(reason: "Cache BGTask \(taskIdentifier)")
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
      guard
        let context = await prepareRefreshContext(
          from: manager,
          restoreTimeout: restoreTimeout,
          pushTimeout: pushTimeout
        )
      else {
        return !Task.isCancelled && manager.lifecycle != .launching
      }

      // 1. Prefetch new notifications and cache posts
      if Task.isCancelled { return false }
      if let notificationManager = context.notificationManager,
        notificationManager.notificationsEnabledOverrideForTesting ?? context.notificationsEnabled
      {
        logger.debug("Prefetching notification content in background")
        if let checkUnreadNotifications {
          await checkUnreadNotifications(notificationManager)
        } else {
          await notificationManager.checkUnreadNotifications()
        }
        // NotificationManager.prefetchNotificationContent() already saves to cache
      }

      // Timeline and thread caches are not refreshed here: the app reads them from its
      // private SwiftData store, and writing SwiftData from a background task is what
      // previously caused 0xdead10cc terminations.

      if Task.isCancelled { return false }
      logger.info("Cache BGTask finished successfully")
      return true
    }

    @MainActor
    private static func prepareRefreshContext(
      from appStateManager: AppStateManager,
      restoreTimeout: Duration,
      pushTimeout: Duration
    ) async -> AppContext? {
      let restoredState = await BackgroundTaskReadiness.restoredAppState(
        from: appStateManager,
        timeout: restoreTimeout
      )
      if Task.isCancelled { return nil }

      guard let restoredState else {
        if appStateManager.lifecycle == .launching {
          logger.warning("Deferring cache refresh - cold launch restore still in progress")
        } else {
          logger.info("Skipping cache refresh - user not authenticated")
        }
        return nil
      }

      guard restoredState.isAuthenticated, !restoredState.userDID.isEmpty else {
        logger.info("Skipping cache refresh - user not authenticated")
        return nil
      }

      // After a cold launch, push registration can finish shortly after the account.
      _ = await BackgroundTaskReadiness.waitForPushRegistration(
        on: restoredState.notificationManager,
        timeout: pushTimeout
      )
      if Task.isCancelled { return nil }

      // Capture AppContext on main actor before starting background work
      let context = AppContext.from(restoredState)

      guard context.isValidForBackgroundWork else {
        logger.info("Skipping cache refresh - user not authenticated")
        return nil
      }

      return context
    }
  }
#endif
