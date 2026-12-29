import CatbirdShared
import Foundation
import UserNotifications
import WidgetKit

extension NotificationManager {
  /// Injectable test seam for checking whether App Lock blocks notification widget exports.
  nonisolated(unsafe) static var isAppLockEnabledOverride: (() -> Bool)?

  /// Reads the saved preference, which any thread may, so publishing needs no actor.
  static func isAppLockBlockingWidgetExport(
    preferenceStore: AppLockPreferenceStore = .shared
  ) -> Bool {
    if let override = isAppLockEnabledOverride {
      return override()
    }
    return preferenceStore.isEnabled()
  }

  /// Checks whether notification widget exports are allowed; when App Lock is enabled,
  /// purges any existing `notificationWidgetData` snapshot and returns `false`.
  func allowNotificationWidgetExport(
    sharedDefaults: UserDefaults? = AppGroupConstants.sharedDefaults
  ) -> Bool {
    guard !Self.isAppLockBlockingWidgetExport() else {
      Self.purgeNotificationWidgetData(sharedDefaults: sharedDefaults, reloadTimelines: true)
      return false
    }
    return true
  }

  /// Combines App Lock export gating with the publication throttle check.
  func shouldPublishWidgetUnreadCount(_ count: Int, now: Date) -> Bool {
    allowNotificationWidgetExport()
      && NotificationWidgetPublication.shared.shouldPublish(count, now: now)
  }

  /// Removes `notificationWidgetData` from App Group defaults, resets publication throttle state,
  /// and optionally reloads `CatbirdNotificationWidget` timelines.
  static func purgeNotificationWidgetData(
    sharedDefaults: UserDefaults? = AppGroupConstants.sharedDefaults,
    reloadTimelines: Bool = true
  ) {
    sharedDefaults?.removeObject(forKey: AppGroupConstants.UserDefaultsKeys.notificationWidgetData)
    NotificationWidgetPublication.shared.reset()
    if reloadTimelines {
      WidgetCenter.shared.reloadTimelines(ofKind: "CatbirdNotificationWidget")
    }
  }

  /// Whether message text and sender names must stay off screen: App Lock is on and the
  /// app is locked, or has been away long enough to lock.
  @MainActor
  static func hidesMessageContent(appLock: AppLockCoordinator) -> Bool {
    appLock.isEnabled && !appLock.isUnlockedNow()
  }

  /// Fails closed to the push as it arrived when message content must stay hidden.
  /// Returns whether it answered `completionHandler`.
  @MainActor
  func presentGenericBannerIfLocked(
    appLock: AppLockCoordinator,
    _ completionHandler: (UNNotificationPresentationOptions) -> Void
  ) -> Bool {
    guard Self.hidesMessageContent(appLock: appLock) else { return false }
    completionHandler([.banner, .sound])
    return true
  }
}

extension DeferredNotificationTapQueue {
  /// Handles notification tap payloads arriving while App Lock withholds content or
  /// while cold-launch authentication is still in flight.
  /// Returns `true` when the tap was handled (deferred for replay or dropped while
  /// signed out), or `false` when an account state is ready to handle it immediately.
  @discardableResult
  func handlePreReadyNotificationTap(
    userInfo: [AnyHashable: Any],
    lifecycle: AppLifecycle,
    shouldWithholdContent: Bool
  ) -> Bool {
    if shouldWithholdContent {
      enqueue(userInfo: userInfo)
      return true
    }

    switch lifecycle {
    case .launching:
      enqueue(userInfo: userInfo)
      return true
    case .unauthenticated:
      return true
    case .authenticated, .deactivated, .takendown:
      return false
    }
  }
}
