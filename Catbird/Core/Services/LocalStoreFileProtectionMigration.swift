import Foundation
import OSLog

/// One-time upgrade migration that retroactively marks pre-existing SwiftData
/// stores, quarantine folders, and repository CAR backups as excluded from
/// iCloud and local device backups and protected until first unlock on iOS.
enum LocalStoreFileProtectionMigration {
  static let completedDefaultsKey = "localStoreFileProtectionMigrationV1"
  private static let logger = Logger(
    subsystem: "blue.catbird",
    category: "LocalStoreFileProtectionMigration"
  )

  static var defaultBackupsDirectory: URL? {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
      .appendingPathComponent("Backups", isDirectory: true)
  }

  static func runInBackground() {
    Task.detached(priority: .utility) {
      runIfNeeded()
    }
  }

  static func runIfNeeded(
    swiftDataDirectory: URL? = CatbirdSwiftDataStore.swiftDataStoreDirectory,
    quarantineDirectory: URL? = CatbirdSwiftDataStore.quarantineDirectory,
    backupsDirectory: URL? = defaultBackupsDirectory,
    defaults: UserDefaults = .standard
  ) {
    guard !defaults.bool(forKey: completedDefaultsKey) else { return }

    var allProtected = true
    for directory in [swiftDataDirectory, quarantineDirectory, backupsDirectory].compactMap({ $0 }) {
      if !LocalCacheFileProtection.protectRecursively(directory, logger: logger) {
        allProtected = false
      }
    }

    if allProtected {
      defaults.set(true, forKey: completedDefaultsKey)
    }
  }
}
