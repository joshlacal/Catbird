import Foundation
import Observation
import os
import Petrel

/// A queued post or thread stored in `composer_outbox.json` for automatic offline retry.
struct ComposerOutboxItem: Codable, Identifiable, Equatable, Sendable {
  enum Status: String, Codable, Equatable, Sendable {
    case pending
    case sending
    case paused
  }

  let id: UUID
  let accountDID: String
  let draft: PostComposerDraft
  let recordKeys: [String]
  let createdAt: Date
  var attemptCount: Int
  var nextRetryAt: Date?
  var status: Status
  var lastErrorMessage: String?

  init(
    id: UUID = UUID(),
    accountDID: String,
    draft: PostComposerDraft,
    recordKeys: [String],
    createdAt: Date = Date(),
    attemptCount: Int = 0,
    nextRetryAt: Date? = nil,
    status: Status = .pending,
    lastErrorMessage: String? = nil
  ) {
    self.id = id
    self.accountDID = accountDID
    self.draft = draft
    self.recordKeys = recordKeys
    self.createdAt = createdAt
    self.attemptCount = attemptCount
    self.nextRetryAt = nextRetryAt
    self.status = status
    self.lastErrorMessage = lastErrorMessage
  }

  var isThread: Bool {
    draft.isThreadMode && draft.threadEntries.count > 1
  }

  var isRetryable: Bool {
    status != .paused
  }

  var referencedFileURLStrings: Set<String> {
    Set(draft.referencedFileURLStrings)
  }

  var previewText: String {
    let trimmedPost = draft.postText.trimmingCharacters(in: .whitespacesAndNewlines)
    if !draft.isThreadMode, !trimmedPost.isEmpty {
      return trimmedPost
    }
    if let firstEntryText = draft.threadEntries
      .map({ $0.text.trimmingCharacters(in: .whitespacesAndNewlines) })
      .first(where: { !$0.isEmpty }) {
      return firstEntryText
    }
    if !trimmedPost.isEmpty {
      return trimmedPost
    }
    if draft.videoItem != nil || draft.threadEntries.contains(where: { $0.videoItem != nil }) {
      return String(localized: "Video post", comment: "Fallback preview label for a queued outbox item with only a video attachment.")
    }
    if !draft.mediaItems.isEmpty || draft.threadEntries.contains(where: { !$0.mediaItems.isEmpty }) {
      return String(localized: "Photo post", comment: "Fallback preview label for a queued outbox item with only photo attachments.")
    }
    if draft.selectedGif != nil || draft.threadEntries.contains(where: { $0.selectedGif != nil }) {
      return String(localized: "GIF post", comment: "Fallback preview label for a queued outbox item with only a GIF attachment.")
    }
    return String(localized: "Queued post", comment: "Fallback preview label for a queued outbox item without text.")
  }
}

/// Decodes heterogeneous arrays in `composer_outbox.json`, skipping pre-upgrade plain-text entries
/// without discarding valid full-fidelity items.
private struct LossyOutboxItem: Decodable {
  let value: ComposerOutboxItem?

  init(from decoder: Decoder) throws {
    value = try? ComposerOutboxItem(from: decoder)
  }
}

/// Background actor responsible for all disk I/O, JSON coding, legacy migration, and file
/// protection for `composer_outbox.json`.
actor ComposerOutboxStore {
  private let logger = Logger(subsystem: "blue.catbird", category: "ComposerOutboxStore")
  private let configuredQueueURL: URL?
  private let configuredLegacyQueueURL: URL?
  private var cachedURLs: (queueURL: URL, legacyQueueURL: URL?)?
  private var highestPersistedRevision: UInt64 = 0

  init(queueURL: URL? = nil, legacyQueueURL: URL? = nil) {
    self.configuredQueueURL = queueURL
    self.configuredLegacyQueueURL = legacyQueueURL
  }

  /// Loads persisted outbox items from disk, migrating the legacy Documents file when present.
  func load() -> [ComposerOutboxItem] {
    let (queueURL, legacyQueueURL) = resolveURLs()
    let fileManager = FileManager.default
    let hasPrimary = fileManager.fileExists(atPath: queueURL.path)

    if hasPrimary {
      let loaded = decodeItems(from: queueURL) ?? []
      applyQueueFileProtection(at: queueURL)
      removeLegacyQueueFileIfPresent(queueURL: queueURL, legacyQueueURL: legacyQueueURL)
      return loaded
    }

    if let legacyQueueURL,
      legacyQueueURL.standardizedFileURL != queueURL.standardizedFileURL,
      fileManager.fileExists(atPath: legacyQueueURL.path)
    {
      guard let migrated = decodeItems(from: legacyQueueURL) else {
        return []
      }
      if migrated.isEmpty {
        removeLegacyQueueFileIfPresent(queueURL: queueURL, legacyQueueURL: legacyQueueURL)
      } else if writeItems(migrated, to: queueURL) {
        removeLegacyQueueFileIfPresent(queueURL: queueURL, legacyQueueURL: legacyQueueURL)
        logger.info("Outbox: migrated \(migrated.count) legacy item(s) to protected storage")
      }
      return migrated
    }

    return []
  }

  /// Persists `items` atomically if `revision` is at least as new as the latest persisted revision.
  @discardableResult
  func save(_ items: [ComposerOutboxItem], revision: UInt64) -> Bool {
    guard revision >= highestPersistedRevision else {
      logger.debug(
        "Outbox: skipped stale persistence revision=\(revision) latest=\(self.highestPersistedRevision)")
      return true
    }
    let (queueURL, _) = resolveURLs()
    let succeeded = writeItems(items, to: queueURL)
    if succeeded {
      highestPersistedRevision = revision
    }
    return succeeded
  }

  private func resolveURLs() -> (queueURL: URL, legacyQueueURL: URL?) {
    if let cachedURLs {
      return cachedURLs
    }
    let defaultQueueURL = ComposerOutbox.queueFileURL
    let queueURL = configuredQueueURL ?? defaultQueueURL
    let legacyURL: URL?
    if let configuredLegacyQueueURL {
      legacyURL = configuredLegacyQueueURL
    } else if queueURL.standardizedFileURL == defaultQueueURL.standardizedFileURL {
      legacyURL = ComposerOutbox.legacyQueueFileURL
    } else {
      legacyURL = nil
    }
    let resolved = (queueURL: queueURL, legacyQueueURL: legacyURL)
    cachedURLs = resolved
    return resolved
  }

  private func writeItems(_ items: [ComposerOutboxItem], to queueURL: URL) -> Bool {
    if items.isEmpty {
      do {
        try FileManager.default.removeItem(at: queueURL)
      } catch let error as CocoaError where error.code == .fileNoSuchFile {
        return true
      } catch {
        logger.error("Outbox: failed to remove empty queue file: \(error.localizedDescription)")
        return false
      }
      return true
    }

    do {
      let parentDir = queueURL.deletingLastPathComponent()
      try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
      let data = try JSONEncoder().encode(items)
      #if os(iOS)
        let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
      #else
        let writeOptions: Data.WritingOptions = [.atomic]
      #endif
      try data.write(to: queueURL, options: writeOptions)
      applyQueueFileProtection(at: queueURL)
      return true
    } catch {
      logger.error("Outbox: persist failed: \(error.localizedDescription)")
      return false
    }
  }

  private func applyQueueFileProtection(at url: URL) {
    LocalCacheFileProtection.protect(url, logger: logger)
    do {
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    } catch {
      logger.debug("Outbox: could not set POSIX permissions: \(error.localizedDescription)")
    }
  }

  private func decodeItems(from url: URL) -> [ComposerOutboxItem]? {
    do {
      let data = try Data(contentsOf: url)
      let decoded = try JSONDecoder().decode([LossyOutboxItem].self, from: data).compactMap(\.value)
      return decoded.map { item in
        var normalized = item
        if normalized.status == .sending {
          normalized.status = .pending
        }
        return normalized
      }
    } catch {
      logger.error("Outbox: load failed for \(url.lastPathComponent): \(error.localizedDescription)")
      return nil
    }
  }

  private func removeLegacyQueueFileIfPresent(queueURL: URL, legacyQueueURL: URL?) {
    guard let legacyQueueURL,
      legacyQueueURL.standardizedFileURL != queueURL.standardizedFileURL,
      FileManager.default.fileExists(atPath: legacyQueueURL.path)
    else { return }
    do {
      try FileManager.default.removeItem(at: legacyQueueURL)
    } catch let error as CocoaError where error.code == .fileNoSuchFile {
      return
    } catch {
      logger.error("Outbox: could not remove legacy queue file: \(error.localizedDescription)")
    }
  }
}

/// Main-actor event emitted whenever `ComposerOutbox.processAll` transitions a queued item to `.paused`.
struct ComposerOutboxPauseEvent: Equatable, Sendable {
  private let eventID = UUID()
  let itemID: UUID
  let accountDID: String
  let isThread: Bool
  let errorMessage: String?

  init(itemID: UUID, accountDID: String, isThread: Bool, errorMessage: String?) {
    self.itemID = itemID
    self.accountDID = accountDID
    self.isThread = isThread
    self.errorMessage = errorMessage
  }

  // Retrying the same post can produce the same error twice. Each pause needs its own notification.
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.eventID == rhs.eventID
  }

  func isCurrent(in items: [ComposerOutboxItem], for activeAccountDID: String) -> Bool {
    guard !accountDID.isEmpty, activeAccountDID == accountDID else { return false }
    return items.contains { item in
      item.id == itemID && item.accountDID == accountDID && item.status == .paused
        && item.lastErrorMessage == errorMessage && item.isThread == isThread
    }
  }
}

/// Account-scoped, full-fidelity outbox that persists `PostComposerDraft` snapshots with
/// pre-assigned TID record keys and drains them automatically on reconnect, foregrounding,
/// and background refresh.
@MainActor
@Observable
final class ComposerOutbox: DraftMediaReferenceHolder {
  private struct WeakOutboxBox {
    weak var outbox: ComposerOutbox?
  }

  /// A receipt for the snapshot that adds or removes an item. A later
  /// unrelated write failure cannot invalidate a successful handoff.
  private final class ItemWrite {
    let item: ComposerOutboxItem
    var saved = false

    init(_ item: ComposerOutboxItem) {
      self.item = item
    }
  }

  private static var liveInstances: [ObjectIdentifier: WeakOutboxBox] = [:]

  static let shared = ComposerOutbox()
  static let maxRetryAttempts = 5
  static let baseBackoffSeconds: TimeInterval = 15
  static let maxBackoffSeconds: TimeInterval = 15 * 60

  @ObservationIgnored private let logger = Logger(subsystem: "blue.catbird", category: "ComposerOutbox")
  @ObservationIgnored private let store: ComposerOutboxStore
  @ObservationIgnored private let saveItems: @MainActor ([ComposerOutboxItem], UInt64) async -> Bool
  @ObservationIgnored private var firstWrites: [ItemWrite] = []
  @ObservationIgnored private let configuredQueueURL: URL?
  @ObservationIgnored private let now: @MainActor () -> Date
  @ObservationIgnored private let isConnectedProvider: @MainActor () -> Bool
  @ObservationIgnored private let defaultPublishHandler: (@MainActor (ComposerOutboxItem, AppState) async throws -> Void)
  @ObservationIgnored private let feedbackHandler: @MainActor () -> Void

  private(set) var items: [ComposerOutboxItem] = []
  @ObservationIgnored private(set) var isLoaded = false
  @ObservationIgnored private var hydrationTask: Task<Void, Never>?
  @ObservationIgnored private var persistTask: Task<Bool, Never>?
  @ObservationIgnored private var persistenceRevision: UInt64 = 0
  @ObservationIgnored private var persistedRevision: UInt64 = 0
  @ObservationIgnored private var lastPersistSucceeded = true
  @ObservationIgnored private var needsPersistAfterHydration = false
  @ObservationIgnored private var removals: [UUID: ItemWrite] = [:]
  @ObservationIgnored private var reservedEdits: [UUID: ComposerOutboxItem] = [:]
  @ObservationIgnored private var preHydrationPurgedAccountDIDs: Set<String> = []
  private(set) var lastPauseEvent: ComposerOutboxPauseEvent?
  // Coalesce only within the account whose publish and cleanup callbacks are running.
  private struct DrainRequest: Equatable {
    let target: UUID?
    let forceRetry: Bool
    let maxItems: Int?
  }

  private final class Drain {
    var pendingRetryRequests: [DrainRequest] = []
  }

  @ObservationIgnored private var activeDrains: [String: Drain] = [:]

  /// True when any queued item exists across accounts.
  var hasPendingItems: Bool {
    !items.isEmpty
  }

  /// True when at least one non-paused item is eligible for automatic or background retry.
  var hasRetryableItems: Bool {
    items.contains { $0.status != .paused }
  }

  /// True when in-memory state has mutations not yet durably written to disk.
  var hasUnpersistedChanges: Bool {
    persistedRevision < persistenceRevision
  }

  /// Draft photo/video URLs currently held by queued outbox items, protecting them from
  /// `DraftImageFileJanitor` while in memory.
  var heldDraftMediaURLStrings: [String] {
    items.flatMap { $0.draft.referencedFileURLStrings }
      + firstWrites.flatMap { $0.item.draft.referencedFileURLStrings }
      + reservedEdits.values.flatMap { $0.draft.referencedFileURLStrings }
  }

  /// Legacy location in Documents from builds predating protected Application Support storage.
  nonisolated static var legacyQueueFileURL: URL? {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
      .appendingPathComponent("composer_outbox.json")
  }

  /// Where the queue is stored. `DraftImageFileJanitor` scans this file so queued photos
  /// remain protected on disk.
  nonisolated static var queueFileURL: URL {
    let base = FileManager.default.urls(
      for: .applicationSupportDirectory,
      in: .userDomainMask
    ).first ?? FileManager.default.temporaryDirectory
    return base
      .appendingPathComponent("Catbird", isDirectory: true)
      .appendingPathComponent("composer_outbox.json")
  }

  init(
    queueURL: URL? = nil,
    legacyQueueURL: URL? = nil,
    saveItems: (@MainActor ([ComposerOutboxItem], UInt64) async -> Bool)? = nil,
    now: @escaping @MainActor () -> Date = { Date() },
    isConnectedProvider: @escaping @MainActor () -> Bool = { NetworkMonitor.shared.isConnected },
    publishHandler: @escaping @MainActor (ComposerOutboxItem, AppState) async throws -> Void = { item, appState in
      try await PostComposerViewModel.publishOutboxDraft(
        item.draft,
        accountDID: item.accountDID,
        recordKeys: item.recordKeys,
        appState: appState
      )
    },
    feedbackHandler: @escaping @MainActor () -> Void = { CatbirdFeedback.play(.postPublished) }
  ) {
    self.configuredQueueURL = queueURL
    let store = ComposerOutboxStore(queueURL: queueURL, legacyQueueURL: legacyQueueURL)
    self.store = store
    self.saveItems = saveItems ?? { items, revision in await store.save(items, revision: revision) }
    self.now = now
    self.isConnectedProvider = isConnectedProvider
    self.defaultPublishHandler = publishHandler
    self.feedbackHandler = feedbackHandler
    Self.registerLiveInstance(self)
    LiveDraftMediaReferences.register(self)
    self.hydrationTask = Task { [weak self] in
      await self?.performInitialLoad()
    }
  }

  /// Suspends until initial asynchronous hydration from disk has completed.
  func ensureLoaded() async {
    if isLoaded { return }
    await hydrationTask?.value
  }

  /// Suspends until initial hydration and all pending background disk writes have completed.
  /// Retries any unpersisted changes if a previous write failed.
  /// Returns `true` if all changes are durably persisted on disk.
  @discardableResult
  func flushPersistence() async -> Bool {
    await ensureLoaded()
    retryPendingPersistIfNeeded()
    while let task = persistTask {
      let succeeded = await task.value
      if !succeeded {
        return false
      }
    }
    return !hasUnpersistedChanges && lastPersistSucceeded
  }

  /// Flushes pending persistence on any live `ComposerOutbox` backed by `queueURL` without
  /// forcing `ComposerOutbox.shared` to initialize if it is not yet active.
  nonisolated static func flushPersistence(for queueURL: URL) async {
    let standardizedTarget = queueURL.standardizedFileURL
    let defaultStandardized = Self.queueFileURL.standardizedFileURL
    let matchingOutboxes: [ComposerOutbox] = await MainActor.run {
      liveInstances = liveInstances.filter { $0.value.outbox != nil }
      return liveInstances.values.compactMap { box in
        guard let outbox = box.outbox else { return nil }
        let outboxStandardized = outbox.configuredQueueURL?.standardizedFileURL ?? defaultStandardized
        return outboxStandardized == standardizedTarget ? outbox : nil
      }
    }
    for outbox in matchingOutboxes {
      await outbox.flushPersistence()
    }
  }

  private static func registerLiveInstance(_ outbox: ComposerOutbox) {
    liveInstances = liveInstances.filter { $0.value.outbox != nil }
    liveInstances[ObjectIdentifier(outbox)] = WeakOutboxBox(outbox: outbox)
  }

  // MARK: - Account-Scoped Queries

  func items(for accountDID: String) -> [ComposerOutboxItem] {
    guard !accountDID.isEmpty else { return [] }
    return items.filter { $0.accountDID == accountDID }
  }

  /// A displayed banner or confirmation can outlive a network retry or account change.
  func actionableItem(id: UUID, for accountDID: String) -> ComposerOutboxItem? {
    guard !accountDID.isEmpty, removals[id] == nil else { return nil }
    return items.first { $0.id == id && $0.accountDID == accountDID && $0.status != .sending }
  }

  func hasPendingItems(for accountDID: String) -> Bool {
    !items(for: accountDID).isEmpty
  }

  func hasRetryableItems(for accountDID: String) -> Bool {
    items.contains { $0.accountDID == accountDID && $0.status != .paused }
  }

  /// Number of non-paused items (pending or sending) queued for `accountDID`.
  func pendingItemCount(for accountDID: String) -> Int {
    guard !accountDID.isEmpty else { return 0 }
    return items.reduce(into: 0) { count, item in
      if item.accountDID == accountDID && item.status != .paused {
        count += 1
      }
    }
  }

  /// Number of paused items requiring user attention for `accountDID`.
  func pausedItemCount(for accountDID: String) -> Int {
    guard !accountDID.isEmpty else { return 0 }
    return items.reduce(into: 0) { count, item in
      if item.accountDID == accountDID && item.status == .paused {
        count += 1
      }
    }
  }

  // MARK: - Enqueue & Management

  @discardableResult
  func enqueue(
    draft: PostComposerDraft,
    accountDID: String,
    recordKeys: [String] = []
  ) async -> ComposerOutboxItem? {
    let resolvedKeys: [String]
    if !recordKeys.isEmpty {
      resolvedKeys = recordKeys
    } else {
      let keyCount = draft.isThreadMode ? max(1, draft.threadEntries.count) : 1
      var generated: [String] = []
      generated.reserveCapacity(keyCount)
      for _ in 0..<keyCount {
        generated.append(await TIDGenerator.nextTID().description)
      }
      resolvedKeys = generated
    }

    return await enqueuePrepared(draft: draft, accountDID: accountDID, recordKeys: resolvedKeys)
  }

  /// Appends a prepared draft to the outbox and awaits durable disk persistence.
  /// Rolls back the in-memory item and returns `nil` if the write fails.
  @discardableResult
  func enqueuePrepared(
    draft: PostComposerDraft,
    accountDID: String,
    recordKeys: [String]
  ) async -> ComposerOutboxItem? {
    guard !accountDID.isEmpty, !recordKeys.isEmpty, draft.poll == nil,
      draft.circleDestination == nil
    else { return nil }
    let item = ComposerOutboxItem(
      id: UUID(),
      accountDID: accountDID,
      draft: draft,
      recordKeys: recordKeys,
      createdAt: now(),
      attemptCount: 0,
      nextRetryAt: nil,
      status: .pending,
      lastErrorMessage: nil
    )
    let write = ItemWrite(item)
    firstWrites.append(write)
    recordMutationAndSchedulePersist()
    await flushPersistence()
    guard write.saved else { return nil }

    logger.info(
      "Outbox: enqueued \(item.isThread ? "thread" : "post") id=\(item.id.uuidString) rkeys=\(recordKeys.count)")
    return item
  }

  @discardableResult
  func discard(id: UUID, cleanupMedia: @MainActor (Set<String>) -> Void) async -> Bool {
    guard let removed = await removeDurably(id: id) else { return false }
    let mediaURLs = removed.referencedFileURLStrings
    if !mediaURLs.isEmpty { cleanupMedia(mediaURLs) }
    return true
  }

  /// Removes every queued item belonging to `accountDID`, persists the updated queue
  /// (removing the file when empty), and invokes `cleanupMedia` with the union of removed
  /// referenced file URLs. Returns the removed referenced file URLs.
  @discardableResult
  func removeAll(
    accountDID: String,
    cleanupMedia: (@MainActor (Set<String>) -> Void)? = nil
  ) -> Set<String> {
    guard !accountDID.isEmpty else { return [] }
    if !isLoaded {
      preHydrationPurgedAccountDIDs.insert(accountDID)
      needsPersistAfterHydration = true
    }
    let removedItems =
      items.filter { $0.accountDID == accountDID }
      + firstWrites.map(\.item).filter { $0.accountDID == accountDID }
      + reservedEdits.values.filter { $0.accountDID == accountDID }
    guard !removedItems.isEmpty else { return [] }

    items.removeAll { $0.accountDID == accountDID }
    removals = removals.filter { $0.value.item.accountDID != accountDID }
    reservedEdits = reservedEdits.filter { $0.value.accountDID != accountDID }
    firstWrites.removeAll { $0.item.accountDID == accountDID }
    recordMutationAndSchedulePersist()

    let removedMediaURLs = removedItems.reduce(into: Set<String>()) { result, item in
      result.formUnion(item.referencedFileURLStrings)
    }
    logger.info("Outbox: purged \(removedItems.count) item(s) for departed account")
    if !removedMediaURLs.isEmpty {
      cleanupMedia?(removedMediaURLs)
    }
    return removedMediaURLs
  }

  /// Hold the original until the editor or a closed scene's archive owns it.
  /// Purging the account revokes this reservation even after the queue write completes.
  func moveToEditor(_ item: ComposerOutboxItem, session: SceneComposerEditingSession) async throws
    -> ComposerDraftClaim?
  {
    let id = item.id
    guard reservedEdits[id] == nil, let item = actionableItem(id: id, for: session.accountDID) else { return nil }
    reservedEdits[id] = item
    defer {
      reservedEdits[id] = nil
      LiveDraftMediaReferences.recordMutation()
    }
    return try await session.beginOutboxEdit(draft: item.draft) {
      let removed = await self.takeForEditing(id: id)
      return removed != nil && self.reservedEdits[id] != nil
    } restorePaused: {
      guard var original = self.reservedEdits[id] else { return true }
      original.status = .paused
      self.items.append(original)
      self.recordMutationAndSchedulePersist()
      return await self.flushPersistence()
    }
  }

  /// Removes an item from the outbox without deleting its media files.
  /// Callers MUST install `item.draft` into a live `SceneComposerEditingSession` first so
  /// `LiveDraftMediaReferences` continues protecting the media files.
  @discardableResult
  func takeForEditing(id: UUID) async -> ComposerOutboxItem? {
    await removeDurably(id: id)
  }

  /// Keep the item in its original position and protect all media until
  /// the store acknowledges the snapshot that omitted it.
  private func removeDurably(id: UUID) async -> ComposerOutboxItem? {
    await ensureLoaded()
    guard removals[id] == nil, let item = items.first(where: { $0.id == id && $0.status != .sending })
    else { return nil }
    let write = ItemWrite(item)
    removals[id] = write
    recordMutationAndSchedulePersist()
    await flushPersistence()
    return write.saved ? item : nil
  }

  /// Resets backoff/paused state for a single item and attempts to publish it immediately.
  func retryNow(id: UUID, appState: AppState) async {
    await ensureLoaded()
    guard !appState.isAccountSwitchSuspended, removals[id] == nil,
      let index = items.firstIndex(where: { $0.id == id }),
      items[index].accountDID == appState.userDID, items[index].status != .sending
    else { return }
    if items[index].attemptCount >= Self.maxRetryAttempts {
      items[index].attemptCount = 0
    }
    items[index].status = .pending
    items[index].nextRetryAt = nil
    items[index].lastErrorMessage = nil
    recordMutationAndSchedulePersist()
    await processAll(appState: appState, targetItemID: id, forceRetry: true)
  }

  /// Unpauses and retries all items for the active account immediately.
  func retryAll(for accountDID: String, appState: AppState) async {
    await ensureLoaded()
    guard accountDID == appState.userDID, !appState.isAccountSwitchSuspended else { return }
    var mutated = false
    for index in items.indices where items[index].accountDID == accountDID && removals[items[index].id] == nil {
      if items[index].attemptCount >= Self.maxRetryAttempts {
        items[index].attemptCount = 0
        mutated = true
      }
      if items[index].status == .paused || items[index].nextRetryAt != nil {
        items[index].status = .pending
        items[index].nextRetryAt = nil
        items[index].lastErrorMessage = nil
        mutated = true
      }
    }
    if mutated {
      recordMutationAndSchedulePersist()
    }
    await processAll(appState: appState, forceRetry: true)
  }

  // MARK: - Draining

  /// Drains eligible outbox items for `appState.userDID`.
  func processAll(
    appState: AppState,
    maxItems: Int? = nil,
    targetItemID: UUID? = nil,
    forceRetry: Bool = false
  ) async {
    guard !appState.isAccountSwitchSuspended else { return }
    let publishHandler = defaultPublishHandler
    await processAll(
      accountDID: appState.userDID,
      maxItems: maxItems,
      targetItemID: targetItemID,
      forceRetry: forceRetry,
      publish: { item in
        try await publishHandler(item, appState)
      },
      cleanupMedia: { mediaURLs in
        appState.composerDraftManager.removeUnreferencedDraftImageFiles(mediaURLs)
      }
    )
  }

  /// Core drain engine parameterized for deterministic unit testing.
  func processAll(
    accountDID: String,
    maxItems: Int? = nil,
    targetItemID: UUID? = nil,
    forceRetry: Bool = false,
    isOffline: Bool? = nil,
    publish: @MainActor (ComposerOutboxItem) async throws -> Void,
    cleanupMedia: @MainActor (Set<String>) -> Void
  ) async {
    guard !accountDID.isEmpty else { return }
    var request = DrainRequest(target: targetItemID, forceRetry: forceRetry, maxItems: maxItems)
    if let active = activeDrains[accountDID] {
      if !active.pendingRetryRequests.contains(request) { active.pendingRetryRequests.append(request) }
      logger.debug("Outbox: coalesced concurrent drain request into follow-up pass")
      return
    }

    let drain = Drain()
    activeDrains[accountDID] = drain
    defer { activeDrains[accountDID] = nil }

    while !Task.isCancelled {
      // Publishing suspends. A reconnect may have requested another pass while
      // a new post, removal or retry decision was still being written.
      guard await flushPersistence(), !Task.isCancelled else { return }
      let batchIDs = eligibleBatch(for: accountDID, request: request)
      for itemID in batchIDs {
        if Task.isCancelled {
          break
        }

        // An edit may have paused this ID while an earlier item was publishing.
        guard removals[itemID] == nil, reservedEdits[itemID] == nil,
          let startIndex = items.firstIndex(where: { $0.id == itemID }),
          items[startIndex].accountDID == accountDID, items[startIndex].status != .paused
        else {
          continue
        }

        items[startIndex].status = .sending
        let snapshot = items[startIndex]

        do {
          try await publish(snapshot)

          completePublication(of: itemID, cleanupMedia: cleanupMedia)
        } catch {
          handlePublishFailure(error, item: snapshot, isOffline: isOffline)
        }
      }

      guard !drain.pendingRetryRequests.isEmpty else { return }
      request = drain.pendingRetryRequests.removeFirst()
    }
  }

  private func completePublication(of itemID: UUID, cleanupMedia: @MainActor (Set<String>) -> Void) {
    guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
    let publishedItem = items.remove(at: index)
    recordMutationAndSchedulePersist()
    logger.info("Outbox: published item id=\(publishedItem.id.uuidString)")
    feedbackHandler()
    let mediaURLs = publishedItem.referencedFileURLStrings
    if !mediaURLs.isEmpty {
      cleanupMedia(mediaURLs)
    }
  }

  private func eligibleBatch(for accountDID: String, request: DrainRequest) -> [UUID] {
    let currentTime = now()
    let eligibleIDs: [UUID] = items.compactMap { item in
      guard item.accountDID == accountDID else { return nil }
      if let target = request.target, item.id != target { return nil }
      // Reconnecting skips backoff. Only an explicit retry can unpause an item.
      guard item.status != .paused else { return nil }
      if !request.forceRetry, let nextRetryAt = item.nextRetryAt, nextRetryAt > currentTime {
        return nil
      }
      return item.id
    }

    let cap = request.maxItems.map { max(0, $0) } ?? eligibleIDs.count
    let batchIDs = Array(eligibleIDs.prefix(cap))
    if batchIDs.count < eligibleIDs.count {
      logger.info(
        "Outbox: processing bounded batch size=\(batchIDs.count) remaining=\(eligibleIDs.count - batchIDs.count)")
    }
    return batchIDs
  }

  private func handlePublishFailure(_ error: Error, item: ComposerOutboxItem, isOffline: Bool?) {
    let itemID = item.id
    guard let failIndex = items.firstIndex(where: { $0.id == itemID }) else {
      return
    }
    let offline = isOffline ?? !isConnectedProvider()
    let disposition = PostComposerErrorClassifier.classify(error, isOffline: offline)

    switch disposition {
    case .cancelled:
      items[failIndex].status = .pending
      logger.debug("Outbox: publish cancelled for item id=\(itemID.uuidString)")
    case .terminal:
      items[failIndex].status = .paused
      items[failIndex].nextRetryAt = nil
      items[failIndex].lastErrorMessage =
        PostComposerErrorCopy.message(
          for: error,
          isThread: item.isThread
        )
        ?? String(
          localized: "This post couldn’t be sent. Edit it or try again.",
          comment: "Fallback error message when a queued outbox post hits a terminal failure."
        )
      emitPauseEvent(for: items[failIndex])
      logger.error("Outbox: paused item id=\(itemID.uuidString) after terminal error: \(error.localizedDescription)")
    case .transient:
      let nextAttempt = items[failIndex].attemptCount + 1
      items[failIndex].attemptCount = nextAttempt
      let copy = PostComposerErrorCopy.message(for: error, isThread: item.isThread)
      items[failIndex].lastErrorMessage = copy
      if nextAttempt >= Self.maxRetryAttempts {
        items[failIndex].status = .paused
        items[failIndex].nextRetryAt = nil
        emitPauseEvent(for: items[failIndex])
        logger.warning("Outbox: paused item id=\(itemID.uuidString) after \(nextAttempt) transient attempts")
      } else {
        items[failIndex].status = .pending
        let delay = Self.backoffDelay(forAttempt: nextAttempt)
        items[failIndex].nextRetryAt = now().addingTimeInterval(delay)
        logger.info("Outbox: scheduled retry #\(nextAttempt) for item id=\(itemID.uuidString) in \(Int(delay))s")
      }
    }
    recordMutationAndSchedulePersist()
  }

  static func backoffDelay(forAttempt attempt: Int) -> TimeInterval {
    let clamped = max(1, attempt)
    let multiplier = pow(2.0, Double(clamped - 1))
    return min(baseBackoffSeconds * multiplier, maxBackoffSeconds)
  }

  private func emitPauseEvent(for item: ComposerOutboxItem) {
    lastPauseEvent = ComposerOutboxPauseEvent(
      itemID: item.id,
      accountDID: item.accountDID,
      isThread: item.isThread,
      errorMessage: item.lastErrorMessage
    )
  }

  // MARK: - Persistence Coordination

  private func recordMutationAndSchedulePersist() {
    persistenceRevision &+= 1
    LiveDraftMediaReferences.recordMutation()
    schedulePersist()
  }

  private func performInitialLoad() async {
    let loadedItems = await store.load()
    applyHydratedItems(loadedItems)
  }

  private func applyHydratedItems(_ loadedItems: [ComposerOutboxItem]) {
    guard !isLoaded else { return }
    let existingIDs = Set(items.map(\.id))
    let filteredLoaded = loadedItems.filter { item in
      !existingIDs.contains(item.id)
        && !preHydrationPurgedAccountDIDs.contains(item.accountDID)
    }
    let droppedAnyLoadedItem = filteredLoaded.count != loadedItems.count
    if !filteredLoaded.isEmpty {
      items = filteredLoaded + items
      LiveDraftMediaReferences.recordMutation()
    }
    isLoaded = true
    preHydrationPurgedAccountDIDs.removeAll()

    if needsPersistAfterHydration || droppedAnyLoadedItem {
      needsPersistAfterHydration = false
      if persistenceRevision == persistedRevision {
        persistenceRevision &+= 1
      }
      schedulePersist()
    }
  }

  private func schedulePersist() {
    guard isLoaded else {
      needsPersistAfterHydration = true
      return
    }
    if persistTask != nil {
      return
    }
    persistTask = Task { [weak self] in
      guard let self else { return true }
      return await self.runPersistLoop()
    }
  }

  private func retryPendingPersistIfNeeded() {
    if persistTask == nil && hasUnpersistedChanges {
      schedulePersist()
    }
  }

  private func acceptFirstWrites(in snapshotIDs: Set<UUID>) {
    // A purge can remove staged items while the disk actor is saving. Never
    // copy a departed account's rows back from the old snapshot.
    let accepted = firstWrites.filter { snapshotIDs.contains($0.item.id) }
    guard !accepted.isEmpty else { return }
    firstWrites.removeAll { snapshotIDs.contains($0.item.id) }
    for write in accepted { write.saved = true }
    items.append(contentsOf: accepted.map(\.item))
  }

  private func rollBackFirstWrites() {
    guard !firstWrites.isEmpty else { return }
    // Each staged post adds one revision. Leave unrelated changes dirty so a
    // later flush retries them, but never retries an enqueue returned to its editor.
    if persistenceRevision - persistedRevision == UInt64(firstWrites.count) {
      persistenceRevision = persistedRevision
    }
    firstWrites.removeAll()
    LiveDraftMediaReferences.recordMutation()
  }

  private func runPersistLoop() async -> Bool {
    var overallResult = true
    while persistedRevision < persistenceRevision {
      let targetRevision = persistenceRevision
      let staged = firstWrites.map(\.item)
      let removingIDs = Set(removals.keys)
      let retained = items.filter { !removingIDs.contains($0.id) }
      let succeeded = await saveItems(retained + staged, targetRevision)
      overallResult = succeeded
      if succeeded {
        persistedRevision = max(persistedRevision, targetRevision)
        if !removingIDs.isEmpty {
          items.removeAll { removingIDs.contains($0.id) }
          for id in removingIDs { removals.removeValue(forKey: id)?.saved = true }
          LiveDraftMediaReferences.recordMutation()
        }
        acceptFirstWrites(in: Set(staged.map(\.id)))
      } else {
        // No later flush should enact an edit or discard that returned failure.
        removals.removeAll()
        rollBackFirstWrites()
        break
      }
    }
    lastPersistSucceeded = overallResult || !hasUnpersistedChanges
    persistTask = nil
    if overallResult && persistedRevision < persistenceRevision {
      schedulePersist()
    }
    return overallResult
  }
}
