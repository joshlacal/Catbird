import Foundation
import WidgetKit

extension AppStateManager {
  /// Syncs initial lock routing state, purges exported surfaces if App Lock is already on,
  /// and subscribes to enabled-state transitions.
  func configureAppLockEnabledObserver() {
    syncAppLockRoutingState()
    if appLock.isEnabled {
      purgeExportedSurfacesForAppLock()
    }
    _ = appLock.addEnabledStateObserver { [weak self] enabled in
      guard let self else { return }
      if enabled {
        self.purgeExportedSurfacesForAppLock()
      } else {
        WidgetCenter.shared.reloadAllTimelines()
      }
    }
  }

  /// Purges App Group widget snapshots, notification unread count, and CoreSpotlight / entity
  /// caches whenever App Lock is enabled, then reloads widget timelines.
  func purgeExportedSurfacesForAppLock() {
    FeedWidgetDataProvider.shared.purgeForAppLock()
    NotificationManager.purgeNotificationWidgetData(reloadTimelines: false)
    Task {
      await SpotlightEntityDonator.shared.removeAll()
    }
    WidgetCenter.shared.reloadAllTimelines()
  }
}
