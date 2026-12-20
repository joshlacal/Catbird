import Foundation
import os

/// Marks a local cache file or directory as excluded from iCloud and local
/// backups and, on iOS, protected until first unlock. `completeUntilFirstUserAuthentication`
/// rather than `complete` so the notification service extension can still read
/// shared caches while the device is locked.
enum LocalCacheFileProtection {
  static func protect(_ url: URL, logger: Logger) {
    var target = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    do {
      try target.setResourceValues(values)
    } catch {
      logger.debug("Could not exclude \(url.lastPathComponent, privacy: .public) from backup: \(error.localizedDescription, privacy: .public)")
    }
    #if os(iOS)
    do {
      try FileManager.default.setAttributes(
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
        ofItemAtPath: url.path
      )
    } catch {
      logger.debug("Could not apply file protection to \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
    #endif
  }

  /// Whether `url` is currently excluded from backups.
  static func isExcludedFromBackup(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) == true
  }
}
