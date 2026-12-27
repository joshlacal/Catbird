//
//  DraftImageFileJanitor+Standard.swift
//  Catbird
//
//  Wires DraftImageFileJanitor to every draft storage location in the app.
//

import CatbirdShared
import Foundation

/// Thread-safe box for `UserDefaults` so background reference scans can read recovery and handoff
/// suites under Swift 6 strict concurrency.
private struct SendableUserDefaults: @unchecked Sendable {
  let defaults: UserDefaults
}

extension DraftImageFileJanitor {
  enum ReferenceStoreError: LocalizedError, Sendable {
    case unavailable(String)
    case unreadable(String)

    var errorDescription: String? {
      switch self {
      case .unavailable(let store):
        return String(
          localized: "\(store) is unavailable",
          comment: "Error when a draft storage location is unavailable — variable is the storage name."
        )
      case .unreadable(let store):
        return String(
          localized: "\(store) could not be read",
          comment: "Error when a draft storage location cannot be read — variable is the storage name."
        )
      }
    }
  }

  /// Builds a janitor wired to every draft storage location that can name a draft photo.
  ///
  /// Covers:
  /// - the JSON drafts an earlier version saved in Application Support/Catbird/Drafts: one whose
  ///   migration failed stays there and can still migrate. They are read before the rows, so a
  ///   migration that moves one into a row meanwhile is seen in one or the other;
  /// - live saved-draft rows of every account, recovery copies and tombstones whose create is
  ///   unconfirmed included, with the remote snapshots in their sync metadata
  ///   (`DraftMediaReferenceModelActor.storedMediaReferenceData`);
  /// - every scene's recovery envelope and the legacy minimized draft (`recoveryDefaults`);
  /// - the App Group handoff slot the share extension and the Draft Post intent fill;
  /// - the composer outbox queue (and any un-migrated legacy outbox file in Documents);
  /// - open editors, scene sessions, and account handoffs both queued and claimed by a window
  ///   that has not opened them yet (`LiveDraftMediaReferences`).
  @MainActor
  static func standard(
    persistence: DraftPersistence?,
    recoveryDefaults: UserDefaults,
    handoffDefaults: UserDefaults? = UserDefaults(suiteName: AppGroupConstants.suiteName),
    outboxQueueURL: URL? = ComposerOutbox.queueFileURL,
    legacyDraftsDirectory: URL? = ComposerDraftManager.legacyDraftsDirectoryURL,
    directory: URL? = CodableMediaItem.draftImagesDirectory,
    fileManager: @escaping @Sendable () -> FileManager = { .default }
  ) -> DraftImageFileJanitor {
    let modelActor = persistence.map { DraftMediaReferenceModelActor(modelContainer: $0.modelContainer) }
    let boxedRecovery = SendableUserDefaults(defaults: recoveryDefaults)
    let boxedHandoff = handoffDefaults.map(SendableUserDefaults.init)
    return DraftImageFileJanitor(
      directory: directory,
      storedReferences: {
        guard let modelActor else {
          throw ReferenceStoreError.unavailable(
            String(
              localized: "Saved-draft storage",
              comment: "Name of the local saved-draft database in storage error messages"
            )
          )
        }
        var stored = try legacyDraftsDirectory.map(legacyDraftData(in:)) ?? []
        stored += try await modelActor.storedMediaReferenceData()
        stored += try SceneComposerEditingSession.storedRecoveryData(in: boxedRecovery.defaults)
        let handoffSlotName = String(
          localized: "The App Group handoff slot",
          comment: "Name of the shared draft handoff storage in error messages"
        )
        guard let boxedHandoff else { throw ReferenceStoreError.unavailable(handoffSlotName) }
        if let slot = boxedHandoff.defaults.object(forKey: ComposeDraftStasher.draftKey) {
          guard let bytes = slot as? Data else { throw ReferenceStoreError.unreadable(handoffSlotName) }
          stored.append(bytes)
        }
        if let outboxQueueURL {
          await ComposerOutbox.flushPersistence(for: outboxQueueURL)
        }
        stored += try outboxQueueData(at: outboxQueueURL)
        return stored
      },
      liveFileNames: { LiveDraftMediaReferences.fileNames() },
      mutationGeneration: { LiveDraftMediaReferences.mutationGeneration },
      prepareMainActorState: {
        try persistence?.flushPendingMainContextChangesIfNeeded()
      },
      fileManager: fileManager
    )
  }

  /// Returns the raw bytes of the composer outbox queue file and any legacy outbox queue file.
  private nonisolated static func outboxQueueData(at outboxQueueURL: URL?) throws -> [Data] {
    guard let outboxQueueURL else { return [] }
    var stored: [Data] = []
    if FileManager.default.fileExists(atPath: outboxQueueURL.path) {
      stored.append(try Data(contentsOf: outboxQueueURL))
    }
    if outboxQueueURL.standardizedFileURL == ComposerOutbox.queueFileURL.standardizedFileURL,
      let legacyURL = ComposerOutbox.legacyQueueFileURL,
      legacyURL.standardizedFileURL != outboxQueueURL.standardizedFileURL,
      FileManager.default.fileExists(atPath: legacyURL.path)
    {
      stored.append(try Data(contentsOf: legacyURL))
    }
    return stored
  }

  /// Returns the bytes of every JSON draft in `directory`.
  ///
  /// A missing folder holds none; one that cannot be listed or read throws. A file the migration
  /// removes between listing and reading was stored as a row first, and the rows are read after
  /// this.
  private nonisolated static func legacyDraftData(in directory: URL) throws -> [Data] {
    let files: [URL]
    do {
      files = try FileManager.default.contentsOfDirectory(
        at: directory,
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles]
      )
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
      return []
    } catch {
      throw ReferenceStoreError.unreadable("Legacy saved drafts")
    }
    var stored: [Data] = []
    for file in files where file.pathExtension == "json" {
      do {
        stored.append(try Data(contentsOf: file))
      } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
        continue
      } catch {
        throw ReferenceStoreError.unreadable("Legacy saved drafts")
      }
    }
    return stored
  }
}
