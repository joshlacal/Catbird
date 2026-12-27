import CatbirdShared
import Foundation
import WidgetKit

extension NotificationManager {
  /// Injectable test seam for checking whether App Lock blocks notification widget exports.
  @MainActor
  static var isAppLockEnabledOverride: (() -> Bool)?

  @MainActor
  static func isAppLockBlockingWidgetExport() -> Bool {
    if let override = isAppLockEnabledOverride {
      return override()
    }
    return AppLockPreferenceStore.shared.isEnabled() || AppStateManager.shared.appLock.isEnabled
  }

  /// Checks whether notification widget exports are allowed; when App Lock is enabled,
  /// purges any existing `notificationWidgetData` snapshot and returns `false`.
  @MainActor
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
  @MainActor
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
}
