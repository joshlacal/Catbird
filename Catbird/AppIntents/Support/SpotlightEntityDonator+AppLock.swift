import Foundation

extension SpotlightEntityDonator {
  /// Task-local test seam for checking whether App Lock blocks Spotlight donations.
  @TaskLocal static var isAppLockEnabledOverride: (@Sendable () -> Bool)?

  @MainActor
  static func isAppLockBlockingExport() -> Bool {
    if let override = isAppLockEnabledOverride {
      return override()
    }
    return AppLockPreferenceStore.shared.isEnabled() || AppStateManager.shared.appLock.isEnabled
  }
}
