import Foundation
import os

/// Marks a local cache file or directory as excluded from iCloud and local
/// backups and, on iOS, protected until first unlock. `completeUntilFirstUserAuthentication`
/// rather than `complete` so the notification service extension can still read
/// shared caches while the device is locked.
enum LocalCacheFileProtection {
  static func protect(_ url: URL, logger: Logger) {
    _ = applyProtection(to: url, logger: logger)
  }

  /// Recursively marks `url` and, when `url` is a directory, all existing
  /// subdirectories and files inside it (including hidden directories such as
  /// SwiftData external-storage folders and SQLite `-wal`/`-shm` sidecars) as
  /// excluded from backups and protected until first unlock on iOS.
  ///
  /// Returns `true` when `url` does not exist or every item was protected
  /// without error.
  @discardableResult
  static func protectRecursively(_ url: URL, logger: Logger) -> Bool {
    let fileManager = FileManager.default
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
      return true
    }

    var allSucceeded = applyProtection(to: url, logger: logger)
    guard isDirectory.boolValue else {
      return allSucceeded
    }

    guard
      let enumerator = fileManager.enumerator(
        at: url,
        includingPropertiesForKeys: nil,
        options: []
      )
    else {
      logger.debug(
        "Could not enumerate \(url.lastPathComponent, privacy: .public) for file protection"
      )
      return false
    }

    for case let childURL as URL in enumerator where !applyProtection(to: childURL, logger: logger) {
      allSucceeded = false
    }

    return allSucceeded
  }

  /// Whether `url` is currently excluded from backups.
  static func isExcludedFromBackup(_ url: URL) -> Bool {
    var refreshed = url
    refreshed.removeAllCachedResourceValues()
    return (try? refreshed.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) == true
  }

  private static func applyProtection(to url: URL, logger: Logger) -> Bool {
    var target = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    var succeeded = true
    do {
      try target.setResourceValues(values)
    } catch {
      succeeded = false
      let name = url.lastPathComponent
      let reason = error.localizedDescription
      logger.debug("Could not exclude \(name, privacy: .public) from backup: \(reason, privacy: .public)")
    }
    #if os(iOS)
      do {
        try FileManager.default.setAttributes(
          [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
          ofItemAtPath: url.path
        )
      } catch {
        succeeded = false
        let name = url.lastPathComponent
        let reason = error.localizedDescription
        logger.debug("Could not apply file protection to \(name, privacy: .public): \(reason, privacy: .public)")
      }
    #endif
    return succeeded
  }
}
