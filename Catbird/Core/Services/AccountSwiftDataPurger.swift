import Foundation
import OSLog
import SwiftData

/// Deletes all account-scoped SwiftData rows, referenced repository CAR archive
/// files, and repository parsing log files for a departing account.
///
/// Every predicate and file removal is strictly scoped to `accountDID`, and
/// errors on any individual store or file are logged without blocking cleanup
/// of remaining stores.
enum AccountSwiftDataPurger {
  private static let logger = Logger(subsystem: "blue.catbird", category: "AccountSwiftDataPurger")

  /// Purges all account-scoped SwiftData rows and disk artifacts for `accountDID`.
  ///
  /// Returns the set of managed draft photo URL strings referenced by deleted
  /// `DraftPost` rows so the caller can reclaim newly unreferenced draft photos
  /// after `DraftPost` rows are removed.
  @MainActor
  @discardableResult
  static func purge(
    accountDID: String,
    in context: ModelContext,
    backupDocumentsDirectory: URL? = nil,
    draftImagesDirectory: URL? = CodableMediaItem.draftImagesDirectory
  ) -> Set<String> {
    guard !accountDID.isEmpty else { return [] }
    let registeredEntities = Set(context.container.schema.entities.map(\.name))

    deleteAppSettingsAndPreferences(
      accountDID: accountDID,
      in: context,
      registeredEntities: registeredEntities
    )
    let (draftMediaURLs, deletedDraftCount) = deleteDraftPosts(
      accountDID: accountDID,
      in: context,
      registeredEntities: registeredEntities,
      draftImagesDirectory: draftImagesDirectory
    )
    let carFileURLs = deleteBackups(
      accountDID: accountDID,
      in: context,
      registeredEntities: registeredEntities,
      backupDocumentsDirectory: backupDocumentsDirectory
    )
    let parsingLogURLs = deleteRepositoriesAndParsedRecords(
      accountDID: accountDID,
      in: context,
      registeredEntities: registeredEntities
    )

    if context.hasChanges {
      do {
        try context.save()
      } catch {
        let reason = error.localizedDescription
        logger.error("Failed to save SwiftData purge: \(reason, privacy: .public)")
      }
    }

    if deletedDraftCount > 0 {
      LiveDraftMediaReferences.recordMutation()
    }

    removeFilesOnDisk(carFileURLs, label: "CAR backup")
    removeFilesOnDisk(parsingLogURLs, label: "repository parsing log")

    return draftMediaURLs
  }
}

extension AccountSwiftDataPurger {
  @MainActor
  private static func deleteAppSettingsAndPreferences(
    accountDID: String,
    in context: ModelContext,
    registeredEntities: Set<String>
  ) {
    if registeredEntities.contains(String(describing: AppSettingsModel.self)) {
      let settingsId = AppSettingsModel.settingsId(for: accountDID)
      do {
        try context.delete(
          model: AppSettingsModel.self,
          where: #Predicate { $0.id == settingsId }
        )
      } catch {
        logger.error(
          "Failed to delete AppSettingsModel for departed account: \(error.localizedDescription, privacy: .public)"
        )
      }
    }

    if registeredEntities.contains(String(describing: Preferences.self)) {
      do {
        try context.delete(
          model: Preferences.self,
          where: #Predicate { $0.accountDID == accountDID }
        )
      } catch {
        logger.error(
          "Failed to delete Preferences for departed account: \(error.localizedDescription, privacy: .public)"
        )
      }
    }
  }

  @MainActor
  private static func deleteDraftPosts(
    accountDID: String,
    in context: ModelContext,
    registeredEntities: Set<String>,
    draftImagesDirectory: URL?
  ) -> (mediaURLs: Set<String>, deletedCount: Int) {
    guard registeredEntities.contains(String(describing: DraftPost.self)) else {
      return ([], 0)
    }
    do {
      let descriptor = FetchDescriptor<DraftPost>(
        predicate: #Predicate { $0.accountDID == accountDID }
      )
      let drafts = try context.fetch(descriptor)
      let mediaURLs = extractDraftMediaURLs(
        from: drafts,
        draftImagesDirectory: draftImagesDirectory
      )
      for draft in drafts {
        context.delete(draft)
      }
      return (mediaURLs, drafts.count)
    } catch {
      logger.error(
        "Failed to delete DraftPost rows for departed account: \(error.localizedDescription, privacy: .public)"
      )
      return ([], 0)
    }
  }

  private static func extractDraftMediaURLs(
    from drafts: [DraftPost],
    draftImagesDirectory: URL?
  ) -> Set<String> {
    guard let draftImagesDirectory, !drafts.isEmpty else { return [] }
    let decoder = JSONDecoder()
    var fileNames = Set<String>()
    for draft in drafts {
      if let storedData = try? DraftPersistence.extractStoredMediaReferenceData(
        from: [draft],
        decoder: decoder
      ) {
        for data in storedData {
          fileNames.formUnion(DraftImageFileJanitor.managedFileNames(in: data))
        }
      } else {
        fileNames.formUnion(DraftImageFileJanitor.managedFileNames(in: draft.draftData))
        if let metadata = draft.syncMetadata {
          fileNames.formUnion(DraftImageFileJanitor.managedFileNames(in: metadata))
        }
      }
    }
    return Set(fileNames.map { draftImagesDirectory.appendingPathComponent($0).absoluteString })
  }

  @MainActor
  private static func deleteBackups(
    accountDID: String,
    in context: ModelContext,
    registeredEntities: Set<String>,
    backupDocumentsDirectory: URL?
  ) -> [URL] {
    var carFileURLs: [URL] = []

    if registeredEntities.contains(String(describing: BackupRecord.self)) {
      do {
        let descriptor = FetchDescriptor<BackupRecord>(
          predicate: #Predicate { $0.userDID == accountDID }
        )
        let records = try context.fetch(descriptor)
        for record in records {
          let fileURL =
            backupDocumentsDirectory?.appendingPathComponent(record.filePath)
            ?? record.fullFileURL
          carFileURLs.append(fileURL)
          context.delete(record)
        }
      } catch {
        logger.error(
          "Failed to delete BackupRecord rows for departed account: \(error.localizedDescription, privacy: .public)"
        )
      }
    }

    if registeredEntities.contains(String(describing: BackupConfiguration.self)) {
      do {
        try context.delete(
          model: BackupConfiguration.self,
          where: #Predicate { $0.userDID == accountDID }
        )
      } catch {
        let reason = error.localizedDescription
        logger.error("Failed to delete BackupConfiguration rows: \(reason, privacy: .public)")
      }
    }

    return carFileURLs
  }

  @MainActor
  private static func deleteRepositoriesAndParsedRecords(
    accountDID: String,
    in context: ModelContext,
    registeredEntities: Set<String>
  ) -> [URL] {
    guard registeredEntities.contains(String(describing: RepositoryRecord.self)) else {
      return []
    }

    var parsingLogURLs: [URL] = []
    do {
      let descriptor = FetchDescriptor<RepositoryRecord>(
        predicate: #Predicate { $0.userDID == accountDID }
      )
      let repositories = try context.fetch(descriptor)
      for repository in repositories {
        if let logURL = repository.parsingLogFileURL {
          parsingLogURLs.append(logURL)
        }
        deleteParsedRecords(
          for: repository.id,
          in: context,
          registeredEntities: registeredEntities
        )
        context.delete(repository)
      }
    } catch {
      logger.error(
        "Failed to delete RepositoryRecord rows for departed account: \(error.localizedDescription, privacy: .public)"
      )
    }

    return parsingLogURLs
  }

  @MainActor
  private static func deleteParsedRecords(
    for repositoryRecordID: UUID,
    in context: ModelContext,
    registeredEntities: Set<String>
  ) {
    deleteParsedModel(
      ParsedATProtocolRecord.self,
      in: context,
      registeredEntities: registeredEntities,
      predicate: #Predicate { $0.repositoryRecordID == repositoryRecordID }
    )
    deleteParsedModel(
      ParsedPost.self,
      in: context,
      registeredEntities: registeredEntities,
      predicate: #Predicate { $0.repositoryRecordID == repositoryRecordID }
    )
    deleteParsedModel(
      ParsedProfile.self,
      in: context,
      registeredEntities: registeredEntities,
      predicate: #Predicate { $0.repositoryRecordID == repositoryRecordID }
    )
    deleteParsedModel(
      ParsedMedia.self,
      in: context,
      registeredEntities: registeredEntities,
      predicate: #Predicate { $0.repositoryRecordID == repositoryRecordID }
    )
    deleteParsedModel(
      ParsedConnection.self,
      in: context,
      registeredEntities: registeredEntities,
      predicate: #Predicate { $0.repositoryRecordID == repositoryRecordID }
    )
    deleteParsedModel(
      ParsedUnknownRecord.self,
      in: context,
      registeredEntities: registeredEntities,
      predicate: #Predicate { $0.repositoryRecordID == repositoryRecordID }
    )
  }

  @MainActor
  private static func deleteParsedModel<Model: PersistentModel>(
    _ modelType: Model.Type,
    in context: ModelContext,
    registeredEntities: Set<String>,
    predicate: Predicate<Model>
  ) {
    let typeName = String(describing: modelType)
    guard registeredEntities.contains(typeName) else { return }
    do {
      try context.delete(model: modelType, where: predicate)
    } catch {
      let reason = error.localizedDescription
      logger.error("Failed to delete \(typeName, privacy: .public) rows: \(reason, privacy: .public)")
    }
  }

  private static func removeFilesOnDisk(_ urls: [URL], label: String) {
    let fileManager = FileManager.default
    var seenPaths = Set<String>()
    for url in urls {
      let path = url.standardizedFileURL.path
      guard seenPaths.insert(path).inserted else { continue }
      guard fileManager.fileExists(atPath: url.path) else { continue }
      do {
        try fileManager.removeItem(at: url)
      } catch {
        let name = url.lastPathComponent
        let reason = error.localizedDescription
        logger.error(
          "Failed to remove \(label, privacy: .public) \(name, privacy: .public): \(reason, privacy: .public)"
        )
      }
    }
  }
}
