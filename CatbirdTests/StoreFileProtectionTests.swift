import Foundation
import OSLog
import SwiftData
import Testing

@testable import Catbird

@Suite("Store file protection and upgrade migration", .serialized)
struct StoreFileProtectionTests {
  private let logger = Logger(subsystem: "blue.catbird", category: "StoreFileProtectionTests")

  private func makeTempDirectory(_ name: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func expectProtected(_ url: URL) throws {
    #expect(LocalCacheFileProtection.isExcludedFromBackup(url))
    #if os(iOS)
      let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
      #if targetEnvironment(simulator)
        // Some simulator volumes omit protection metadata even for an explicitly protected file.
        if attributes[.protectionKey] == nil {
          let control = FileManager.default.temporaryDirectory
            .appendingPathComponent("protection-control-\(UUID().uuidString)")
          defer { try? FileManager.default.removeItem(at: control) }
          try Data("control".utf8).write(
            to: control,
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
          )
          let controlAttributes = try FileManager.default.attributesOfItem(atPath: control.path)
          #expect(controlAttributes[.protectionKey] == nil)
          return
        }
      #endif
      let protection = attributes[.protectionKey] as? FileProtectionType
      #expect(protection == .completeUntilFirstUserAuthentication)
    #endif
  }

  @Test("LocalCacheFileProtection.protectRecursively marks directories, nested subdirectories, hidden dirs, and files")
  func protectRecursivelyCoversNestedTreeAndHiddenExternalStorage() throws {
    let root = try makeTempDirectory("RecursiveProtect")
    defer { try? FileManager.default.removeItem(at: root) }

    let nestedDir = root.appendingPathComponent("nested", isDirectory: true)
    let hiddenSupportDir =
      root
      .appendingPathComponent(".Catbird_SUPPORT", isDirectory: true)
      .appendingPathComponent("_EXTERNAL_DATA", isDirectory: true)
    try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: hiddenSupportDir, withIntermediateDirectories: true)

    let storeFile = root.appendingPathComponent("Catbird.store")
    let walFile = root.appendingPathComponent("Catbird.store-wal")
    let shmFile = root.appendingPathComponent("Catbird.store-shm")
    let nestedFile = nestedDir.appendingPathComponent("item.dat")
    let externalBlob = hiddenSupportDir.appendingPathComponent("blob-001")

    for file in [storeFile, walFile, shmFile, nestedFile, externalBlob] {
      try Data("payload".utf8).write(to: file)
      #expect(!LocalCacheFileProtection.isExcludedFromBackup(file))
    }

    let succeeded = LocalCacheFileProtection.protectRecursively(root, logger: logger)
    #expect(succeeded)

    for url in [root, nestedDir, hiddenSupportDir, storeFile, walFile, shmFile, nestedFile, externalBlob] {
      try expectProtected(url)
    }
  }

  @Test("CatbirdSwiftDataStore.makeContainer(at:) and makeContainer(locations:) protect store files and directories")
  func makeContainerProtectsStoreFiles() throws {
    let root = try makeTempDirectory("SwiftDataMakeContainer")
    defer { try? FileManager.default.removeItem(at: root) }

    let directDir = root.appendingPathComponent("direct", isDirectory: true)
    try FileManager.default.createDirectory(at: directDir, withIntermediateDirectories: true)
    let directStoreURL = directDir.appendingPathComponent("Catbird.store")
    _ = try CatbirdSwiftDataStore.makeContainer(at: directStoreURL)

    try expectProtected(directDir)
    try expectProtected(directStoreURL)

    let locationsRoot = root.appendingPathComponent("locations", isDirectory: true)
    let storeDir = locationsRoot.appendingPathComponent("swiftdata", isDirectory: true)
    let suiteName = "StoreFileProtectionTests.makeContainer.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let locations = CatbirdSwiftDataStore.RecoveryLocations(
      storeDirectory: storeDir,
      legacyDirectory: nil,
      additionalDatabaseDirectories: [],
      defaults: defaults
    )
    _ = try CatbirdSwiftDataStore.makeContainer(locations: locations)

    try expectProtected(storeDir)
    let storeURL = try #require(locations.storeURL)
    try expectProtected(storeURL)
  }

  @Test("CatbirdSwiftDataStore.quarantineSwiftDataStore protects quarantine directory and moved files")
  func quarantineProtectsQuarantinedFiles() throws {
    let root = try makeTempDirectory("SwiftDataQuarantine")
    defer { try? FileManager.default.removeItem(at: root) }

    let storeDir = root.appendingPathComponent("swiftdata", isDirectory: true)
    try FileManager.default.createDirectory(at: storeDir, withIntermediateDirectories: true)
    try Data("store".utf8).write(to: storeDir.appendingPathComponent("Catbird.store"))
    try Data("wal".utf8).write(to: storeDir.appendingPathComponent("Catbird.store-wal"))

    let suiteName = "StoreFileProtectionTests.quarantine.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let locations = CatbirdSwiftDataStore.RecoveryLocations(
      storeDirectory: storeDir,
      legacyDirectory: nil,
      additionalDatabaseDirectories: [],
      defaults: defaults
    )

    CatbirdSwiftDataStore.quarantineSwiftDataStore(
      reason: "test_corruption",
      locations: locations,
      now: Date(timeIntervalSince1970: 1_700_000_000)
    )

    let quarantineRoot = try #require(locations.quarantineDirectory)
    try expectProtected(quarantineRoot)

    let entries = try FileManager.default.contentsOfDirectory(
      at: quarantineRoot,
      includingPropertiesForKeys: nil
    )
    let quarantineDir = try #require(entries.first)
    try expectProtected(quarantineDir)
    try expectProtected(quarantineDir.appendingPathComponent("Catbird.store"))
    try expectProtected(quarantineDir.appendingPathComponent("Catbird.store-wal"))
    try expectProtected(quarantineDir.appendingPathComponent("metadata.json"))
  }

  @Test("CatbirdSwiftDataStore.migrateSwiftDataFromAppGroup protects migrated directory and files")
  func appGroupMigrationProtectsMigratedStore() throws {
    let root = try makeTempDirectory("SwiftDataAppGroupMigration")
    defer { try? FileManager.default.removeItem(at: root) }

    let legacyDir = root.appendingPathComponent("legacy-swiftdata", isDirectory: true)
    let newDir = root.appendingPathComponent("private-swiftdata", isDirectory: true)
    try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
    try Data("legacy-store".utf8).write(to: legacyDir.appendingPathComponent("Catbird.store"))
    try Data("legacy-wal".utf8).write(to: legacyDir.appendingPathComponent("Catbird.store-wal"))

    let suiteName = "StoreFileProtectionTests.migrate.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let locations = CatbirdSwiftDataStore.RecoveryLocations(
      storeDirectory: newDir,
      legacyDirectory: legacyDir,
      additionalDatabaseDirectories: [],
      defaults: defaults
    )

    CatbirdSwiftDataStore.migrateSwiftDataFromAppGroup(locations: locations)

    try expectProtected(newDir)
    try expectProtected(newDir.appendingPathComponent("Catbird.store"))
    try expectProtected(newDir.appendingPathComponent("Catbird.store-wal"))
  }

  @Test("BackupFileIOActor.writeAndHashBackup marks backup directory and CAR file as excluded from backup")
  func backupWriteProtectsDirectoryAndCarFile() async throws {
    let root = try makeTempDirectory("BackupProtection")
    defer { try? FileManager.default.removeItem(at: root) }

    let backupsDir = root.appendingPathComponent("Backups", isDirectory: true)
    let actor = BackupFileIOActor()
    let result = try await actor.writeAndHashBackup(
      data: Data("car-archive-bytes".utf8),
      toDirectory: backupsDir,
      filename: "backup-alice-test.car"
    )

    try expectProtected(backupsDir)
    try expectProtected(result.fileURL)
  }

  @Test("LocalStoreFileProtectionMigration retroactively protects existing stores once and records completion")
  func upgradeMigrationProtectsExistingStoresOnce() throws {
    let root = try makeTempDirectory("UpgradeProtectionMigration")
    defer { try? FileManager.default.removeItem(at: root) }

    let swiftDataDir = root.appendingPathComponent("swiftdata", isDirectory: true)
    let quarantineDir = root.appendingPathComponent("quarantine/2026-01-01_reason", isDirectory: true)
    let backupsDir = root.appendingPathComponent("Backups", isDirectory: true)
    for dir in [swiftDataDir, quarantineDir, backupsDir] {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    let storeFile = swiftDataDir.appendingPathComponent("Catbird.store")
    let quarantinedFile = quarantineDir.appendingPathComponent("Catbird.store")
    let carFile = backupsDir.appendingPathComponent("backup-existing.car")
    for file in [storeFile, quarantinedFile, carFile] {
      try Data("pre-existing".utf8).write(to: file)
      #expect(!LocalCacheFileProtection.isExcludedFromBackup(file))
    }

    let suiteName = "StoreFileProtectionTests.upgrade.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    LocalStoreFileProtectionMigration.runIfNeeded(
      swiftDataDirectory: swiftDataDir,
      quarantineDirectory: root.appendingPathComponent("quarantine", isDirectory: true),
      backupsDirectory: backupsDir,
      defaults: defaults
    )

    #expect(defaults.bool(forKey: LocalStoreFileProtectionMigration.completedDefaultsKey))
    for url in [swiftDataDir, storeFile, quarantineDir, quarantinedFile, backupsDir, carFile] {
      try expectProtected(url)
    }

    // Subsequent runs short-circuit once completion is recorded.
    let laterFile = backupsDir.appendingPathComponent("later-unprotected.car")
    try Data("later".utf8).write(to: laterFile)
    #expect(!LocalCacheFileProtection.isExcludedFromBackup(laterFile))

    LocalStoreFileProtectionMigration.runIfNeeded(
      swiftDataDirectory: swiftDataDir,
      quarantineDirectory: root.appendingPathComponent("quarantine", isDirectory: true),
      backupsDirectory: backupsDir,
      defaults: defaults
    )
    #expect(!LocalCacheFileProtection.isExcludedFromBackup(laterFile))
  }
}
