import Foundation
import SwiftData
import Petrel
import OSLog
import CryptoKit
import Darwin

/// Sendable result returned after writing and hashing a CAR backup off `@MainActor`.
struct BackupWriteResult: Sendable, Equatable {
  let fileURL: URL
  let fileSize: Int64
  let sha256Hex: String
}

/// Specific verification failures reported by `BackupFileIOActor`.
enum BackupVerificationFailure: Error, Equatable, Sendable {
  case fileNotFound
  case sizeMismatch(expected: Int64, actual: Int64)
  case hashMismatch
}

/// Dedicated background actor owning all backup filesystem and CryptoKit operations
/// so CAR writes, deletions, and chunked SHA-256 verification never block `@MainActor`.
actor BackupFileIOActor {
  static let defaultChunkSize = 256 * 1024 // 256 KiB
  private let logger = Logger(subsystem: "blue.catbird", category: "BackupFileIOActor")

  /// Reports whether the current execution is on the main thread (used by unit tests).
  func isRunningOnMainThread() -> Bool {
    pthread_main_np() != 0
  }

  /// Creates `directory` if needed, writes `data` atomically to `filename`,
  /// and computes the lowercase hex SHA-256 digest off `@MainActor`.
  func writeAndHashBackup(
    data: Data,
    toDirectory directory: URL,
    filename: String
  ) throws -> BackupWriteResult {
    try Task.checkCancellation()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    LocalCacheFileProtection.protect(directory, logger: logger)
    let fileURL = directory.appendingPathComponent(filename)
    try data.write(to: fileURL, options: [.atomic])
    LocalCacheFileProtection.protect(fileURL, logger: logger)
    try Task.checkCancellation()

    let digest = SHA256.hash(data: data)
    let hex = digest.map { String(format: "%02x", $0) }.joined()
    return BackupWriteResult(
      fileURL: fileURL,
      fileSize: Int64(data.count),
      sha256Hex: hex
    )
  }

  /// Verifies file existence, byte size, and streaming SHA-256 digest in bounded chunks.
  func verifyBackupFile(
    at fileURL: URL,
    expectedSize: Int64,
    expectedHash: String,
    chunkSize: Int = BackupFileIOActor.defaultChunkSize
  ) throws {
    try Task.checkCancellation()
    let fileManager = FileManager.default
    guard fileManager.fileExists(atPath: fileURL.path) else {
      throw BackupVerificationFailure.fileNotFound
    }

    let attributes = try fileManager.attributesOfItem(atPath: fileURL.path)
    let actualSize = (attributes[.size] as? NSNumber)?.int64Value ?? -1
    guard actualSize == expectedSize else {
      throw BackupVerificationFailure.sizeMismatch(expected: expectedSize, actual: actualSize)
    }

    let handle = try FileHandle(forReadingFrom: fileURL)
    defer { try? handle.close() }

    let effectiveChunkSize = max(1, chunkSize)
    var hasher = SHA256()
    while true {
      try Task.checkCancellation()
      guard let chunk = try handle.read(upToCount: effectiveChunkSize), !chunk.isEmpty else {
        break
      }
      hasher.update(data: chunk)
    }

    let digest = hasher.finalize()
    let actualHash = digest.map { String(format: "%02x", $0) }.joined()
    guard actualHash == expectedHash else {
      throw BackupVerificationFailure.hashMismatch
    }
  }

  /// Removes a backup file on disk if it exists. Returns `true` when a file was deleted.
  func removeBackupFile(at fileURL: URL) throws -> Bool {
    try Task.checkCancellation()
    let fileManager = FileManager.default
    guard fileManager.fileExists(atPath: fileURL.path) else {
      return false
    }
    try fileManager.removeItem(at: fileURL)
    return true
  }
}

/// Manages local backup operations for user data.
/// Initialized per-account with a specific userDID and ATProtoClient.
@Observable
final class BackupManager {

  // MARK: - Properties

  private let logger = Logger(subsystem: "blue.catbird", category: "BackupManager")

  /// The user DID this manager operates on
  let userDID: String

  /// The AT Protocol client for fetching repository data
  private let client: ATProtoClient

  /// The model container for SwiftData operations
  private let modelContainer: ModelContainer

  /// Actor for thread-safe backup record persistence
  private let backupActor: BackupModelActor

  /// Background actor for CAR file writes, deletions, and streaming SHA-256 verification
  private let fileIOActor = BackupFileIOActor()

  /// Optional repository parsing service for auto-parse after backup
  private weak var repositoryParsingService: RepositoryParsingService?

  /// Current backup operation status
  var isBackingUp = false

  /// Progress of current backup (0.0 - 1.0)
  var backupProgress: Double = 0.0

  /// Current backup status message
  var backupStatusMessage: String = ""

  /// Error from last backup attempt
  var lastBackupError: String?

  // MARK: - Initialization

  init(userDID: String, client: ATProtoClient, modelContainer: ModelContainer) {
    self.userDID = userDID
    self.client = client
    self.modelContainer = modelContainer
    self.backupActor = BackupModelActor(modelContainer: modelContainer)
    logger.info("BackupManager initialized for user: \(userDID)")
  }

  /// Set the repository parsing service for auto-parse after backup
  func setRepositoryParsingService(_ service: RepositoryParsingService) {
    self.repositoryParsingService = service
  }

  // MARK: - Public API

  /// Creates a manual backup for the current user
  @MainActor
  func createManualBackup(userHandle: String) async throws -> BackupRecord {
    logger.info("Creating manual backup for user: \(userHandle)")

    guard !isBackingUp else {
      throw BackupError.backupInProgress
    }

    let config = try await getBackupConfiguration()
    if !config.canCreateNewBackup {
      throw BackupError.tooSoonForNewBackup
    }

    return try await performBackup(
      userHandle: userHandle,
      isAutomatic: false
    )
  }

  /// Checks configuration and performs an automatic backup if the interval has elapsed
  @MainActor
  func checkAndPerformAutoBackupIfNeeded(userHandle: String? = nil) async {
    guard !isBackingUp else {
      logger.debug("Skipping automatic backup check because a backup is already in progress")
      return
    }
    do {
      let config = try await getBackupConfiguration()
      guard !isBackingUp,
            config.autoBackupEnabled,
            config.needsAutomaticBackup,
            config.canCreateNewBackup else {
        return
      }

      let handle = userHandle ?? userDID
      logger.info("Auto-backup interval elapsed, performing backup for user: \(handle)")
      _ = try await performBackup(
        userHandle: handle,
        isAutomatic: true
      )
    } catch {
      logger.error("Automatic backup failed: \(error.localizedDescription)")
    }
  }

  /// Gets all backup records for this user
  func getBackupRecords() async throws -> [BackupRecord] {
    let records = try await backupActor.fetchBackupRecords(for: userDID)
    logger.info("Fetched \(records.count) backup records for user: \(self.userDID)")
    return records
  }

  /// Gets backup configuration for this user
  func getBackupConfiguration() async throws -> BackupConfiguration {
    return try await backupActor.getBackupConfiguration(for: userDID)
  }

  /// Updates backup configuration
  func updateBackupConfiguration(_ config: BackupConfiguration) async throws {
    try await backupActor.updateBackupConfiguration(config)
    logger.info("Backup configuration updated for user: \(config.userDID)")
  }

  /// Deletes a backup record and its file
  func deleteBackup(_ record: BackupRecord) async throws {
    let fileURL = record.fullFileURL
    if try await fileIOActor.removeBackupFile(at: fileURL) {
      logger.debug("Deleted backup file: \(fileURL.path)")
    }

    try await backupActor.deleteBackupRecord(record.id)

    logger.info("Deleted backup record: \(record.id)")
  }

  /// Verifies the integrity of a backup
  @MainActor
  func verifyBackupIntegrity(_ record: BackupRecord) async throws {
    logger.info("Verifying backup integrity: \(record.id)")

    record.status = .verifying

    let fileURL = record.fullFileURL
    let expectedSize = record.fileSize
    let expectedHash = record.carDataHash

    do {
      try await fileIOActor.verifyBackupFile(
        at: fileURL,
        expectedSize: expectedSize,
        expectedHash: expectedHash
      )
    } catch BackupVerificationFailure.fileNotFound {
      record.status = .corrupted
      record.isIntegrityValid = false
      record.errorMessage = "Backup file not found"
      throw BackupError.backupFileNotFound
    } catch BackupVerificationFailure.sizeMismatch {
      record.status = .corrupted
      record.isIntegrityValid = false
      record.errorMessage = "File size mismatch"
      throw BackupError.integrityCheckFailed
    } catch BackupVerificationFailure.hashMismatch {
      record.status = .corrupted
      record.isIntegrityValid = false
      record.errorMessage = "Hash verification failed"
      throw BackupError.integrityCheckFailed
    }

    record.status = .verified
    record.lastVerifiedDate = Date()
    record.isIntegrityValid = true
    record.errorMessage = nil

    logger.info("Backup integrity verified successfully: \(record.id)")
  }

  /// Cleans up old backups based on configuration
  func cleanupOldBackups() async throws {
    let config = try await getBackupConfiguration()
    let records = try await getBackupRecords()

    let recordsToDelete = Array(records.dropFirst(config.maxBackupsToKeep))

    for record in recordsToDelete {
      try await deleteBackup(record)
    }

    if !recordsToDelete.isEmpty {
      logger.info("Cleaned up \(recordsToDelete.count) old backups for user: \(self.userDID)")
    }
  }

  // MARK: - Private Methods

  @MainActor
  private func performBackup(
    userHandle: String,
    isAutomatic: Bool
  ) async throws -> BackupRecord {
    logger.info("performBackup started for user: \(userHandle) (\(self.userDID))")

    isBackingUp = true
    backupProgress = 0.0
    backupStatusMessage = String(localized: "Starting backup...", comment: "Progress status when starting a local repository backup.")
    lastBackupError = nil

    defer {
      isBackingUp = false
      backupProgress = 0.0
      backupStatusMessage = ""
    }

    do {
      let backupsDir = getBackupsDirectory()

      backupProgress = 0.1
      backupStatusMessage = String(localized: "Fetching repository data...", comment: "Progress status while downloading repository CAR data.")

      // Fetch repository data
      let (responseCode, repoData) = try await client.com.atproto.sync.getRepo(
        input: .init(did: DID(didString: userDID), since: nil)
      )

      guard responseCode == 200, let data = repoData else {
        throw BackupError.repositoryFetchFailed
      }

      backupProgress = 0.5
      backupStatusMessage = String(localized: "Processing backup data...", comment: "Progress status while writing downloaded repository CAR file.")

      // Generate filename and write/hash CAR data off @MainActor
      let timestamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
      let filename = "backup-\(userHandle)-\(timestamp).car"
      let carData = data.data
      let writeResult = try await fileIOActor.writeAndHashBackup(
        data: carData,
        toDirectory: backupsDir,
        filename: filename
      )

      backupProgress = 0.8
      backupStatusMessage = String(localized: "Creating backup record...", comment: "Progress status while saving backup metadata.")

      // Create backup record
      let record = BackupRecord(
        userDID: userDID,
        userHandle: userHandle,
        filePath: "Backups/\(filename)",
        fileSize: writeResult.fileSize,
        carDataHash: writeResult.sha256Hex,
        status: .completed,
        repositorySize: writeResult.fileSize
      )

      // Save via actor for thread safety
      try await backupActor.saveBackupRecord(record)
      logger.info("Backup record saved successfully: \(record.id)")

      backupProgress = 0.9
      backupStatusMessage = String(localized: "Finalizing backup...", comment: "Progress status while verifying and cleaning up backups.")

      // Record when this backup finished. Manual and automatic backups both count, so the
      // schedule and the minimum-interval check always see the most recent backup.
      do {
        let config = try await getBackupConfiguration()
        config.lastAutoBackupDate = Date()
        try await backupActor.updateBackupConfiguration(config)
      }

      // Verify integrity if configured
      let config = try await getBackupConfiguration()
      if config.verifyIntegrityAfterBackup {
        try await verifyBackupIntegrity(record)
      }

      // Clean up old backups
      try await cleanupOldBackups()

      // Auto-parse repository if enabled
      if config.autoParseAfterBackup ?? true {
        await triggerRepositoryParsing(for: record)
      }

      backupProgress = 1.0
      backupStatusMessage = String(localized: "Backup completed successfully", comment: "Completion status after creating a repository backup.")

      logger.info("Backup completed successfully: \(record.id)")

      // Post notification that backup was created
      NotificationCenter.default.post(
        name: NSNotification.Name("BackupCreated"),
        object: nil,
        userInfo: ["backupID": record.id, "userDID": userDID]
      )

      return record

    } catch {
      lastBackupError = UserFacingError.message(
        for: error,
        action: String(
          localized: "back up your account", comment: "Action phrase when creating an account backup fails")
      )
      logger.error("Backup failed: \(error.localizedDescription)")
      throw error
    }
  }

  private func getBackupsDirectory() -> URL {
    let documentsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    return documentsPath.appendingPathComponent("Backups")
  }

  // MARK: - Repository Parsing Integration

  /// Triggers repository parsing for a backup record
  @MainActor
  private func triggerRepositoryParsing(for backupRecord: BackupRecord) async {
    guard let repositoryParsingService = repositoryParsingService else {
      logger.info("Repository parsing service not available - skipping auto-parse")
      return
    }

    logger.info("Auto-triggering repository parsing for backup \(backupRecord.id)")

    do {
      let repositoryRecord = try await repositoryParsingService.startRepositoryParsing(for: backupRecord)
      logger.info("Repository parsing completed successfully: \(repositoryRecord.id)")

    } catch {
      logger.error("Repository parsing failed: \(error.localizedDescription)")
      // Don't propagate the error - backup was successful even if parsing failed
    }
  }
}

// MARK: - Backup Errors

enum BackupError: LocalizedError {
  case modelContextNotAvailable
  case backupInProgress
  case tooSoonForNewBackup
  case repositoryFetchFailed
  case backupFileNotFound
  case integrityCheckFailed
  case invalidUserDID
  case invalidCarData

  var errorDescription: String? {
    switch self {
    case .modelContextNotAvailable:
      return String(localized: "Database not available for backup operations", comment: "Backup error description.")
    case .backupInProgress:
      return String(localized: "A backup is already in progress", comment: "Backup error description.")
    case .tooSoonForNewBackup:
      return String(localized: "Please wait before creating another backup", comment: "Backup error description.")
    case .repositoryFetchFailed:
      return String(localized: "Failed to fetch repository data from server", comment: "Backup error description.")
    case .backupFileNotFound:
      return String(localized: "Backup file not found on disk", comment: "Backup error description.")
    case .integrityCheckFailed:
      return String(localized: "Backup integrity verification failed", comment: "Backup error description.")
    case .invalidUserDID:
      return String(localized: "Invalid user identifier", comment: "Backup error description.")
    case .invalidCarData:
      return String(localized: "Invalid CAR file data", comment: "Backup error description.")
    }
  }
}
