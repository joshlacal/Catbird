import Foundation
import OSLog

// Mirror of the payload encoded by the share extension (see ShareViewController).
struct SharedIncomingPayload: Codable {
  let accountDID: String?
  let text: String?
  let urls: [String]
  let imageURLs: [String]?
  let images: [Data]? // legacy
  let videoURLs: [String]

  init(
    accountDID: String? = nil,
    text: String?,
    urls: [String],
    imageURLs: [String]?,
    images: [Data]?,
    videoURLs: [String]
  ) {
    self.accountDID = accountDID
    self.text = text
    self.urls = urls
    self.imageURLs = imageURLs
    self.images = images
    self.videoURLs = videoURLs
  }
}

@MainActor
enum IncomingSharedDraftHandler {
  private static let logger = Logger(subsystem: "blue.catbird", category: "IncomingSharedDraftHandler")
  private static let appGroupSuiteName = "group.blue.catbird.shared"
  private static let payloadKey = "incoming_shared_draft"
  private static let knownAccountDIDsKey = "knownAccountDIDs"

  /// Repeated scene activation keeps the first receiving window and request ID.
  /// The coordinator deduplicates queued requests; after expiry the same payload
  /// can be retried without removing the durable source bytes.
  private struct PendingImport {
    let data: Data
    let request: SceneRouteRequest
    let stagedAt: TimeInterval
  }
  private static var pendingImport: PendingImport?

  private struct DecodedPayload {
    let accountDID: String?
    let incomingMediaURLs: [URL]
    let makeDraft: () -> PostComposerDraft
  }

  nonisolated static func sanitizedIncomingDirectoryName(for accountDID: String) -> String? {
    let trimmed = accountDID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else { return nil }
    return trimmed.replacingOccurrences(of: "/", with: "_")
  }

  nonisolated static func incomingRootDirectory(
    in containerURL: URL? = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: appGroupSuiteName
    )
  ) -> URL? {
    containerURL?
      .appendingPathComponent("SharedDrafts", isDirectory: true)
      .appendingPathComponent("Incoming", isDirectory: true)
  }

  nonisolated static func incomingDirectory(
    for accountDID: String,
    in containerURL: URL? = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: appGroupSuiteName
    )
  ) -> URL? {
    guard let root = incomingRootDirectory(in: containerURL),
          let dirName = sanitizedIncomingDirectoryName(for: accountDID) else { return nil }
    return root.appendingPathComponent(dirName, isDirectory: true)
  }

  static func importIfAvailable() {
    guard let defaults = UserDefaults(suiteName: appGroupSuiteName),
          let accountDID = AppStateManager.shared.lifecycle.appState?.userDID else { return }
    let coordinator = SceneRouteCoordinator.shared
    importIfAvailable(
      defaults: defaults,
      accountDID: accountDID,
      coordinator: coordinator,
      preferredSceneID: coordinator.preferredSceneIDForExternalEvent()
    )
  }

  /// Kept injectable for offline routing, account-ownership, and failure-retention tests.
  static func importIfAvailable(
    defaults: UserDefaults,
    accountDID: String,
    coordinator: SceneRouteCoordinator,
    preferredSceneID: UUID?,
    now: TimeInterval = ProcessInfo.processInfo.systemUptime,
    containerURL: URL? = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: appGroupSuiteName
    ),
    draftImagesDirectory: URL? = CodableMediaItem.draftImagesDirectory,
    capturedVideosDirectory: URL? = try? CapturedVideoStore.applicationStore().managedDirectory
  ) {
    guard let data = defaults.data(forKey: payloadKey),
          let decoded = decode(
            data,
            draftImagesDirectory: draftImagesDirectory,
            capturedVideosDirectory: capturedVideosDirectory
          ) else { return }

    guard let ownerDID = normalizedDID(decoded.accountDID) else {
      logger.info("Discarding legacy unscoped incoming shared draft")
      discardPayload(
        matching: data,
        mediaURLs: decoded.incomingMediaURLs,
        defaults: defaults,
        containerURL: containerURL
      )
      return
    }

    if ownerDID != accountDID {
      let knownAccounts = Set(defaults.stringArray(forKey: knownAccountDIDsKey) ?? [])
      if knownAccounts.contains(ownerDID) {
        logger.debug("Leaving incoming shared draft staged for another signed-in account")
      } else {
        logger.info("Discarding incoming shared draft for signed-out account")
        discardPayload(
          matching: data,
          mediaURLs: decoded.incomingMediaURLs,
          defaults: defaults,
          containerURL: containerURL
        )
        removeIncomingDirectory(for: ownerDID, containerURL: containerURL)
      }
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

    let incomingMediaURLs = decoded.incomingMediaURLs
    let makeDraft = decoded.makeDraft
    let result = coordinator.submit(staged.request) { context in
      // A newer import supersedes only the pending presentation. Its source
      // bytes must never be erased by an older queued callback.
      guard pendingImport?.request.id == staged.request.id,
            defaults.data(forKey: payloadKey) == staged.data,
            !context.isInvalidated, context.accountDID == staged.request.accountDID else { return false }
      let draft = makeDraft()
      do {
        let claim = try context.composerEditingSession.beginNew(draft: draft)
        guard !context.isInvalidated else { return false }
        context.postComposerRequest = ScenePostComposerRequest(editingClaim: claim)
        if defaults.data(forKey: payloadKey) == staged.data {
          defaults.removeObject(forKey: payloadKey)
        }
        if pendingImport?.request.id == staged.request.id { pendingImport = nil }
        let retainedPaths = referencedFilePaths(in: draft)
        removeIncomingMediaFiles(
          incomingMediaURLs.filter { !retainedPaths.contains($0.standardizedFileURL.path) },
          containerURL: containerURL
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

  /// Clears any pending import, staged incoming payload, and isolated incoming media
  /// directory for a departing account, while also discarding any legacy unscoped payload.
  /// Managed composer photos in `SharedDrafts/` and other accounts' staged drafts stay intact.
  static func clearAccount(
    _ accountDID: String,
    defaults: UserDefaults? = UserDefaults(suiteName: appGroupSuiteName),
    containerURL: URL? = FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: appGroupSuiteName
    )
  ) {
    guard let departingDID = normalizedDID(accountDID) else { return }

    if let existing = pendingImport {
      let existingOwner = decodeOwnerAndMedia(existing.data)?.accountDID
      if existing.request.accountDID == departingDID
        || existingOwner == departingDID
        || existingOwner == nil {
        pendingImport = nil
      }
    }

    if let defaults, let data = defaults.data(forKey: payloadKey),
       let info = decodeOwnerAndMedia(data) {
      let ownerDID = normalizedDID(info.accountDID)
      if ownerDID == departingDID || ownerDID == nil {
        discardPayload(
          matching: data,
          mediaURLs: info.incomingMediaURLs,
          defaults: defaults,
          containerURL: containerURL
        )
      }
    }

    removeIncomingDirectory(for: departingDID, containerURL: containerURL)
  }

  private static func normalizedDID(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
          !trimmed.isEmpty else { return nil }
    return trimmed
  }

  private static func discardPayload(
    matching data: Data,
    mediaURLs: [URL],
    defaults: UserDefaults,
    containerURL: URL?
  ) {
    if defaults.data(forKey: payloadKey) == data {
      defaults.removeObject(forKey: payloadKey)
    }
    if pendingImport?.data == data {
      pendingImport = nil
    }
    removeIncomingMediaFiles(mediaURLs, containerURL: containerURL)
  }

  private static func removeIncomingDirectory(for accountDID: String, containerURL: URL?) {
    guard let dir = incomingDirectory(for: accountDID, in: containerURL) else { return }
    let fileManager = FileManager.default
    guard fileManager.fileExists(atPath: dir.path) else { return }
    try? fileManager.removeItem(at: dir)
  }

  private static func removeIncomingMediaFiles(_ urls: [URL], containerURL: URL?) {
    guard !urls.isEmpty else { return }
    let fileManager = FileManager.default
    let sharedDraftsRoot = containerURL?
      .appendingPathComponent("SharedDrafts", isDirectory: true)
      .standardizedFileURL.path
    let incomingRoot = incomingRootDirectory(in: containerURL)?.standardizedFileURL.path
    let capturedMediaRoot = containerURL?
      .appendingPathComponent("SharedDrafts", isDirectory: true)
      .appendingPathComponent("CapturedMedia", isDirectory: true)
      .standardizedFileURL.path

    for url in urls where url.isFileURL {
      let standardized = url.standardizedFileURL
      let path = standardized.path
      // Never delete the SharedDrafts root, CapturedMedia, or managed composer photos.
      if let sharedDraftsRoot, path == sharedDraftsRoot { continue }
      if let incomingRoot, path == incomingRoot { continue }
      if let capturedMediaRoot, path == capturedMediaRoot || path.hasPrefix(capturedMediaRoot + "/") {
        continue
      }
      if DraftImageFileJanitor.isManagedFileName(standardized.lastPathComponent) {
        continue
      }
      let isWithinIncoming = incomingRoot.map { path.hasPrefix($0 + "/") } ?? false
      let isLegacySharedFile = sharedDraftsRoot.map { path.hasPrefix($0 + "/") } ?? false
      guard isWithinIncoming || isLegacySharedFile else { continue }
      var isDirectory: ObjCBool = false
      if fileManager.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue {
        try? fileManager.removeItem(at: standardized)
      }
    }
  }

  private static func referencedFilePaths(in draft: PostComposerDraft) -> Set<String> {
    var paths: Set<String> = []
    let allItems = draft.mediaItems
      + (draft.videoItem.map { [$0] } ?? [])
      + draft.threadEntries.flatMap { $0.mediaItems + ($0.videoItem.map { [$0] } ?? []) }
    for item in allItems {
      if let urlString = item.rawImageURLString, let url = URL(string: urlString), url.isFileURL {
        paths.insert(url.standardizedFileURL.path)
      }
      if let urlString = item.rawVideoURLString, let url = URL(string: urlString), url.isFileURL {
        paths.insert(url.standardizedFileURL.path)
      }
    }
    return paths
  }

  private static func decodeOwnerAndMedia(_ data: Data) -> (accountDID: String?, incomingMediaURLs: [URL])? {
    let decoder = JSONDecoder()
    if let envelope = try? decoder.decode(ComposeDraftStasher.Envelope.self, from: data) {
      return (normalizedDID(envelope.accountDID), [])
    }
    if let payload = try? decoder.decode(SharedIncomingPayload.self, from: data) {
      let mediaURLs = ((payload.imageURLs ?? []) + payload.videoURLs).compactMap(URL.init(string:))
      return (normalizedDID(payload.accountDID), mediaURLs)
    }
    if (try? decoder.decode(PostComposerDraft.self, from: data)) != nil {
      return (nil, [])
    }
    return nil
  }

  private static func decode(
    _ data: Data,
    draftImagesDirectory: URL?,
    capturedVideosDirectory: URL?
  ) -> DecodedPayload? {
    let decoder = JSONDecoder()
    if let envelope = try? decoder.decode(ComposeDraftStasher.Envelope.self, from: data) {
      return DecodedPayload(
        accountDID: normalizedDID(envelope.accountDID),
        incomingMediaURLs: [],
        makeDraft: { envelope.draft }
      )
    }
    if let payload = try? decoder.decode(SharedIncomingPayload.self, from: data) {
      let imageURLs = (payload.imageURLs ?? []).compactMap(URL.init(string:))
      let videoURLs = payload.videoURLs.compactMap(URL.init(string:))
      return DecodedPayload(
        accountDID: normalizedDID(payload.accountDID),
        incomingMediaURLs: imageURLs + videoURLs,
        makeDraft: {
          SharedDraftImporter.makeDraft(
            text: payload.text,
            urls: payload.urls.compactMap(URL.init(string:)),
            imageURLs: imageURLs,
            imagesData: payload.images,
            videoURLs: videoURLs,
            draftImagesDirectory: draftImagesDirectory,
            capturedVideosDirectory: capturedVideosDirectory
          )
        }
      )
    }
    if let legacyDraft = try? decoder.decode(PostComposerDraft.self, from: data) {
      return DecodedPayload(
        accountDID: nil,
        incomingMediaURLs: [],
        makeDraft: { legacyDraft }
      )
    }
    logger.error("Unable to decode incoming shared draft; preserving source payload")
    return nil
  }
}
