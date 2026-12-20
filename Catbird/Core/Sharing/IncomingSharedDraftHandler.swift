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
  }
  private static var pendingImport: PendingImport?

  private enum DecodedPayload {
    case stashedCompose(StashedComposeDraft)
    case sharedIncoming(SharedIncomingPayload)
    case legacyComposerDraft(PostComposerDraft)

    var ownerDID: String? {
      let raw: String?
      switch self {
      case .stashedCompose(let envelope):
        raw = envelope.accountDID
      case .sharedIncoming(let payload):
        raw = payload.accountDID
      case .legacyComposerDraft:
        raw = nil
      }
      guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty else {
        return nil
      }
      return trimmed
    }

    var referencedMediaURLs: [URL] {
      switch self {
      case .stashedCompose, .legacyComposerDraft:
        return []
      case .sharedIncoming(let payload):
        let imageURLs = payload.imageURLs.compactMap(URL.init(string:))
        let videoURLs = payload.videoURLs.compactMap(URL.init(string:))
        return imageURLs + videoURLs
      }
    }

    func materializeDraft(
      managedDraftsDirectory: URL?,
      fileManager: FileManager
    ) -> SharedDraftImporter.ImportedDraft {
      switch self {
      case .stashedCompose(let envelope):
        return SharedDraftImporter.ImportedDraft(draft: envelope.draft, importedIncomingMediaURLs: [])
      case .legacyComposerDraft(let draft):
        return SharedDraftImporter.ImportedDraft(draft: draft, importedIncomingMediaURLs: [])
      case .sharedIncoming(let payload):
        return SharedDraftImporter.makeDraftWithManagedMedia(
          text: payload.text,
          urls: payload.urls.compactMap(URL.init(string:)),
          imageURLs: payload.imageURLs.compactMap(URL.init(string:)),
          imagesData: payload.images,
          videoURLs: payload.videoURLs.compactMap(URL.init(string:)),
          managedDraftsDirectory: managedDraftsDirectory,
          fileManager: fileManager
        )
      }
    }
  }

  nonisolated static func defaultSharedDraftsDirectory(fileManager: FileManager = .default) -> URL? {
    guard let container = fileManager.containerURL(
      forSecurityApplicationGroupIdentifier: appGroupSuiteName
    ) else { return nil }
    return container.appendingPathComponent("SharedDrafts", isDirectory: true)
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

  static func incomingMediaRootDirectory(
    sharedDraftsDirectory: URL? = defaultSharedDraftsDirectory()
  ) -> URL? {
    sharedDraftsDirectory?.appendingPathComponent(incomingMediaSubdirectory, isDirectory: true)
  }

  static func incomingMediaDirectory(
    for accountDID: String,
    sharedDraftsDirectory: URL? = defaultSharedDraftsDirectory()
  ) -> URL? {
    guard let incomingRoot = incomingMediaRootDirectory(sharedDraftsDirectory: sharedDraftsDirectory),
          let dirName = sanitizedAccountDirectoryName(for: accountDID) else {
      return nil
    }
    return incomingRoot.appendingPathComponent(dirName, isDirectory: true)
  }

  static func importIfAvailable(preferredSceneID: UUID? = nil) {
    let appStateManager = AppStateManager.shared
    guard !appStateManager.appLock.shouldWithholdContent(for: appStateManager.lifecycle),
          let defaults = AppGroupConstants.sharedDefaults,
          let accountDID = appStateManager.lifecycle.appState?.userDID else { return }
    let coordinator = SceneRouteCoordinator.shared
    importIfAvailable(
      defaults: defaults,
      accountDID: accountDID,
      coordinator: coordinator,
      preferredSceneID: preferredSceneID ?? coordinator.preferredSceneIDForExternalEvent()
    )
  }

  /// Kept injectable for offline routing, account isolation, and failure-retention tests.
  static func importIfAvailable(
    defaults: UserDefaults,
    accountDID: String,
    coordinator: SceneRouteCoordinator,
    preferredSceneID: UUID?,
    now: TimeInterval = ProcessInfo.processInfo.systemUptime,
    sharedDraftsDirectory: URL? = defaultSharedDraftsDirectory(),
    fileManager: FileManager = .default
  ) {
    guard let data = defaults.data(forKey: payloadKey),
          let decoded = decodePayload(data) else { return }

    guard let ownerDID = decoded.ownerDID else {
      // Legacy unscoped payload: discard so it cannot leak into an active account.
      logger.info("Discarding legacy unscoped incoming shared draft")
      discardPayload(
        matching: data,
        decoded: decoded,
        defaults: defaults,
        sharedDraftsDirectory: sharedDraftsDirectory,
        fileManager: fileManager
      )
      return
    }

    if ownerDID != accountDID {
      let knownAccountDIDs = Set(defaults.stringArray(forKey: knownAccountDIDsKey) ?? [])
      if knownAccountDIDs.contains(ownerDID) {
        // Belongs to another still-signed-in account; preserve it for when that account activates.
        if pendingImport?.request.accountDID == accountDID {
          pendingImport = nil
        }
        return
      }
      // Owner is no longer signed in; discard payload and remove its incoming media.
      logger.info("Discarding incoming shared draft for signed-out account")
      discardPayload(
        matching: data,
        decoded: decoded,
        defaults: defaults,
        sharedDraftsDirectory: sharedDraftsDirectory,
        fileManager: fileManager
      )
      removeIncomingMediaDirectory(
        for: ownerDID,
        sharedDraftsDirectory: sharedDraftsDirectory,
        fileManager: fileManager
      )
      return
    }

    let staged: PendingImport
    if let existing = pendingImport, existing.data == data,
       existing.request.accountDID == accountDID,
       now - existing.stagedAt < SceneRouteCoordinator.pendingTTL {
      staged = existing
    } else {
      staged = PendingImport(
        data: data,
        request: SceneRouteRequest(
          accountDID: accountDID,
          command: .showTab(0, resetPath: false),
          preferredSceneID: preferredSceneID
        ),
        stagedAt: now
      )
      pendingImport = staged
    }

    let result = coordinator.submit(staged.request) { context in
      // A newer import supersedes only the pending presentation. Its source
      // bytes must never be erased by an older queued callback.
      guard pendingImport?.request.id == staged.request.id,
            defaults.data(forKey: payloadKey) == staged.data,
            !context.isInvalidated,
            context.accountDID == staged.request.accountDID else { return false }
      let imported = decoded.materializeDraft(
        managedDraftsDirectory: sharedDraftsDirectory,
        fileManager: fileManager
      )
      do {
        let claim = try context.composerEditingSession.beginNew(draft: imported.draft)
        guard !context.isInvalidated else { return false }
        context.presentImportedPostComposer(editingClaim: claim)
        if defaults.data(forKey: payloadKey) == staged.data {
          defaults.removeObject(forKey: payloadKey)
        }
        if pendingImport?.request.id == staged.request.id { pendingImport = nil }
        removeIncomingMediaFiles(
          imported.importedIncomingMediaURLs,
          sharedDraftsDirectory: sharedDraftsDirectory,
          fileManager: fileManager
        )
        return true
      } catch {
        // The scene session retains any replaced editor. Keep the incoming
        // payload too, so storage or lifecycle failure can be retried.
        logger.error("Unable to accept shared draft into the receiving scene")
        return false
      }
    }
    if case .dropped = result, pendingImport?.request.id == staged.request.id {
      // This presentation attempt has ended. The retained payload can be
      // retried by a later activation, which captures its new receiving scene.
      pendingImport = nil
    }
  }

  /// Clears any pending or staged shared draft and incoming media directory for a departing account,
  /// plus any legacy unscoped payload, without touching managed `SharedDrafts/` photos or other accounts.
  static func clearStagedDrafts(
    for accountDID: String,
    defaults: UserDefaults? = AppGroupConstants.sharedDefaults,
    sharedDraftsDirectory: URL? = defaultSharedDraftsDirectory(),
    fileManager: FileManager = .default
  ) {
    let trimmedDID = accountDID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedDID.isEmpty else { return }

    if let existingPending = pendingImport {
      let pendingOwner = decodePayload(existingPending.data)?.ownerDID
      if existingPending.request.accountDID == trimmedDID
        || pendingOwner == trimmedDID
        || pendingOwner == nil {
        pendingImport = nil
      }
    }

    if let defaults, let data = defaults.data(forKey: payloadKey) {
      if let decoded = decodePayload(data) {
        if decoded.ownerDID == trimmedDID || decoded.ownerDID == nil {
          discardPayload(
            matching: data,
            decoded: decoded,
            defaults: defaults,
            sharedDraftsDirectory: sharedDraftsDirectory,
            fileManager: fileManager
          )
        }
      } else {
        defaults.removeObject(forKey: payloadKey)
      }
    }

    removeIncomingMediaDirectory(
      for: trimmedDID,
      sharedDraftsDirectory: sharedDraftsDirectory,
      fileManager: fileManager
    )
  }

  private static func decodePayload(_ data: Data) -> DecodedPayload? {
    let decoder = SharedIPCSerialization.makeDecoder()
    if let envelope = try? decoder.decode(StashedComposeDraft.self, from: data) {
      return .stashedCompose(envelope)
    }
    if let payload = SharedIPCSerialization.decode(
      SharedIncomingPayload.self,
      from: data,
      context: "IncomingSharedDraftHandler.decodePayload"
    ) {
      return .sharedIncoming(payload)
    }
    if let legacyDraft = try? decoder.decode(PostComposerDraft.self, from: data) {
      return .legacyComposerDraft(legacyDraft)
    }
    logger.error("Unable to decode incoming shared draft; preserving source payload")
    return nil
  }

  private static func discardPayload(
    matching data: Data,
    decoded: DecodedPayload,
    defaults: UserDefaults,
    sharedDraftsDirectory: URL?,
    fileManager: FileManager
  ) {
    if defaults.data(forKey: payloadKey) == data {
      defaults.removeObject(forKey: payloadKey)
    }
    if pendingImport?.data == data {
      pendingImport = nil
    }
    removeIncomingMediaFiles(
      decoded.referencedMediaURLs,
      sharedDraftsDirectory: sharedDraftsDirectory,
      fileManager: fileManager
    )
  }

  private static func removeIncomingMediaFiles(
    _ urls: [URL],
    sharedDraftsDirectory: URL?,
    fileManager: FileManager
  ) {
    guard let incomingRoot = incomingMediaRootDirectory(sharedDraftsDirectory: sharedDraftsDirectory) else {
      return
    }
    let rootPath = incomingRoot.standardizedFileURL.path
    let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
    for url in urls where url.isFileURL {
      let candidatePath = url.standardizedFileURL.path
      guard candidatePath.hasPrefix(rootPrefix) else { continue }
      try? fileManager.removeItem(at: url)
    }
  }

  private static func removeIncomingMediaDirectory(
    for accountDID: String,
    sharedDraftsDirectory: URL?,
    fileManager: FileManager
  ) {
    guard let accountDir = incomingMediaDirectory(
      for: accountDID,
      sharedDraftsDirectory: sharedDraftsDirectory
    ) else {
      return
    }
    if fileManager.fileExists(atPath: accountDir.path) {
      try? fileManager.removeItem(at: accountDir)
    }
  }
}
