import CatbirdShared
import Foundation
import OSLog

@MainActor
enum IncomingSharedDraftHandler {
  private static let logger = Logger(subsystem: "blue.catbird", category: "IncomingSharedDraftHandler")
  nonisolated static let appGroupSuiteName = AppGroupConstants.suiteName
  static let payloadKey = AppGroupConstants.UserDefaultsKeys.incomingSharedDraft
  static let knownAccountDIDsKey = AppGroupConstants.UserDefaultsKeys.knownAccountDIDs
  static let incomingMediaSubdirectory = "Incoming"

  /// Repeated scene activation keeps the first receiving window and request ID.
  /// The coordinator deduplicates queued requests; after expiry the same payload
  /// can be retried without removing the durable source bytes.
  private struct PendingImport {
    let data: Data
    let request: SceneRouteRequest
    let stagedAt: TimeInterval
    let materializationTask: Task<SharedDraftImporter.ImportedDraft, Never>
    let completionTask: Task<Void, Never>
    var imported: SharedDraftImporter.ImportedDraft?

    func cancel() {
      materializationTask.cancel()
      completionTask.cancel()
    }
  }

  private struct ImportContext {
    let data: Data
    let request: SceneRouteRequest
    let defaults: UserDefaults
    let coordinator: SceneRouteCoordinator
    let sharedDraftsDirectory: URL?
    let fileManager: FileManager
  }

  private static var pendingImport: PendingImport?

  nonisolated static func defaultSharedDraftsDirectory(fileManager: FileManager = .default) -> URL? {
    fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupSuiteName)?
      .appendingPathComponent("SharedDrafts", isDirectory: true)
  }

  static func sanitizedAccountDirectoryName(for accountDID: String) -> String? {
    let trimmed = accountDID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else { return nil }
    let sanitized = trimmed
      .replacingOccurrences(of: ":", with: "_")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "\\", with: "_")
      .replacingOccurrences(of: "#", with: "_")
      .replacingOccurrences(of: "?", with: "_")
      .replacingOccurrences(of: "\0", with: "_")
    guard !sanitized.isEmpty, sanitized != ".", sanitized != ".." else { return nil }
    return sanitized
  }

  static func incomingMediaRootDirectory(sharedDraftsDirectory: URL? = defaultSharedDraftsDirectory()) -> URL? {
    sharedDraftsDirectory?.appendingPathComponent(incomingMediaSubdirectory, isDirectory: true)
  }

  static func incomingMediaDirectory(
    for accountDID: String, sharedDraftsDirectory: URL? = defaultSharedDraftsDirectory()
  ) -> URL? {
    guard let incomingRoot = incomingMediaRootDirectory(sharedDraftsDirectory: sharedDraftsDirectory),
      let dirName = sanitizedAccountDirectoryName(for: accountDID)
    else { return nil }
    return incomingRoot.appendingPathComponent(dirName, isDirectory: true)
  }

  @discardableResult
  static func importIfAvailable(preferredSceneID: UUID? = nil) -> Task<Void, Never>? {
    let appStateManager = AppStateManager.shared
    guard !appStateManager.appLock.shouldWithholdContent(for: appStateManager.lifecycle),
      let defaults = AppGroupConstants.sharedDefaults,
      let accountDID = appStateManager.lifecycle.appState?.userDID
    else { return nil }
    let coordinator = SceneRouteCoordinator.shared
    return importIfAvailable(
      defaults: defaults, accountDID: accountDID, coordinator: coordinator,
      preferredSceneID: preferredSceneID ?? coordinator.preferredSceneIDForExternalEvent()
    )
  }

  /// Kept injectable for offline routing, account isolation, and failure-retention tests.
  /// Returns the in-flight import/cleanup task so callers and tests can await completion deterministically.
  @discardableResult
  static func importIfAvailable(
    defaults: UserDefaults, accountDID: String, coordinator: SceneRouteCoordinator, preferredSceneID: UUID?,
    now: TimeInterval = ProcessInfo.processInfo.systemUptime,
    sharedDraftsDirectory: URL? = defaultSharedDraftsDirectory(), fileManager: FileManager = .default
  ) -> Task<Void, Never>? {
    guard let data = defaults.data(forKey: payloadKey), let decoded = decodePayload(data) else { return nil }

    guard let ownerDID = decoded.ownerDID else {
      // Legacy unscoped payload: discard so it cannot leak into an active account.
      logger.info("Discarding legacy unscoped incoming shared draft")
      clearMatchingSlot(matching: data, defaults: defaults)
      return scheduleCleanup(
        files: decoded.referencedMediaURLs, accountDir: nil,
        sharedDraftsDirectory: sharedDraftsDirectory, fileManager: fileManager
      )
    }

    if ownerDID != accountDID {
      return handleAccountMismatch(
        ownerDID: ownerDID, activeAccountDID: accountDID,
        slot: MismatchSlot(data: data, decoded: decoded, defaults: defaults),
        sharedDraftsDirectory: sharedDraftsDirectory, fileManager: fileManager
      )
    }

    if let existing = pendingImport, existing.data == data, existing.request.accountDID == accountDID,
      now - existing.stagedAt < SceneRouteCoordinator.pendingTTL
    {
      guard let imported = existing.imported else { return existing.completionTask }
      let context = ImportContext(
        data: data, request: existing.request, defaults: defaults, coordinator: coordinator,
        sharedDraftsDirectory: sharedDraftsDirectory, fileManager: fileManager
      )
      return resubmitMaterialized(
        existing: existing, imported: imported, context: context,
        fallbackPreferredSceneID: preferredSceneID, stagedAt: now
      )
    }

    let request = SceneRouteRequest(
      accountDID: accountDID, command: .showTab(0, resetPath: false), preferredSceneID: preferredSceneID
    )
    let context = ImportContext(
      data: data, request: request, defaults: defaults, coordinator: coordinator,
      sharedDraftsDirectory: sharedDraftsDirectory, fileManager: fileManager
    )
    return stageImport(context: context, decoded: decoded, stagedAt: now)
  }

  /// Clears any pending or staged shared draft and incoming media directory for a departing account,
  /// plus any legacy unscoped payload, without touching managed `SharedDrafts/` photos or other accounts.
  @discardableResult
  static func clearStagedDrafts(
    for accountDID: String, defaults: UserDefaults? = AppGroupConstants.sharedDefaults,
    sharedDraftsDirectory: URL? = defaultSharedDraftsDirectory(), fileManager: FileManager = .default
  ) -> Task<Void, Never>? {
    let trimmedDID = accountDID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedDID.isEmpty else { return nil }

    if let existingPending = pendingImport {
      let pendingOwner = decodePayload(existingPending.data)?.ownerDID
      if existingPending.request.accountDID == trimmedDID || pendingOwner == trimmedDID || pendingOwner == nil {
        existingPending.cancel()
        pendingImport = nil
      }
    }

    var filesToRemove: [URL] = []
    if let defaults, let data = defaults.data(forKey: payloadKey) {
      if let decoded = decodePayload(data) {
        if decoded.ownerDID == trimmedDID || decoded.ownerDID == nil {
          clearMatchingSlot(matching: data, defaults: defaults)
          filesToRemove = decoded.referencedMediaURLs
        }
      } else {
        defaults.removeObject(forKey: payloadKey)
      }
    }

    return scheduleCleanup(
      files: filesToRemove,
      accountDir: incomingMediaDirectory(for: trimmedDID, sharedDraftsDirectory: sharedDraftsDirectory),
      sharedDraftsDirectory: sharedDraftsDirectory, fileManager: fileManager
    )
  }
}

// MARK: - Payload Decoding & Off-Main Workers

extension IncomingSharedDraftHandler {
  private enum DecodedPayload: @unchecked Sendable {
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

  private struct MismatchSlot {
    let data: Data
    let decoded: DecodedPayload
    let defaults: UserDefaults
  }

  private static func stageImport(
    context: ImportContext, decoded: DecodedPayload, stagedAt: TimeInterval
  ) -> Task<Void, Never> {
    pendingImport?.cancel()
    nonisolated(unsafe) let workerFileManager = context.fileManager
    let draftsDir = context.sharedDraftsDirectory
    let task = Task.detached(priority: .userInitiated) {
      decoded.materializeDraft(managedDraftsDirectory: draftsDir, fileManager: workerFileManager)
    }
    let completionTask = Task { @MainActor in await finishMaterializedImport(context: context, task: task) }
    pendingImport = PendingImport(
      data: context.data, request: context.request, stagedAt: stagedAt,
      materializationTask: task, completionTask: completionTask, imported: nil
    )
    return completionTask
  }

  private static func finishMaterializedImport(
    context: ImportContext, task: Task<SharedDraftImporter.ImportedDraft, Never>
  ) async {
    let imported = await task.value
    guard !Task.isCancelled, pendingImport?.request.id == context.request.id,
      context.defaults.data(forKey: payloadKey) == context.data
    else { return }
    pendingImport?.imported = imported
    let (_, cleanupTask) = submitMaterialized(imported, context: context)
    if let cleanupTask { await cleanupTask.value }
  }

  private static func resubmitMaterialized(
    existing: PendingImport, imported: SharedDraftImporter.ImportedDraft,
    context: ImportContext, fallbackPreferredSceneID: UUID?, stagedAt: TimeInterval
  ) -> Task<Void, Never>? {
    let (result, cleanupTask) = submitMaterialized(imported, context: context)
    guard case .dropped(reason: .sceneDisconnected) = result,
      fallbackPreferredSceneID != existing.request.preferredSceneID
    else { return cleanupTask }
    let retryRequest = SceneRouteRequest(
      accountDID: context.request.accountDID, command: .showTab(0, resetPath: false),
      preferredSceneID: fallbackPreferredSceneID
    )
    let retryContext = ImportContext(
      data: context.data, request: retryRequest, defaults: context.defaults, coordinator: context.coordinator,
      sharedDraftsDirectory: context.sharedDraftsDirectory, fileManager: context.fileManager
    )
    pendingImport = PendingImport(
      data: existing.data, request: retryRequest, stagedAt: stagedAt,
      materializationTask: existing.materializationTask, completionTask: existing.completionTask, imported: imported
    )
    return submitMaterialized(imported, context: retryContext).1
  }

  private static func submitMaterialized(
    _ imported: SharedDraftImporter.ImportedDraft, context: ImportContext
  ) -> (SceneRouteCoordinator.DeliveryResult, Task<Void, Never>?) {
    var cleanupTask: Task<Void, Never>?
    let result = context.coordinator.submit(context.request) { sceneContext in
      // Newer imports supersede only pending presentation; older callbacks must never erase newer source bytes.
      guard pendingImport?.request.id == context.request.id,
        context.defaults.data(forKey: payloadKey) == context.data,
        !sceneContext.isInvalidated, sceneContext.accountDID == context.request.accountDID
      else { return false }
      do {
        let claim = try sceneContext.composerEditingSession.beginNew(draft: imported.draft)
        guard !sceneContext.isInvalidated else {
          if pendingImport?.request.id == context.request.id { pendingImport = nil }
          return false
        }
        sceneContext.presentImportedPostComposer(editingClaim: claim)
        if context.defaults.data(forKey: payloadKey) == context.data {
          context.defaults.removeObject(forKey: payloadKey)
        }
        if pendingImport?.request.id == context.request.id { pendingImport = nil }
        cleanupTask = scheduleCleanup(
          files: imported.importedIncomingMediaURLs, accountDir: nil,
          sharedDraftsDirectory: context.sharedDraftsDirectory, fileManager: context.fileManager
        )
        return true
      } catch {
        // Keep the incoming payload on storage or lifecycle failure so it can be retried.
        if pendingImport?.request.id == context.request.id { pendingImport = nil }
        logger.error("Unable to accept shared draft into the receiving scene")
        return false
      }
    }
    if case .dropped = result, pendingImport?.request.id == context.request.id { pendingImport = nil }
    return (result, cleanupTask)
  }

  private static func handleAccountMismatch(
    ownerDID: String, activeAccountDID: String, slot: MismatchSlot,
    sharedDraftsDirectory: URL?, fileManager: FileManager
  ) -> Task<Void, Never>? {
    let knownAccountDIDs = Set(slot.defaults.stringArray(forKey: knownAccountDIDsKey) ?? [])
    if knownAccountDIDs.contains(ownerDID) {
      // Belongs to another still-signed-in account; preserve it for when that account activates.
      if let existing = pendingImport,
        existing.request.accountDID == activeAccountDID || existing.request.accountDID == ownerDID
      {
        existing.cancel()
        pendingImport = nil
      }
      return nil
    }
    // Owner is no longer signed in; discard payload and remove its incoming media.
    logger.info("Discarding incoming shared draft for signed-out account")
    clearMatchingSlot(matching: slot.data, defaults: slot.defaults)
    return scheduleCleanup(
      files: slot.decoded.referencedMediaURLs,
      accountDir: incomingMediaDirectory(for: ownerDID, sharedDraftsDirectory: sharedDraftsDirectory),
      sharedDraftsDirectory: sharedDraftsDirectory, fileManager: fileManager
    )
  }

  private static func decodePayload(_ data: Data) -> DecodedPayload? {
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

  private static func clearMatchingSlot(matching data: Data, defaults: UserDefaults) {
    if defaults.data(forKey: payloadKey) == data { defaults.removeObject(forKey: payloadKey) }
    if let existing = pendingImport, existing.data == data {
      existing.cancel()
      pendingImport = nil
    }
  }

  private static func scheduleCleanup(
    files: [URL], accountDir: URL?, sharedDraftsDirectory: URL?, fileManager: FileManager
  ) -> Task<Void, Never>? {
    let incomingRoot = incomingMediaRootDirectory(sharedDraftsDirectory: sharedDraftsDirectory)
    let fileURLs = incomingRoot != nil ? files.filter(\.isFileURL) : []
    guard !fileURLs.isEmpty || accountDir != nil else { return nil }
    nonisolated(unsafe) let workerFileManager = fileManager
    return Task.detached(priority: .utility) {
      if let incomingRoot, !fileURLs.isEmpty {
        performRemoveIncomingMediaFiles(fileURLs, incomingRoot: incomingRoot, fileManager: workerFileManager)
      }
      if let accountDir { performRemoveIncomingMediaDirectory(accountDir, fileManager: workerFileManager) }
    }
  }

  nonisolated private static func performRemoveIncomingMediaFiles(
    _ urls: [URL], incomingRoot: URL, fileManager: FileManager
  ) {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let rootPath = incomingRoot.standardizedFileURL.path
    let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
    for url in urls where url.isFileURL {
      guard url.standardizedFileURL.path.hasPrefix(rootPrefix) else { continue }
      try? fileManager.removeItem(at: url)
    }
  }

  nonisolated private static func performRemoveIncomingMediaDirectory(_ accountDir: URL, fileManager: FileManager) {
    dispatchPrecondition(condition: .notOnQueue(.main))
    if fileManager.fileExists(atPath: accountDir.path) { try? fileManager.removeItem(at: accountDir) }
  }
}
