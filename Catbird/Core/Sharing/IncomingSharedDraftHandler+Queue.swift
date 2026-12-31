import CatbirdShared
import Foundation
import OSLog

// MARK: - Pending Share Queue & Legacy Single-Slot Helpers

extension IncomingSharedDraftHandler {
  enum PendingSource: Equatable, Sendable {
    case queueEntry(UUID)
    case legacySlot(Data)
  }

  struct PendingCandidate {
    let source: PendingSource
    let decoded: DecodedPayload
  }

  enum DecodedPayload: @unchecked Sendable {
    case stashedCompose(StashedComposeDraft)
    case sharedIncoming(SharedIncomingPayload)
    case legacyComposerDraft(PostComposerDraft)

    var ownerDID: String? {
      let raw: String?
      switch self {
      case .stashedCompose(let envelope): raw = envelope.accountDID
      case .sharedIncoming(let payload): raw = payload.accountDID
      case .legacyComposerDraft: raw = nil
      }
      guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
        return nil
      }
      return trimmed
    }

    var referencedMediaURLs: [URL] {
      switch self {
      case .stashedCompose, .legacyComposerDraft: return []
      case .sharedIncoming(let payload):
        return payload.imageURLs.compactMap(URL.init(string:)) + payload.videoURLs.compactMap(URL.init(string:))
      }
    }

    nonisolated func materializeDraft(
      managedDraftsDirectory: URL?, fileManager: FileManager
    ) -> SharedDraftImporter.ImportedDraft {
      dispatchPrecondition(condition: .notOnQueue(.main))
      switch self {
      case .stashedCompose(let envelope):
        return SharedDraftImporter.ImportedDraft(draft: envelope.draft, importedIncomingMediaURLs: [])
      case .legacyComposerDraft(let draft):
        return SharedDraftImporter.ImportedDraft(draft: draft, importedIncomingMediaURLs: [])
      case .sharedIncoming(let payload):
        return SharedDraftImporter.makeDraftWithManagedMedia(
          text: payload.text, urls: payload.urls.compactMap(URL.init(string:)),
          imageURLs: payload.imageURLs.compactMap(URL.init(string:)), imagesData: payload.images,
          videoURLs: payload.videoURLs.compactMap(URL.init(string:)),
          managedDraftsDirectory: managedDraftsDirectory, fileManager: fileManager
        )
      }
    }
  }

  static func decodePayload(_ data: Data) -> DecodedPayload? {
    let decoder = SharedIPCSerialization.makeDecoder()
    if let envelope = try? decoder.decode(StashedComposeDraft.self, from: data) { return .stashedCompose(envelope) }
    if let payload = SharedIPCSerialization.decode(
      SharedIncomingPayload.self, from: data, context: "IncomingSharedDraftHandler.decodePayload"
    ) {
      return .sharedIncoming(payload)
    }
    if let legacyDraft = try? decoder.decode(PostComposerDraft.self, from: data) {
      return .legacyComposerDraft(legacyDraft)
    }
    logger.error("Unable to decode incoming shared draft; preserving source payload")
    return nil
  }

  /// Removes unscoped or signed-out-account entries from both the pending share queue and
  /// legacy single-slot key, returning a cleanup task for any unreferenced incoming media.
  static func sweepInvalidAndSignedOutEntries(
    activeAccountDID: String,
    defaults: UserDefaults,
    sharedDraftsDirectory: URL?,
    fileManager: FileManager
  ) -> Task<Void, Never>? {
    let knownAccountDIDs = Set(defaults.stringArray(forKey: knownAccountDIDsKey) ?? [])
    var filesToRemove: [URL] = []
    var signedOutOwnerDIDs = Set<String>()

    let legacyVideoCleanup = sweepLegacySlot(
      activeAccountDID: activeAccountDID,
      knownAccountDIDs: knownAccountDIDs,
      defaults: defaults,
      filesToRemove: &filesToRemove,
      signedOutOwnerDIDs: &signedOutOwnerDIDs
    )
    let queueVideoCleanup = sweepQueuedEntries(
      activeAccountDID: activeAccountDID,
      knownAccountDIDs: knownAccountDIDs,
      defaults: defaults,
      filesToRemove: &filesToRemove,
      signedOutOwnerDIDs: &signedOutOwnerDIDs
    )
    let videoCleanup = joinCleanupTasks(legacyVideoCleanup, queueVideoCleanup)

    let unreferencedFiles = unreferencedIncomingMediaURLs(filesToRemove, in: defaults)
    var incomingCleanup = scheduleCleanup(
      files: unreferencedFiles,
      accountDir: nil,
      sharedDraftsDirectory: sharedDraftsDirectory,
      fileManager: fileManager
    )

    for ownerDID in signedOutOwnerDIDs {
      let accountDir = incomingMediaDirectory(for: ownerDID, sharedDraftsDirectory: sharedDraftsDirectory)
      let dirCleanup = scheduleCleanup(
        files: [],
        accountDir: accountDir,
        sharedDraftsDirectory: sharedDraftsDirectory,
        fileManager: fileManager
      )
      incomingCleanup = joinCleanupTasks(incomingCleanup, dirCleanup)
    }

    return joinCleanupTasks(videoCleanup, incomingCleanup)
  }

  private static func sweepLegacySlot(
    activeAccountDID: String,
    knownAccountDIDs: Set<String>,
    defaults: UserDefaults,
    filesToRemove: inout [URL],
    signedOutOwnerDIDs: inout Set<String>
  ) -> Task<Void, Never>? {
    guard let legacyData = defaults.data(forKey: payloadKey),
      let decoded = decodePayload(legacyData)
    else {
      return nil
    }
    if let ownerDID = decoded.ownerDID {
      guard ownerDID != activeAccountDID, !knownAccountDIDs.contains(ownerDID) else {
        return nil
      }
      logger.info("Discarding legacy incoming shared draft for signed-out account")
      signedOutOwnerDIDs.insert(ownerDID)
    } else {
      logger.info("Discarding legacy unscoped incoming shared draft")
    }
    filesToRemove.append(contentsOf: decoded.referencedMediaURLs)
    return clearMatchingSource(.legacySlot(legacyData), defaults: defaults)
  }

  private static func sweepQueuedEntries(
    activeAccountDID: String,
    knownAccountDIDs: Set<String>,
    defaults: UserDefaults,
    filesToRemove: inout [URL],
    signedOutOwnerDIDs: inout Set<String>
  ) -> Task<Void, Never>? {
    let entries = PendingSharedDraftQueue.loadEntries(from: defaults)
    guard !entries.isEmpty else { return nil }

    var keptEntries: [PendingSharedDraftEntry] = []
    keptEntries.reserveCapacity(entries.count)
    var videoCleanup: Task<Void, Never>?

    for entry in entries {
      let decoded = DecodedPayload.sharedIncoming(entry.payload)
      if let ownerDID = decoded.ownerDID {
        if ownerDID != activeAccountDID, !knownAccountDIDs.contains(ownerDID) {
          logger.info("Discarding queued incoming shared draft for signed-out account")
          videoCleanup = joinCleanupTasks(videoCleanup, discardPendingImportIfMatching(.queueEntry(entry.id)))
          filesToRemove.append(contentsOf: decoded.referencedMediaURLs)
          signedOutOwnerDIDs.insert(ownerDID)
          continue
        }
      } else {
        logger.info("Discarding queued unscoped incoming shared draft")
        videoCleanup = joinCleanupTasks(videoCleanup, discardPendingImportIfMatching(.queueEntry(entry.id)))
        filesToRemove.append(contentsOf: decoded.referencedMediaURLs)
        continue
      }
      keptEntries.append(entry)
    }

    if keptEntries.count != entries.count {
      PendingSharedDraftQueue.saveEntries(keptEntries, to: defaults)
    }
    return videoCleanup
  }

  /// Returns the next pending share belonging to `accountDID`, checking the legacy single-slot
  /// key first so older payloads are read once, then draining the pending share queue in FIFO order.
  static func nextPendingCandidate(
    for accountDID: String,
    in defaults: UserDefaults
  ) -> PendingCandidate? {
    if let legacyData = defaults.data(forKey: payloadKey),
      let decoded = decodePayload(legacyData),
      decoded.ownerDID == accountDID
    {
      return PendingCandidate(source: .legacySlot(legacyData), decoded: decoded)
    }

    for entry in PendingSharedDraftQueue.loadEntries(from: defaults) {
      let decoded = DecodedPayload.sharedIncoming(entry.payload)
      if decoded.ownerDID == accountDID {
        return PendingCandidate(source: .queueEntry(entry.id), decoded: decoded)
      }
    }

    return nil
  }

  static func isSourceStillPresent(_ source: PendingSource, in defaults: UserDefaults) -> Bool {
    switch source {
    case .legacySlot(let data):
      return defaults.data(forKey: payloadKey) == data
    case .queueEntry(let id):
      return PendingSharedDraftQueue.loadEntries(from: defaults).contains { $0.id == id }
    }
  }

  static func removeSource(_ source: PendingSource, from defaults: UserDefaults) {
    switch source {
    case .legacySlot(let data):
      if defaults.data(forKey: payloadKey) == data {
        defaults.removeObject(forKey: payloadKey)
      }
    case .queueEntry(let id):
      PendingSharedDraftQueue.removeEntry(id: id, from: defaults)
    }
  }

  static func unreferencedIncomingMediaURLs(_ urls: [URL], in defaults: UserDefaults) -> [URL] {
    let protectedPaths = PendingSharedDraftQueue.allReferencedFilePaths(in: defaults)
    return urls.filter { !$0.isFileURL || !protectedPaths.contains($0.standardizedFileURL.path) }
  }

  static func clearQueuedEntries(
    for trimmedDID: String,
    defaults: UserDefaults
  ) -> (filesToRemove: [URL], videoCleanup: Task<Void, Never>?) {
    let entries = PendingSharedDraftQueue.loadEntries(from: defaults)
    guard !entries.isEmpty else { return ([], nil) }

    var keptEntries: [PendingSharedDraftEntry] = []
    keptEntries.reserveCapacity(entries.count)
    var filesToRemove: [URL] = []
    var videoCleanup: Task<Void, Never>?

    for entry in entries {
      let decoded = DecodedPayload.sharedIncoming(entry.payload)
      if decoded.ownerDID == trimmedDID || decoded.ownerDID == nil {
        videoCleanup = joinCleanupTasks(
          videoCleanup,
          discardPendingImportIfMatching(.queueEntry(entry.id))
        )
        filesToRemove.append(contentsOf: decoded.referencedMediaURLs)
      } else {
        keptEntries.append(entry)
      }
    }

    if keptEntries.count != entries.count {
      PendingSharedDraftQueue.saveEntries(keptEntries, to: defaults)
    }
    return (filesToRemove, videoCleanup)
  }

  static func pendingOwnerDIDs(in defaults: UserDefaults) -> [String] {
    var owners: [String] = []
    if let legacyData = defaults.data(forKey: payloadKey),
      let decoded = decodePayload(legacyData),
      let ownerDID = decoded.ownerDID
    {
      owners.append(ownerDID)
    }
    for entry in PendingSharedDraftQueue.loadEntries(from: defaults) {
      let decoded = DecodedPayload.sharedIncoming(entry.payload)
      if let ownerDID = decoded.ownerDID {
        owners.append(ownerDID)
      }
    }
    return owners
  }
}
