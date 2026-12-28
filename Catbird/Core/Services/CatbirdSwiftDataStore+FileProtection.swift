import Foundation
import OSLog

extension CatbirdSwiftDataStore {
  private static let fileProtectionLogger = Logger(
    subsystem: "blue.catbird",
    category: "CatbirdSwiftDataStore"
  )

  // periphery:ignore - called by CatbirdSwiftDataStore.makeContainer(at:), a test entry point.
  /// Applies backup exclusion and iOS file protection to a specific SwiftData
  /// store file, its parent directory, SQLite `-wal`/`-shm` sidecars, and any
  /// SwiftData external-storage support directory.
  static func protectStoreFiles(at storeURL: URL) {
    let fileManager = FileManager.default
    let parentDirectory = storeURL.deletingLastPathComponent()
    if fileManager.fileExists(atPath: parentDirectory.path) {
      LocalCacheFileProtection.protect(parentDirectory, logger: fileProtectionLogger)
    }
    if fileManager.fileExists(atPath: storeURL.path) {
      LocalCacheFileProtection.protect(storeURL, logger: fileProtectionLogger)
    }
    for suffix in ["-wal", "-shm"] {
      let sidecarURL = URL(fileURLWithPath: storeURL.path + suffix)
      if fileManager.fileExists(atPath: sidecarURL.path) {
        LocalCacheFileProtection.protect(sidecarURL, logger: fileProtectionLogger)
      }
    }
    let supportDirectoryName = ".\(storeURL.deletingPathExtension().lastPathComponent)_SUPPORT"
    let supportDirectory = parentDirectory.appendingPathComponent(
      supportDirectoryName,
      isDirectory: true
    )
    if fileManager.fileExists(atPath: supportDirectory.path) {
      LocalCacheFileProtection.protectRecursively(supportDirectory, logger: fileProtectionLogger)
    }
  }

  /// Recursively protects an entire SwiftData or quarantine directory tree.
  static func protectDirectoryTree(_ directory: URL) {
    LocalCacheFileProtection.protectRecursively(directory, logger: fileProtectionLogger)
  }

  /// Protects a single directory inode (such as the quarantine root folder).
  static func protectDirectory(_ directory: URL) {
    LocalCacheFileProtection.protect(directory, logger: fileProtectionLogger)
  }
}
