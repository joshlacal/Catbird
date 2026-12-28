import CatbirdShared
import Foundation
import WidgetKit

extension FeedWidgetDataProvider {
  /// Injectable test seam for checking whether App Lock blocks widget exports.
  @MainActor
  static var isAppLockEnabledOverride: (() -> Bool)?

  /// Returns whether App Lock currently prevents exporting feed posts to widgets.
  @MainActor
  static func isAppLockBlockingExport() -> Bool {
    if let override = isAppLockEnabledOverride {
      return override()
    }
    return AppLockPreferenceStore.shared.isEnabled() || AppStateManager.shared.appLock.isEnabled
  }

  /// Purges all persisted feed widget snapshots from the App Group and reloads widget timelines.
  func purgeForAppLock() {
    clearExportedPosts()
    WidgetCenter.shared.reloadAllTimelines()
  }

  /// Removes every persisted feed widget snapshot key from `defaults`.
  static func removeExportedSnapshots(in defaults: UserDefaults?) {
    guard let defaults else { return }
    for key in defaults.dictionaryRepresentation().keys
    where key.hasPrefix("widgetData_") || key.hasPrefix(FeedWidgetConstants.feedDataKey) {
      defaults.removeObject(forKey: key)
    }
  }
}
