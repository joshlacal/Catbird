import CatbirdShared
import Foundation
import OSLog

@MainActor
enum IncomingSharedDraftHandler {
  static let logger = Logger(subsystem: "blue.catbird", category: "IncomingSharedDraftHandler")
  nonisolated static let appGroupSuiteName = AppGroupConstants.suiteName
  static let payloadKey = AppGroupConstants.UserDefaultsKeys.incomingSharedDraft
  static let knownAccountDIDsKey = AppGroupConstants.UserDefaultsKeys.knownAccountDIDs
  static let incomingMediaSubdirectory = "Incoming"

  /// Repeated scene activation keeps the first receiving window and request ID.
  /// The coordinator deduplicates queued requests; after expiry the same payload
  /// can be retried without removing the durable source bytes.
  private struct PendingImport {
    let source: PendingSource
    let ownerDID: String?
    let request: SceneRouteRequest
    let stagedAt: TimeInterval
    let materializationTask: Task<SharedDraftImporter.ImportedDraft, Never>
    let completionTask: Task<Void, Never>
    let sharedDraftsDirectory: URL?
    let fileManager: FileManager
    var imported: SharedDraftImporter.ImportedDraft?

    func cancel() {
      materializationTask.cancel()
      completionTask.cancel()
    }
  }

  private struct ImportContext {
    let source: PendingSource
    let ownerDID: String?
    let request: SceneRouteRequest
    let defaults: UserDefaults
    let coordinator: SceneRouteCoordinator
    let sharedDraftsDirectory: URL?
    let fileManager: FileManager
  }

  private static var pendingImport: PendingImport?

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
    let sweepCleanup = sweepInvalidAndSignedOutEntries(
      activeAccountDID: accountDID,
      defaults: defaults,
      sharedDraftsDirectory: sharedDraftsDirectory,
      fileManager: fileManager
    )

    guard let candidate = nextPendingCandidate(for: accountDID, in: defaults) else {
      var pendingCleanup: Task<Void, Never>?
      if let existing = pendingImport,
        existing.request.accountDID != accountDID || !isSourceStillPresent(existing.source, in: defaults)
      {
        pendingCleanup = discardPendingImport(existing)
      }
      return joinCleanupTasks(sweepCleanup, pendingCleanup)
    }

    if let existing = pendingImport, existing.source == candidate.source,
      existing.request.accountDID == accountDID,
      now - existing.stagedAt < SceneRouteCoordinator.pendingTTL
    {
      guard let imported = existing.imported else {
        return joinCleanupTasks(sweepCleanup, existing.completionTask)
      }
      let context = ImportContext(
        source: candidate.source, ownerDID: candidate.decoded.ownerDID, request: existing.request,
        defaults: defaults, coordinator: coordinator,
        sharedDraftsDirectory: sharedDraftsDirectory, fileManager: fileManager
      )
      let resubmitTask = resubmitMaterialized(
        existing: existing, imported: imported, context: context,
        fallbackPreferredSceneID: preferredSceneID, stagedAt: now
      )
      return joinCleanupTasks(sweepCleanup, resubmitTask)
    }

    let request = SceneRouteRequest(
      accountDID: accountDID, command: .showTab(0, resetPath: false), preferredSceneID: preferredSceneID
    )
    let context = ImportContext(
      source: candidate.source, ownerDID: candidate.decoded.ownerDID, request: request,
      defaults: defaults, coordinator: coordinator,
      sharedDraftsDirectory: sharedDraftsDirectory, fileManager: fileManager
    )
    return stageImport(context: context, decoded: candidate.decoded, stagedAt: now, sweepCleanup: sweepCleanup)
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

    var videoCleanup: Task<Void, Never>?
    if let existingPending = pendingImport {
      if existingPending.request.accountDID == trimmedDID
        || existingPending.ownerDID == trimmedDID
        || existingPending.ownerDID == nil
      {
        videoCleanup = discardPendingImport(existingPending)
      }
    }

    var filesToRemove: [URL] = []
    if let defaults {
      if let data = defaults.data(forKey: payloadKey) {
        if let decoded = decodePayload(data) {
          if decoded.ownerDID == trimmedDID || decoded.ownerDID == nil {
            videoCleanup = joinCleanupTasks(
              videoCleanup,
              clearMatchingSource(.legacySlot(data), defaults: defaults)
            )
            filesToRemove.append(contentsOf: decoded.referencedMediaURLs)
          }
        } else {
          defaults.removeObject(forKey: payloadKey)
        }
      }

      let clearedQueue = clearQueuedEntries(for: trimmedDID, defaults: defaults)
      videoCleanup = joinCleanupTasks(videoCleanup, clearedQueue.videoCleanup)
      filesToRemove.append(contentsOf: clearedQueue.filesToRemove)
      filesToRemove = unreferencedIncomingMediaURLs(filesToRemove, in: defaults)
    }

    let incomingCleanup = scheduleCleanup(
      files: filesToRemove,
      accountDir: incomingMediaDirectory(for: trimmedDID, sharedDraftsDirectory: sharedDraftsDirectory),
      sharedDraftsDirectory: sharedDraftsDirectory, fileManager: fileManager
    )
    return joinCleanupTasks(videoCleanup, incomingCleanup)
  }
}

// MARK: - Off-Main Workers & Submission

extension IncomingSharedDraftHandler {
  private static func stageImport(
    context: ImportContext, decoded: DecodedPayload, stagedAt: TimeInterval,
    sweepCleanup: Task<Void, Never>?
  ) -> Task<Void, Never> {
    let priorCleanup = pendingImport.flatMap { discardPendingImport($0) }
    nonisolated(unsafe) let workerFileManager = context.fileManager
    let draftsDir = context.sharedDraftsDirectory
    let task = Task.detached(priority: .userInitiated) {
      decoded.materializeDraft(managedDraftsDirectory: draftsDir, fileManager: workerFileManager)
    }
    let completionTask = Task { @MainActor in
      let delivered = await finishMaterializedImport(context: context, task: task)
      if let priorCleanup { await priorCleanup.value }
      if let sweepCleanup { await sweepCleanup.value }
      if delivered,
        let nextTask = importIfAvailable(
          defaults: context.defaults,
          accountDID: context.request.accountDID,
          coordinator: context.coordinator,
          preferredSceneID: context.request.preferredSceneID,
          now: stagedAt,
          sharedDraftsDirectory: context.sharedDraftsDirectory,
          fileManager: context.fileManager
        )
      {
        await nextTask.value
      }
    }
    pendingImport = PendingImport(
      source: context.source, ownerDID: context.ownerDID, request: context.request, stagedAt: stagedAt,
      materializationTask: task, completionTask: completionTask,
      sharedDraftsDirectory: context.sharedDraftsDirectory, fileManager: context.fileManager,
      imported: nil
    )
    return completionTask
  }

  private static func finishMaterializedImport(
    context: ImportContext, task: Task<SharedDraftImporter.ImportedDraft, Never>
  ) async -> Bool {
    let imported = await task.value
    guard !Task.isCancelled, pendingImport?.request.id == context.request.id,
      isSourceStillPresent(context.source, in: context.defaults)
    else {
      // An external writer can change the slot without staging a replacement here.
      // Let the same bytes start a fresh import if they reappear during the retry window.
      if pendingImport?.request.id == context.request.id { pendingImport = nil }
      if let videoCleanup = scheduleCopiedVideoCleanup(
        files: imported.copiedManagedVideoURLs,
        sharedDraftsDirectory: context.sharedDraftsDirectory, fileManager: context.fileManager
      ) {
        await videoCleanup.value
      }
      return false
    }
    pendingImport?.imported = imported
    let (result, cleanupTask) = submitMaterialized(imported, context: context)
    if let cleanupTask { await cleanupTask.value }
    if case .delivered = result { return true }
    return false
  }

  private static func resubmitMaterialized(
    existing: PendingImport, imported: SharedDraftImporter.ImportedDraft,
    context: ImportContext, fallbackPreferredSceneID: UUID?, stagedAt: TimeInterval
  ) -> Task<Void, Never>? {
    let canRetryOnFallback = fallbackPreferredSceneID != existing.request.preferredSceneID
    let (result, cleanupTask) = submitMaterialized(
      imported, context: context, retainVideosOnDisconnectedDrop: canRetryOnFallback
    )
    if case .delivered = result {
      return chainNextImportIfNeeded(after: cleanupTask, context: context, stagedAt: stagedAt)
    }
    guard case .dropped(reason: .sceneDisconnected) = result, canRetryOnFallback else { return cleanupTask }
    let retryRequest = SceneRouteRequest(
      accountDID: context.request.accountDID, command: .showTab(0, resetPath: false),
      preferredSceneID: fallbackPreferredSceneID
    )
    let retryContext = ImportContext(
      source: context.source, ownerDID: context.ownerDID, request: retryRequest,
      defaults: context.defaults, coordinator: context.coordinator,
      sharedDraftsDirectory: context.sharedDraftsDirectory, fileManager: context.fileManager
    )
    pendingImport = PendingImport(
      source: existing.source, ownerDID: existing.ownerDID, request: retryRequest, stagedAt: stagedAt,
      materializationTask: existing.materializationTask, completionTask: existing.completionTask,
      sharedDraftsDirectory: existing.sharedDraftsDirectory, fileManager: existing.fileManager,
      imported: imported
    )
    let (retryResult, retryCleanup) = submitMaterialized(imported, context: retryContext)
    if case .delivered = retryResult {
      return chainNextImportIfNeeded(after: retryCleanup, context: retryContext, stagedAt: stagedAt)
    }
    return retryCleanup
  }

  private static func chainNextImportIfNeeded(
    after cleanupTask: Task<Void, Never>?,
    context: ImportContext,
    stagedAt: TimeInterval
  ) -> Task<Void, Never>? {
    guard nextPendingCandidate(for: context.request.accountDID, in: context.defaults) != nil else {
      return cleanupTask
    }
    return Task { @MainActor in
      if let cleanupTask { await cleanupTask.value }
      if let nextTask = importIfAvailable(
        defaults: context.defaults,
        accountDID: context.request.accountDID,
        coordinator: context.coordinator,
        preferredSceneID: context.request.preferredSceneID,
        now: stagedAt,
        sharedDraftsDirectory: context.sharedDraftsDirectory,
        fileManager: context.fileManager
      ) {
        await nextTask.value
      }
    }
  }

  private static func failSubmission(
    _ imported: SharedDraftImporter.ImportedDraft, context: ImportContext
  ) -> Task<Void, Never>? {
    guard pendingImport?.request.id == context.request.id else { return nil }
    pendingImport = nil
    return scheduleCopiedVideoCleanup(
      files: imported.copiedManagedVideoURLs,
      sharedDraftsDirectory: context.sharedDraftsDirectory, fileManager: context.fileManager
    )
  }

  private static func submitMaterialized(
    _ imported: SharedDraftImporter.ImportedDraft, context: ImportContext,
    retainVideosOnDisconnectedDrop: Bool = false
  ) -> (SceneRouteCoordinator.DeliveryResult, Task<Void, Never>?) {
    var cleanupTask: Task<Void, Never>?
    var isSubmittingSynchronously = true
    let result = context.coordinator.submit(context.request) { sceneContext in
      // Newer imports supersede only pending presentation; older callbacks must never erase newer source bytes.
      guard pendingImport?.request.id == context.request.id,
        isSourceStillPresent(context.source, in: context.defaults),
        !sceneContext.isInvalidated, sceneContext.accountDID == context.request.accountDID
      else {
        cleanupTask = failSubmission(imported, context: context)
        return false
      }
      do {
        let claim = try sceneContext.composerEditingSession.beginNew(draft: imported.draft)
        guard !sceneContext.isInvalidated else {
          cleanupTask = failSubmission(imported, context: context)
          return false
        }
        sceneContext.presentImportedPostComposer(editingClaim: claim)
        removeSource(context.source, from: context.defaults)
        if pendingImport?.request.id == context.request.id { pendingImport = nil }
        let removableIncoming = unreferencedIncomingMediaURLs(
          imported.importedIncomingMediaURLs,
          in: context.defaults
        )
        cleanupTask = scheduleCleanup(
          files: removableIncoming, accountDir: nil,
          sharedDraftsDirectory: context.sharedDraftsDirectory, fileManager: context.fileManager
        )
        if !isSubmittingSynchronously {
          scheduleDeferredQueueDrainIfNeeded(context: context, sceneID: sceneContext.sceneID)
        }
        return true
      } catch {
        // Keep the incoming payload on storage or lifecycle failure so it can be retried.
        cleanupTask = failSubmission(imported, context: context)
        logger.error("Unable to accept shared draft into the receiving scene")
        return false
      }
    }
    isSubmittingSynchronously = false
    if case .dropped(let reason) = result {
      if pendingImport?.request.id == context.request.id { pendingImport = nil }
      if cleanupTask == nil, !(retainVideosOnDisconnectedDrop && reason == .sceneDisconnected) {
        cleanupTask = scheduleCopiedVideoCleanup(
          files: imported.copiedManagedVideoURLs,
          sharedDraftsDirectory: context.sharedDraftsDirectory, fileManager: context.fileManager
        )
      }
    }
    return (result, cleanupTask)
  }

  private static func scheduleDeferredQueueDrainIfNeeded(context: ImportContext, sceneID: UUID) {
    guard nextPendingCandidate(for: context.request.accountDID, in: context.defaults) != nil else {
      return
    }
    Task { @MainActor in
      _ = importIfAvailable(
        defaults: context.defaults,
        accountDID: context.request.accountDID,
        coordinator: context.coordinator,
        preferredSceneID: sceneID,
        sharedDraftsDirectory: context.sharedDraftsDirectory,
        fileManager: context.fileManager
      )
    }
  }

  @discardableResult
  static func clearMatchingSource(_ source: PendingSource, defaults: UserDefaults) -> Task<Void, Never>? {
    removeSource(source, from: defaults)
    return discardPendingImportIfMatching(source)
  }

  @discardableResult
  static func discardPendingImportIfMatching(_ source: PendingSource) -> Task<Void, Never>? {
    if let existing = pendingImport, existing.source == source {
      return discardPendingImport(existing)
    }
    return nil
  }

  private static func discardPendingImport(_ existing: PendingImport) -> Task<Void, Never>? {
    existing.cancel()
    if pendingImport?.request.id == existing.request.id { pendingImport = nil }
    guard let imported = existing.imported else { return nil }
    return scheduleCopiedVideoCleanup(
      files: imported.copiedManagedVideoURLs,
      sharedDraftsDirectory: existing.sharedDraftsDirectory, fileManager: existing.fileManager
    )
  }
}
