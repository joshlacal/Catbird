import Foundation
import SwiftData
import Petrel
import OSLog

// MARK: - Repository Parsing Service

/// Service that orchestrates parsing CAR backups into structured repository data.
///
/// The RepositoryParsingService orchestrates the parsing of CAR backup files
/// into structured SwiftData models, providing progress tracking, cancellation,
/// and comprehensive error handling.
///
/// **Safety Features:**
/// - Background processing to avoid blocking UI
/// - Progress tracking with cancellation support
/// - Automatic error recovery and retry logic
/// - Parsing status persistence
/// - Memory management for large CAR files
@Observable
final class RepositoryParsingService {

  // MARK: - Properties

  private let logger = Logger(subsystem: "blue.catbird", category: "RepositoryParsingService")
  private var modelContext: ModelContext?

  /// Current parsing operation
  var currentParsingOperation: ParsingOperation?

  /// Active parsing operations by backup ID
  private var activeOperations: [UUID: ParsingOperation] = [:]

  /// Parsing is always enabled (no longer gated behind experimental toggle)
  var experimentalParsingEnabled: Bool {
    get { true }
    set { }
  }

  // MARK: - Initialization

  init() {
    logger.debug("RepositoryParsingService initialized")
  }

  func configure(with modelContext: ModelContext) {
    self.modelContext = modelContext
    logger.debug("RepositoryParsingService configured with ModelContext")
  }

  // MARK: - Public API

  /// Start parsing a backup repository
  @MainActor
  func startRepositoryParsing(for backupRecord: BackupRecord) async throws -> RepositoryRecord {
    logger.info("Starting repository parsing for backup \(backupRecord.id.uuidString)")

    // Log memory baseline (no pre-parse rejection — streaming parser handles large files)
    let initialMemory = getCurrentMemoryUsage()
    logger.info("Initial memory usage: \(self.formatBytes(initialMemory))")

    // Check if already parsing this backup
    if activeOperations[backupRecord.id] != nil {
      throw RepositoryParsingError.parsingAlreadyInProgress
    }

    // Check if already parsed
    if let existingRepo = try getExistingRepositoryRecord(for: backupRecord.id) {
      logger.info("Repository already parsed, returning existing record")
      return existingRepo
    }

    // Verify backup file exists
    guard FileManager.default.fileExists(atPath: backupRecord.fullFileURL.path) else {
      throw RepositoryParsingError.backupFileNotFound
    }

    // Create parsing operation
    let operation = ParsingOperation(
      backupRecord: backupRecord,
      startTime: Date(),
      status: .starting
    )

    activeOperations[backupRecord.id] = operation
    currentParsingOperation = operation

    // Perform parsing synchronously to reduce memory pressure
    let backupID = backupRecord.id
    return try await withTaskCancellationHandler {
      return try await self.performRepositoryParsing(operation: operation)
    } onCancel: {
      Task { @MainActor [weak self] in
        await self?.cancelRepositoryParsing(for: backupID)
      }
    }
  }

  /// Cancel repository parsing operation
  @MainActor
  func cancelRepositoryParsing(for backupID: UUID) async {
    guard let operation = activeOperations[backupID] else { return }

    logger.info("Cancelling repository parsing for backup \(backupID.uuidString)")

    operation.status = .cancelled
    operation.endTime = Date()

    if let repoRecord = try? getRepositoryRecord(for: backupID) {
      repoRecord.parsingStatus = .cancelled
      try? modelContext?.save()
    }

    activeOperations.removeValue(forKey: backupID)

    if currentParsingOperation?.backupRecord.id == backupID {
      currentParsingOperation = nil
    }
  }

  /// Get repository record for a backup
  func getRepositoryRecord(for backupID: UUID) throws -> RepositoryRecord? {
    guard let modelContext = modelContext else {
      throw RepositoryParsingError.modelContextNotAvailable
    }

    let descriptor = FetchDescriptor<RepositoryRecord>(
      predicate: #Predicate { $0.backupRecordID == backupID }
    )

    return try modelContext.fetch(descriptor).first
  }

  /// Get all parsed posts for a repository
  func getParsedPosts(for repositoryID: UUID) throws -> [ParsedPost] {
    guard let modelContext = modelContext else {
      throw RepositoryParsingError.modelContextNotAvailable
    }

    let descriptor = FetchDescriptor<ParsedPost>(
      predicate: #Predicate { $0.repositoryRecordID == repositoryID },
      sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
    )

    return try modelContext.fetch(descriptor)
  }

  /// Get parsed profile for a repository
  func getParsedProfile(for repositoryID: UUID) throws -> ParsedProfile? {
    guard let modelContext = modelContext else {
      throw RepositoryParsingError.modelContextNotAvailable
    }

    let descriptor = FetchDescriptor<ParsedProfile>(
      predicate: #Predicate { $0.repositoryRecordID == repositoryID }
    )

    return try modelContext.fetch(descriptor).first
  }

  /// Get parsed connections for a repository
  func getParsedConnections(for repositoryID: UUID) throws -> [ParsedConnection] {
    guard let modelContext = modelContext else {
      throw RepositoryParsingError.modelContextNotAvailable
    }

    let descriptor = FetchDescriptor<ParsedConnection>(
      predicate: #Predicate { $0.repositoryRecordID == repositoryID },
      sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
    )

    return try modelContext.fetch(descriptor)
  }

  /// Debug function to inspect connection records and see if they contain post data
  func debugConnectionRecords(for repositoryID: UUID) throws -> [String] {
    guard let modelContext = modelContext else {
      throw RepositoryParsingError.modelContextNotAvailable
    }

    var descriptor = FetchDescriptor<ParsedConnection>(
      predicate: #Predicate { $0.repositoryRecordID == repositoryID },
      sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
    )
    descriptor.fetchLimit = 10

    let connections = try modelContext.fetch(descriptor)
    var debugInfo: [String] = []

    for (index, connection) in connections.enumerated() {
      let info = """
      Connection \(index):
        Type: \(connection.connectionType)
        Target: \(connection.targetUserDID)
        Record Key: \(connection.recordKey)
        Created: \(connection.createdAt)
        Parse Success: \(connection.parseSuccessful)
        Parse Error: \(connection.parseErrorMessage ?? "none")
      """
      debugInfo.append(info)
      logger.debug("Connection \(index): type=\(connection.connectionType), target=\(connection.targetUserDID.prefix(20))..., key=\(connection.recordKey.prefix(20))...")
    }

    return debugInfo
  }

  /// Get parsed media for a repository
  func getParsedMedia(for repositoryID: UUID) throws -> [ParsedMedia] {
    guard let modelContext = modelContext else {
      throw RepositoryParsingError.modelContextNotAvailable
    }

    let descriptor = FetchDescriptor<ParsedMedia>(
      predicate: #Predicate { $0.repositoryRecordID == repositoryID },
      sortBy: [SortDescriptor(\.discoveredAt, order: .reverse)]
    )

    return try modelContext.fetch(descriptor)
  }

  /// Get parsed unknown records for debugging
  func getParsedUnknownRecords(for repositoryID: UUID) throws -> [ParsedUnknownRecord] {
    guard let modelContext = modelContext else {
      throw RepositoryParsingError.modelContextNotAvailable
    }

    let descriptor = FetchDescriptor<ParsedUnknownRecord>(
      predicate: #Predicate { $0.repositoryRecordID == repositoryID },
      sortBy: [SortDescriptor(\.discoveredAt, order: .reverse)]
    )

    return try modelContext.fetch(descriptor)
  }

  /// Delete all parsed data for a repository
  func deleteRepositoryData(for repositoryID: UUID) throws {
    guard let modelContext = modelContext else {
      throw RepositoryParsingError.modelContextNotAvailable
    }

    let posts = try getParsedPosts(for: repositoryID)
    let profiles = try getParsedProfile(for: repositoryID).map { [$0] } ?? []
    let connections = try getParsedConnections(for: repositoryID)
    let media = try getParsedMedia(for: repositoryID)
    let unknownRecords = try getParsedUnknownRecords(for: repositoryID)

    for post in posts { modelContext.delete(post) }
    for profile in profiles { modelContext.delete(profile) }
    for connection in connections { modelContext.delete(connection) }
    for mediaItem in media { modelContext.delete(mediaItem) }
    for unknownRecord in unknownRecords { modelContext.delete(unknownRecord) }

    if let repoRecord = try getRepositoryRecord(for: repositoryID) {
      modelContext.delete(repoRecord)
    }

    try modelContext.save()

    logger.info("Deleted all parsed data for repository \(repositoryID.uuidString)")
  }

  /// Re-parse a repository
  @MainActor
  func reparseRepository(for backupRecord: BackupRecord) async throws -> RepositoryRecord {
    logger.info("Re-parsing repository for backup \(backupRecord.id.uuidString)")

    if let existingRepo = try getExistingRepositoryRecord(for: backupRecord.id) {
      try deleteRepositoryData(for: existingRepo.id)
    }

    return try await startRepositoryParsing(for: backupRecord)
  }

  // MARK: - Private Methods

  private func getExistingRepositoryRecord(for backupID: UUID) throws -> RepositoryRecord? {
    return try getRepositoryRecord(for: backupID)
  }

  private func performRepositoryParsing(operation: ParsingOperation) async throws -> RepositoryRecord {
    guard let modelContext = modelContext else {
      throw RepositoryParsingError.modelContextNotAvailable
    }

    let preParseMemory = getCurrentMemoryUsage()
    logger.info("Pre-parse memory usage: \(self.formatBytes(preParseMemory))")

    if preParseMemory > 800_000_000 { // 800MB — approaching iOS kill zone (~1.4GB)
      logger.error("Aborting: Memory usage too high before parsing: \(self.formatBytes(preParseMemory))")
      throw RepositoryParsingError.memoryLimitExceeded("Pre-parse memory too high: \(formatBytes(preParseMemory))")
    }

    do {
      await MainActor.run {
        operation.status = .readingCarFile
        operation.progress = 0.1
      }

      let fileURL = operation.backupRecord.fullFileURL
      let fileSize = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? 0

      await MainActor.run {
        operation.status = .parsingStructure
        operation.progress = 0.2
      }

      let repositoryRecord: RepositoryRecord

      logger.info("Using streaming parser for memory safety - File: \(ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file))")

      let batchContext = ModelContext(modelContext.container)
      batchContext.autosaveEnabled = false

      repositoryRecord = try await performEnhancedStreamingParsing(
        operation: operation,
        fileURL: fileURL,
        fileSize: fileSize,
        mainContext: modelContext,
        batchContext: batchContext
      )

      await MainActor.run {
        operation.status = .savingToDatabase
        operation.progress = 0.8
      }

      modelContext.insert(repositoryRecord)
      try modelContext.save()
      logger.info("Saved repository record to main context: \(repositoryRecord.userHandle)")

      await MainActor.run {
        operation.status = .completed
        operation.progress = 1.0
        operation.endTime = Date()
      }

      activeOperations.removeValue(forKey: operation.backupRecord.id)
      if currentParsingOperation?.backupRecord.id == operation.backupRecord.id {
        currentParsingOperation = nil
      }

      logger.info("Repository parsing completed successfully for backup \(operation.backupRecord.id.uuidString)")

      return repositoryRecord

    } catch {
      let userMessage = UserFacingError.message(
        for: error,
        action: String(localized: "parse this repository", comment: "Action phrase when parsing a CAR repository fails")
      )
      await MainActor.run {
        operation.status = .failed
        operation.errorMessage = userMessage
        operation.endTime = Date()
      }

      activeOperations.removeValue(forKey: operation.backupRecord.id)
      if currentParsingOperation?.backupRecord.id == operation.backupRecord.id {
        currentParsingOperation = nil
      }

      logger.error("Repository parsing failed: \(error.localizedDescription)")
      throw error
    }
  }

  /// Parse repository using ATProtoRepoParser (correct CAR + MST implementation)
  private func performEnhancedStreamingParsing(
    operation: ParsingOperation,
    fileURL: URL,
    fileSize: Int64,
    mainContext: ModelContext,
    batchContext: ModelContext
  ) async throws -> RepositoryRecord {

    let parser = ATProtoRepoParser()
    var recordsProcessed = 0
    var batchRecords = 0
    let BATCH_SIZE = 50
    let repoRecordID = UUID()

    let repositoryRecord = try parser.parseRepository(
      fileURL: fileURL,
      userDID: operation.backupRecord.userDID,
      userHandle: operation.backupRecord.userHandle,
      backupRecordID: operation.backupRecord.id,
      repositoryRecordID: repoRecordID,
      onProgress: { progress in
        Task { @MainActor in
          switch progress.phase {
          case .parsing:
            let total = max(progress.recordsProcessed, 1)
            operation.progress = 0.1 + (0.7 * Double(progress.recordsProcessed) / Double(total))
          case .complete:
            operation.progress = 0.8
          }
        }
      },
      onRecord: { [self] record in
        self.processATProtoRecord(record, repositoryRecordID: repoRecordID, modelContext: batchContext, userDID: operation.backupRecord.userDID)
        recordsProcessed += 1
        batchRecords += 1

        if batchRecords >= BATCH_SIZE {
          try batchContext.save()
          batchContext.autosaveEnabled = false
          batchContext.undoManager = nil
          batchRecords = 0

          if recordsProcessed % 200 == 0 {
            try mainContext.save()
            self.logger.debug("Saved batch to main context: \(recordsProcessed) records processed")
          }

          let memoryUsage = self.getCurrentMemoryUsage()
          if memoryUsage > 600_000_000 {
            self.logger.warning("High memory usage: \(self.formatBytes(memoryUsage)) - flushing batch context")
            try mainContext.save()
            batchContext.autosaveEnabled = false
            batchContext.undoManager = nil
          }
        }
      }
    )

    if batchRecords > 0 {
      try batchContext.save()
      batchContext.autosaveEnabled = false
      batchContext.undoManager = nil
    }

    repositoryRecord.parsingStatus = .completed

    logger.info("Parsing completed: \(recordsProcessed) records processed")
    return repositoryRecord
  }

  /// Process a CARRepository.Record into SwiftData models using ATProtocolUnknown
  private func processATProtoRecord(
    _ record: CARRepository.Record,
    repositoryRecordID: UUID,
    modelContext: ModelContext,
    userDID: String
  ) {
    let repoID = repositoryRecordID

    switch record.collection {
    case "app.bsky.feed.post":
      if let post = record.value.decoded(AppBskyFeedPost.self) {
        let text = post.text.sanitizedForDisplay()
        let parsedPost = ParsedPost(
          repositoryRecordID: repoID,
          recordKey: record.rkey,
          text: text,
          createdAt: post.createdAt.date,
          rawCBORData: record.rawCBOR,
          recordCID: record.cid.string,
          parseConfidence: 1.0
        )
        modelContext.insert(parsedPost)
      } else {
        insertFallbackRecord(record, repoID: repoID, userDID: userDID, modelContext: modelContext)
      }

    case "app.bsky.actor.profile":
      if let profile = record.value.decoded(AppBskyActorProfile.self) {
        let displayName = profile.displayName?.sanitizedForDisplay()
        let description = profile.description?.sanitizedForDisplay()
        let parsedProfile = ParsedProfile(
          repositoryRecordID: repoID,
          recordKey: record.rkey,
          displayName: displayName?.isEmpty == true ? nil : displayName,
          description: description?.isEmpty == true ? nil : description,
          rawCBORData: record.rawCBOR,
          recordCID: record.cid.string,
          parseConfidence: 1.0
        )
        modelContext.insert(parsedProfile)
      } else {
        insertFallbackRecord(record, repoID: repoID, userDID: userDID, modelContext: modelContext)
      }

    case "app.bsky.graph.follow":
      if let follow = record.value.decoded(AppBskyGraphFollow.self) {
        let connection = ParsedConnection(
          repositoryRecordID: repoID,
          recordKey: record.rkey,
          targetUserDID: follow.subject.description,
          connectionType: "follow",
          createdAt: follow.createdAt.date,
          rawCBORData: record.rawCBOR,
          recordCID: record.cid.string,
          parseConfidence: 1.0
        )
        modelContext.insert(connection)
      } else {
        insertFallbackRecord(record, repoID: repoID, userDID: userDID, modelContext: modelContext)
      }

    case "app.bsky.graph.block":
      if let block = record.value.decoded(AppBskyGraphBlock.self) {
        let connection = ParsedConnection(
          repositoryRecordID: repoID,
          recordKey: record.rkey,
          targetUserDID: block.subject.description,
          connectionType: "block",
          createdAt: block.createdAt.date,
          rawCBORData: record.rawCBOR,
          recordCID: record.cid.string,
          parseConfidence: 1.0
        )
        modelContext.insert(connection)
      } else {
        insertFallbackRecord(record, repoID: repoID, userDID: userDID, modelContext: modelContext)
      }

    default:
      insertFallbackRecord(record, repoID: repoID, userDID: userDID, modelContext: modelContext)
    }
  }

  /// Insert a generic ParsedATProtocolRecord for unknown or decode-failed records
  private func insertFallbackRecord(
    _ record: CARRepository.Record,
    repoID: UUID,
    userDID: String,
    modelContext: ModelContext
  ) {
    let isDecodeError = record.decodeError != nil

    // Encode the ATProtocolUnknown to JSON for storage
    let recordData: Data
    if let jsonData = try? JSONEncoder().encode(record.value) {
      recordData = jsonData
    } else {
      recordData = Data()
    }

    let atRecord = ParsedATProtocolRecord(
      repositoryRecordID: repoID,
      recordURI: "at://\(userDID)/\(record.collection)/\(record.rkey)",
      recordKey: record.rkey,
      collectionType: record.collection,
      recordData: recordData,
      recordCID: record.cid.string,
      parseSuccessful: !isDecodeError,
      parseConfidence: isDecodeError ? 0.0 : 0.8
    )
    modelContext.insert(atRecord)
  }

  /// Get current memory usage in bytes
  private func getCurrentMemoryUsage() -> UInt64 {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size)/4

    let result = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
        task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
      }
    }

    return result == KERN_SUCCESS ? info.resident_size : 0
  }

  /// Format bytes as human readable string
  private func formatBytes(_ bytes: UInt64) -> String {
    return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
  }
}

// MARK: - Parsing Operation

/// Represents an active parsing operation
@Observable
final class ParsingOperation {
  let backupRecord: BackupRecord
  let startTime: Date
  var endTime: Date?
  var status: ParsingStatus = .starting
  var progress: Double = 0.0
  var errorMessage: String?

  init(backupRecord: BackupRecord, startTime: Date, status: ParsingStatus) {
    self.backupRecord = backupRecord
    self.startTime = startTime
    self.status = status
  }

  var duration: TimeInterval? {
    guard let endTime = endTime else { return nil }
    return endTime.timeIntervalSince(startTime)
  }

  var formattedDuration: String {
    guard let duration = duration else {
      return String(localized: "In progress...", comment: "Duration placeholder while repository parsing is still running.")
    }

    let allowedUnits: Set<Duration.UnitsFormatStyle.Unit>
    if duration < 60 {
      allowedUnits = [.seconds]
    } else if duration < 3600 {
      allowedUnits = [.minutes, .seconds]
    } else {
      allowedUnits = [.hours, .minutes]
    }

    return Duration.seconds(duration).formatted(
      .units(
        allowed: allowedUnits,
        width: .narrow,
        fractionalPart: duration < 60 ? .show(length: 1) : .hide
      )
    )
  }
}

/// Status of a parsing operation
enum ParsingStatus: String, CaseIterable {
  case starting = "starting"
  case readingCarFile = "reading_car_file"
  case parsingStructure = "parsing_structure"
  case savingToDatabase = "saving_to_database"
  case completed = "completed"
  case failed = "failed"
  case cancelled = "cancelled"

  var displayName: String {
    switch self {
    case .starting:
      return String(localized: "Starting...", comment: "Repository parsing status display name.")
    case .readingCarFile:
      return String(localized: "Reading CAR file...", comment: "Repository parsing status display name.")
    case .parsingStructure:
      return String(localized: "Parsing repository structure...", comment: "Repository parsing status display name.")
    case .savingToDatabase:
      return String(localized: "Saving to database...", comment: "Repository parsing status display name.")
    case .completed:
      return String(localized: "Completed", comment: "Repository parsing status display name.")
    case .failed:
      return String(localized: "Failed", comment: "Repository parsing status display name.")
    case .cancelled:
      return String(localized: "Cancelled", comment: "Repository parsing status display name.")
    }
  }

  var systemImage: String {
    switch self {
    case .starting:
      return "clock"
    case .readingCarFile:
      return "doc.text"
    case .parsingStructure:
      return "cpu"
    case .savingToDatabase:
      return "externaldrive.badge.plus"
    case .completed:
      return "checkmark.circle.fill"
    case .failed:
      return "xmark.circle.fill"
    case .cancelled:
      return "stop.circle.fill"
    }
  }

  var color: String {
    switch self {
    case .starting, .readingCarFile, .parsingStructure, .savingToDatabase:
      return "blue"
    case .completed:
      return "green"
    case .failed:
      return "red"
    case .cancelled:
      return "orange"
    }
  }
}

// MARK: - Errors

public enum RepositoryParsingError: LocalizedError {
  case modelContextNotAvailable
  case backupRecordNotFound
  case parsingAlreadyInProgress
  case backupFileNotFound
  case invalidRecordData(String)
  case memoryLimitExceeded(String)

  public var errorDescription: String? {
    switch self {
    case .modelContextNotAvailable:
      return String(localized: "Database not available for parsing operations", comment: "Repository parsing error description.")
    case .backupRecordNotFound:
      return String(localized: "Backup record not found", comment: "Repository parsing error description.")
    case .parsingAlreadyInProgress:
      return String(localized: "Repository parsing is already in progress for this backup", comment: "Repository parsing error description.")
    case .backupFileNotFound:
      return String(localized: "Backup file not found on disk", comment: "Repository parsing error description.")
    case .invalidRecordData(let message):
      return String(localized: "Invalid record data: \(message)", comment: "Repository parsing error description.")
    case .memoryLimitExceeded(let message):
      return String(localized: "Memory limit exceeded: \(message)", comment: "Repository parsing error description.")
    }
  }
}
