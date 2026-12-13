//
//  DraftImageFileJanitor.swift
//  Catbird
//
//  Removes draft photo files once nothing names them.
//

import CatbirdShared
import Foundation
import OSLog

/// Composer photos are copied into the App Group's SharedDrafts folder as
/// `draft_image_<sha256>.jpg` (CodableMediaItem.writeImageData). The names are content hashes,
/// so two compositions holding the same photo share one file, and a saved draft of any account,
/// a scene's recovery envelope, an account handoff or another open editor can name it.
///
/// Two callers hand files over. A composition that ends (discarded, posted, saved as a draft,
/// closed as an empty reply, or replaced) passes the files it created, and DraftImageOrphanSweep
/// passes batches of files nothing has used for a week. A file is deleted only when it sits
/// directly in that folder, has the managed name, and no stored or open draft names it. A store
/// that cannot be read cancels the whole pass. Store reads, byte scanning, and file unlinking run
/// off `@MainActor` on this background actor; before unlinking, `@MainActor` is re-checked for
/// any concurrent draft store mutation or newly claimed `LiveDraftMediaReferences` entry. An
/// editor that already holds the URL of a file removed here writes it again on its next save
/// (`DraftImageFile.exists`).
actor DraftImageFileJanitor {
  struct Outcome: Equatable, Sendable {
    var removed: Set<String> = []
    var kept: Set<String> = []
    /// Not a managed draft photo in the draft folder; never touched.
    var ignored: Set<String> = []
    /// Named by nothing, but recent or protected by lost-row birth provenance; never touched.
    var skippedByDate: Set<String> = []
    /// The total size of the removed files.
    var removedBytes: Int64 = 0
    var cancelled = false
    /// Set when the pass cancelled because a draft store mutated on `@MainActor` during the scan.
    var cancelledByMutation = false
  }

  /// A single-pass reference snapshot collected off `@MainActor`, paired with the main-actor
  /// mutation generation observed before scanning.
  struct ReferenceSnapshot: Sendable {
    let referencedFileNames: Set<String>
    let mutationGeneration: UInt64
  }

  /// The folder draft photos are written to.
  let directory: URL?
  /// Stored bytes that may name a draft file, executed off `@MainActor`; throwing cancels the pass.
  private let storedReferences: @Sendable () async throws -> [Data]
  /// File names that open editors, scene sessions and pending handoffs hold in memory.
  private let liveFileNames: @MainActor @Sendable () -> Set<String>
  /// Monotonic main-actor counter incremented whenever any draft store or live claim mutates.
  private let mutationGeneration: @MainActor @Sendable () -> UInt64
  /// Optional hook run on `@MainActor` before scanning (e.g. flushing uncommitted `mainContext` edits).
  private let prepareMainActorState: @MainActor @Sendable () throws -> Void
  private let fileManagerProvider: @Sendable () -> FileManager

  private static let logger = Logger(subsystem: "blue.catbird", category: "DraftImageFileJanitor")

  init(
    directory: URL?,
    storedReferences: @escaping @Sendable () async throws -> [Data],
    liveFileNames: @escaping @MainActor @Sendable () -> Set<String> = { LiveDraftMediaReferences.fileNames() },
    mutationGeneration: @escaping @MainActor @Sendable () -> UInt64 = { LiveDraftMediaReferences.mutationGeneration },
    prepareMainActorState: @escaping @MainActor @Sendable () throws -> Void = {},
    fileManager: @escaping @Sendable () -> FileManager = { .default }
  ) {
    self.directory = directory
    self.storedReferences = storedReferences
    self.liveFileNames = liveFileNames
    self.mutationGeneration = mutationGeneration
    self.prepareMainActorState = prepareMainActorState
    self.fileManagerProvider = fileManager
  }

  /// Collects all stored and live draft media references once, off `@MainActor`, along with the
  /// main-actor mutation generation observed before reading any store.
  ///
  /// Returns `nil` when main-actor state preparation fails or any store cannot be read
  /// (fail-closed).
  func collectReferenceSnapshot() async -> ReferenceSnapshot? {
    let prepareMainActorState = self.prepareMainActorState
    let mutationGeneration = self.mutationGeneration
    let liveFileNames = self.liveFileNames
    let initialGeneration: UInt64
    let initialLive: Set<String>
    do {
      (initialGeneration, initialLive) = try await MainActor.run {
        try prepareMainActorState()
        return (mutationGeneration(), liveFileNames())
      }
    } catch {
      Self.logger.error(
        "Could not prepare main-actor draft state (\(error.localizedDescription)); cancelled reference scan"
      )
      return nil
    }
    let stored: [Data]
    do {
      stored = try await storedReferences()
    } catch {
      Self.logger.error(
        "Could not read every draft store (\(error.localizedDescription)); cancelled reference scan"
      )
      return nil
    }
    // One pass over the stored bytes for every name they hold, however many candidates there are.
    let referenced = stored.reduce(into: initialLive) { $0.formUnion(Self.managedFileNames(in: $1)) }
    return ReferenceSnapshot(referencedFileNames: referenced, mutationGeneration: initialGeneration)
  }

  /// Removes the files in `urlStrings` that nothing names. With `eligibleModificationDates`, a
  /// file is removed only while its modification date, read right before the unlink, lies in
  /// that range, so a file reused since the caller listed it stays. With `createdAfter`, the
  /// file must also have known birth provenance after that fence; reuse cannot change it.
  func removeUnreferenced(
    _ urlStrings: Set<String>,
    eligibleModificationDates: Range<Date>? = nil,
    createdAfter: Date? = nil
  ) async -> Outcome {
    var outcome = Outcome()
    guard !urlStrings.isEmpty else { return outcome }
    guard let directory else {
      outcome.cancelled = true
      Self.logger.error("Draft folder unavailable; kept \(urlStrings.count) draft photo file(s)")
      return outcome
    }
    let candidates = partitionCandidates(urlStrings, in: directory, into: &outcome)
    guard !candidates.isEmpty else { return outcome }
    guard let snapshot = await collectReferenceSnapshot() else {
      outcome.cancelled = true
      Self.logger.error("Could not read every draft store; kept \(candidates.count) draft photo file(s)")
      return outcome
    }
    return await removeCandidates(
      candidates,
      initialOutcome: outcome,
      using: snapshot,
      eligibleModificationDates: eligibleModificationDates,
      createdAfter: createdAfter
    )
  }

  /// Removes the files in `urlStrings` that are not named in a previously collected `snapshot`.
  ///
  /// Re-verifies the main-actor mutation counter and `LiveDraftMediaReferences` before unlinking
  /// any candidate so a concurrent save or live editor claim cancels or preserves the file.
  func removeUnreferenced(
    _ urlStrings: Set<String>,
    using snapshot: ReferenceSnapshot,
    eligibleModificationDates: Range<Date>? = nil,
    createdAfter: Date? = nil
  ) async -> Outcome {
    var outcome = Outcome()
    guard !urlStrings.isEmpty else { return outcome }
    guard let directory else {
      outcome.cancelled = true
      Self.logger.error("Draft folder unavailable; kept \(urlStrings.count) draft photo file(s)")
      return outcome
    }
    let candidates = partitionCandidates(urlStrings, in: directory, into: &outcome)
    guard !candidates.isEmpty else { return outcome }
    return await removeCandidates(
      candidates,
      initialOutcome: outcome,
      using: snapshot,
      eligibleModificationDates: eligibleModificationDates,
      createdAfter: createdAfter
    )
  }

  private func partitionCandidates(
    _ urlStrings: Set<String>,
    in directory: URL,
    into outcome: inout Outcome
  ) -> [(urlString: String, url: URL)] {
    let folder = Self.canonicalPath(directory)
    var candidates: [(urlString: String, url: URL)] = []
    for urlString in urlStrings {
      guard let url = URL(string: urlString), url.isFileURL,
            Self.isManagedFileName(url.lastPathComponent),
            Self.canonicalPath(url.deletingLastPathComponent()) == folder else {
        outcome.ignored.insert(urlString)
        continue
      }
      candidates.append((urlString, url))
    }
    return candidates
  }

  private func removeCandidates(
    _ candidates: [(urlString: String, url: URL)],
    initialOutcome: Outcome,
    using snapshot: ReferenceSnapshot,
    eligibleModificationDates: Range<Date>?,
    createdAfter: Date?
  ) async -> Outcome {
    var outcome = initialOutcome
    var pendingUnlink: [(urlString: String, url: URL)] = []
    for candidate in candidates {
      if snapshot.referencedFileNames.contains(candidate.url.lastPathComponent) {
        outcome.kept.insert(candidate.urlString)
      } else {
        pendingUnlink.append(candidate)
      }
    }

    let mutationGeneration = self.mutationGeneration
    let liveFileNames = self.liveFileNames
    let (currentGeneration, currentLive) = await MainActor.run {
      (mutationGeneration(), liveFileNames())
    }
    if currentGeneration != snapshot.mutationGeneration {
      outcome.cancelled = true
      outcome.cancelledByMutation = true
      Self.logger.info("Draft store mutated during photo cleanup scan; deferred \(pendingUnlink.count) candidate(s)")
      return outcome
    }

    let fileManager = fileManagerProvider()
    for candidate in pendingUnlink {
      if currentLive.contains(candidate.url.lastPathComponent) {
        outcome.kept.insert(candidate.urlString)
      } else {
        remove(
          candidate,
          eligibleModificationDates: eligibleModificationDates,
          createdAfter: createdAfter,
          fileManager: fileManager,
          into: &outcome
        )
      }
    }
    Self.logger.info("Draft photo cleanup removed \(outcome.removed.count) (\(outcome.removedBytes) bytes), kept \(outcome.kept.count) still named elsewhere, \(outcome.skippedByDate.count) used since listed")
    return outcome
  }

  /// Unlinks one file nothing names, after re-reading its modification date when a window applies.
  private func remove(
    _ candidate: (urlString: String, url: URL),
    eligibleModificationDates: Range<Date>?,
    createdAfter: Date?,
    fileManager: FileManager,
    into outcome: inout Outcome
  ) {
    // Gone already when this fails.
    guard let attributes = try? fileManager.attributesOfItem(atPath: candidate.url.path) else { return }
    if let createdAfter {
      guard let created = attributes[.creationDate] as? Date, created > createdAfter else {
        outcome.skippedByDate.insert(candidate.urlString)
        return
      }
    }
    if let eligibleModificationDates {
      guard let modified = attributes[.modificationDate] as? Date,
            eligibleModificationDates.contains(modified) else {
        outcome.skippedByDate.insert(candidate.urlString)
        return
      }
    }
    do {
      try fileManager.removeItem(at: candidate.url)
      outcome.removed.insert(candidate.urlString)
      outcome.removedBytes += (attributes[.size] as? NSNumber)?.int64Value ?? 0
    } catch let error as CocoaError where error.code == .fileNoSuchFile {
      return
    } catch {
      outcome.kept.insert(candidate.urlString)
      Self.logger.error("Could not remove an unreferenced draft photo file: \(error.localizedDescription)")
    }
  }

  /// `draft_image_` followed by a lowercase SHA-256 hex digest and `.jpg`.
  nonisolated static func isManagedFileName(_ name: String) -> Bool {
    let prefix = "draft_image_", suffix = ".jpg"
    guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return false }
    let digest = name.dropFirst(prefix.count).dropLast(suffix.count)
    return digest.count == 64 && digest.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
  }

  /// Every managed name (`isManagedFileName`) spelled anywhere in `data`: in a URL, a path or an
  /// escaped JSON string. A name has no characters JSON or URL encoding would escape, so any
  /// stored form that names a file contains its bytes.
  nonisolated static func managedFileNames(in data: Data) -> Set<String> {
    let prefix = Data("draft_image_".utf8), suffix = Data(".jpg".utf8)
    let digestLength = 64
    var names = Set<String>()
    var cursor = data.startIndex
    while cursor < data.endIndex, let found = data.range(of: prefix, in: cursor..<data.endIndex) {
      cursor = found.upperBound
      let digestEnd = found.upperBound + digestLength
      let nameEnd = digestEnd + suffix.count
      // A later prefix starts later still, so it cannot fit either.
      guard nameEnd <= data.endIndex else { break }
      guard data[found.upperBound..<digestEnd].allSatisfy(isLowercaseHexDigit),
            data[digestEnd..<nameEnd].elementsEqual(suffix),
            let name = String(bytes: data[found.lowerBound..<nameEnd], encoding: .ascii) else { continue }
      names.insert(name)
    }
    return names
  }

  private nonisolated static func isLowercaseHexDigit(_ byte: UInt8) -> Bool {
    (0x30...0x39).contains(byte) || (0x61...0x66).contains(byte)
  }

  private nonisolated static func canonicalPath(_ url: URL) -> String {
    url.standardizedFileURL.resolvingSymlinksInPath().path
  }
}

/// Thread-safe box for `UserDefaults` (documented by Apple as thread-safe) so background
/// reference scans can read recovery and handoff suites cleanly under Swift 6 strict concurrency.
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
        return String(localized: "\(store) is unavailable", comment: "Error when a draft storage location is unavailable — variable is the storage name.")
      case .unreadable(let store):
        return String(localized: "\(store) could not be read", comment: "Error when a draft storage location cannot be read — variable is the storage name.")
      }
    }
  }

  /// Every place the app keeps a draft that can name a draft photo:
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
  ///   that has not opened them yet (LiveDraftMediaReferences).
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
            String(localized: "Saved-draft storage", comment: "Name of the local saved-draft database in storage error messages")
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
        }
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

  /// The bytes of every JSON draft in `directory`. A missing folder holds none; one that cannot
  /// be listed or read throws. A file the migration removes between listing and reading was
  /// stored as a row first, and the rows are read after this.
  private nonisolated static func legacyDraftData(in directory: URL) throws -> [Data] {
    let files: [URL]
    do {
      files = try FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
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

// MARK: - Drafts held in memory

/// An object that holds draft media in memory: an open editor, a scene's editing session, the
/// account-switch queue's pending handoffs or a handoff a window has claimed. Anything new that
/// holds a draft-file URL outside a stored draft must register as one, or the janitor and the
/// orphan sweep cannot see it.
@MainActor
protocol DraftMediaReferenceHolder: AnyObject {
  /// URL strings of the local files this object may still save, reopen or upload.
  var heldDraftMediaURLStrings: [String] { get }
}

/// A weak registry of every live DraftMediaReferenceHolder and a monotonic main-actor counter
/// incremented whenever draft storage or live media claims change.
@MainActor
enum LiveDraftMediaReferences {
  private struct Entry {
    weak var holder: (any DraftMediaReferenceHolder)?
  }

  private static var entries: [ObjectIdentifier: Entry] = [:]
  private(set) static var mutationGeneration: UInt64 = 0

  /// Advances the main-actor draft mutation generation so any in-flight background janitor scan
  /// detects concurrent saves, recovery writes, outbox updates, or editor claims before unlinking.
  static func recordMutation() {
    mutationGeneration &+= 1
  }

  static func register(_ holder: any DraftMediaReferenceHolder) {
    entries = entries.filter { $0.value.holder != nil }
    entries[ObjectIdentifier(holder)] = Entry(holder: holder)
    recordMutation()
  }

  /// The file names every live holder names.
  static func fileNames() -> Set<String> {
    entries = entries.filter { $0.value.holder != nil }
    var names = Set<String>()
    for entry in entries.values {
      guard let holder = entry.holder else { continue }
      for urlString in holder.heldDraftMediaURLStrings {
        if let name = URL(string: urlString)?.lastPathComponent, !name.isEmpty { names.insert(name) }
      }
    }
    return names
  }
}

extension PostComposerDraft {
  /// Every local file this draft names: photos, videos and a pending audio recording.
  var referencedFileURLStrings: [String] {
    let entries = threadEntries
    let items = mediaItems + [videoItem].compactMap { $0 }
      + entries.flatMap { $0.mediaItems + [$0.videoItem].compactMap { $0 } }
    return items.flatMap { [$0.rawImageURLString, $0.rawVideoURLString].compactMap { $0 } }
      + [pendingAudioURLString].compactMap { $0 }
  }
}
