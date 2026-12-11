import Foundation
import Observation
import os
import Petrel

/// A queued post or thread waiting to publish after a transient network failure.
/// Stores a full-fidelity `PostComposerDraft` snapshot, account scope, retry state,
/// and pre-assigned AT Protocol TID record keys for idempotent retries.
struct ComposerOutboxItem: Codable, Identifiable, Equatable {
  enum State: String, Codable, Equatable, Sendable {
    case pending
    case publishing
    case paused
  }

  let id: UUID
  let accountDID: String
  let draft: PostComposerDraft
  let createdAt: Date
  var attemptCount: Int
  var nextRetryAt: Date?
  var state: State
  var lastErrorMessage: String?
  let recordKeys: [String]

  var isThread: Bool {
    draft.isThreadMode && draft.threadEntries.count > 1
  }

  var isPaused: Bool {
    state == .paused
  }

  var referencedFileURLStrings: [String] {
    draft.referencedFileURLStrings
  }

  var previewText: String {
    let primaryText = draft.postText.trimmingCharacters(in: .whitespacesAndNewlines)
    if !primaryText.isEmpty {
      return primaryText
    }
    if let firstNonEmpty = draft.threadEntries
      .map({ $0.text.trimmingCharacters(in: .whitespacesAndNewlines) })
      .first(where: { !$0.isEmpty }) {
      return firstNonEmpty
    }
    if !draft.mediaItems.isEmpty || draft.threadEntries.contains(where: { !$0.mediaItems.isEmpty }) {
      return String(localized: "Photo post", comment: "Fallback preview label for a queued post containing photos without text")
    }
    if draft.videoItem != nil || draft.threadEntries.contains(where: { $0.videoItem != nil }) {
      return String(localized: "Video post", comment: "Fallback preview label for a queued post containing a video without text")
    }
    if draft.selectedGif != nil || draft.threadEntries.contains(where: { $0.selectedGif != nil }) {
      return String(localized: "GIF post", comment: "Fallback preview label for a queued post containing a GIF without text")
    }
    return isThread
      ? String(localized: "Queued thread", comment: "Fallback preview label for a queued thread")
      : String(localized: "Queued post", comment: "Fallback preview label for a queued post")
  }

  init(
    id: UUID = UUID(),
    accountDID: String,
    draft: PostComposerDraft,
    createdAt: Date = Date(),
    attemptCount: Int = 0,
    nextRetryAt: Date? = nil,
    state: State = .pending,
    lastErrorMessage: String? = nil,
    recordKeys: [String] = []
  ) {
    self.id = id
    self.accountDID = accountDID
    self.draft = draft
    self.createdAt = createdAt
    self.attemptCount = attemptCount
    self.nextRetryAt = nextRetryAt
    self.state = state
    self.lastErrorMessage = lastErrorMessage
    self.recordKeys = recordKeys
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(UUID.self, forKey: .id)
    accountDID = try container.decode(String.self, forKey: .accountDID)
    draft = try container.decode(PostComposerDraft.self, forKey: .draft)
    createdAt = try container.decode(Date.self, forKey: .createdAt)
    attemptCount = try container.decodeIfPresent(Int.self, forKey: .attemptCount) ?? 0
    nextRetryAt = try container.decodeIfPresent(Date.self, forKey: .nextRetryAt)
    let decodedState = try container.decodeIfPresent(State.self, forKey: .state) ?? .pending
    // An item interrupted mid-publish before app termination resumes as pending.
    state = decodedState == .publishing ? .pending : decodedState
    lastErrorMessage = try container.decodeIfPresent(String.self, forKey: .lastErrorMessage)
    recordKeys = try container.decodeIfPresent([String].self, forKey: .recordKeys) ?? []
  }
}

/// Account-scoped, JSON-backed outbox for full-fidelity offline retries.
/// Registers with `LiveDraftMediaReferences` so queued draft photos stay protected
/// both in memory and on disk in `composer_outbox.json`.
@MainActor
@Observable
final class ComposerOutbox: DraftMediaReferenceHolder {
  static let shared = ComposerOutbox()
  static let defaultMaxRetryAttempts = 5
  static let defaultBaseBackoffSeconds: TimeInterval = 15
  static let maxBackoffSeconds: TimeInterval = 30 * 60

  private(set) var items: [ComposerOutboxItem] = []
  private(set) var isProcessing = false

  @ObservationIgnored private let logger = Logger(subsystem: "blue.catbird", category: "ComposerOutbox")
  @ObservationIgnored private let queueURL: URL
  @ObservationIgnored private let maxRetryAttempts: Int
  @ObservationIgnored private let baseBackoffSeconds: TimeInterval
  @ObservationIgnored private let nowProvider: @MainActor () -> Date
  @ObservationIgnored private let publisher: @MainActor (ComposerOutboxItem, AppState) async throws -> Void
  @ObservationIgnored private let cleanupHandler: @MainActor (Set<String>, AppState?) -> Void
  @ObservationIgnored private let onScheduleBackgroundRetry: @MainActor () -> Void
  @ObservationIgnored private let onCancelBackgroundRetry: @MainActor () -> Void
  @ObservationIgnored private let onPublishedFeedback: @MainActor () -> Void
  @ObservationIgnored private var pendingDrainPass: (appState: AppState, ignoreBackoff: Bool)?

  /// Whether any queued item across any account is actively awaiting automatic retry.
  var hasPendingItems: Bool {
    items.contains { $0.state != .paused }
  }

  /// Draft media file URLs currently owned by queued items (for `DraftImageFileJanitor`).
  var heldDraftMediaURLStrings: [String] {
    items.flatMap(\.referencedFileURLStrings)
  }

  /// Earliest scheduled retry date among pending items, used to hint background refresh timing.
  var earliestNextRetryDate: Date? {
    items
      .filter { $0.state == .pending }
      .compactMap(\.nextRetryAt)
      .min()
  }

  /// Where the queue is stored. `DraftImageFileJanitor` scans this file so queued photos
  /// stay protected on disk.
  nonisolated static var queueFileURL: URL {
    let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    return dir.appendingPathComponent("composer_outbox.json")
  }

  init(
    queueURL: URL = ComposerOutbox.queueFileURL,
    maxRetryAttempts: Int = ComposerOutbox.defaultMaxRetryAttempts,
    baseBackoffSeconds: TimeInterval = ComposerOutbox.defaultBaseBackoffSeconds,
    nowProvider: @escaping @MainActor () -> Date = { Date() },
    publisher: (@MainActor (ComposerOutboxItem, AppState) async throws -> Void)? = nil,
    cleanupHandler: (@MainActor (Set<String>, AppState?) -> Void)? = nil,
    onScheduleBackgroundRetry: (@MainActor () -> Void)? = nil,
    onCancelBackgroundRetry: (@MainActor () -> Void)? = nil,
    onPublishedFeedback: (@MainActor () -> Void)? = nil
  ) {
    self.queueURL = queueURL
    self.maxRetryAttempts = max(1, maxRetryAttempts)
    self.baseBackoffSeconds = max(1, baseBackoffSeconds)
    self.nowProvider = nowProvider
    self.publisher = publisher ?? { item, appState in
      try await ComposerDraftPublisher.publish(item: item, appState: appState)
    }
    self.cleanupHandler = cleanupHandler ?? { urlStrings, appState in
      guard !urlStrings.isEmpty else { return }
      appState?.composerDraftManager.removeUnreferencedDraftImageFiles(
        urlStrings,
        recoveryDefaults: .standard
      )
    }
    self.onScheduleBackgroundRetry = onScheduleBackgroundRetry ?? {
      #if os(iOS)
      if #available(iOS 13.0, *) {
        BGTaskSchedulerManager.schedule()
      }
      #endif
    }
    self.onCancelBackgroundRetry = onCancelBackgroundRetry ?? {
      #if os(iOS)
      if #available(iOS 13.0, *) {
        BGTaskSchedulerManager.cancel()
      }
      #endif
    }
    self.onPublishedFeedback = onPublishedFeedback ?? {
      CatbirdFeedback.play(.postPublished)
    }

    load()
    LiveDraftMediaReferences.register(self)
  }

  // MARK: - Account-Scoped Queries

  func items(for accountDID: String) -> [ComposerOutboxItem] {
    items.filter { $0.accountDID == accountDID }
  }

  func pendingItems(for accountDID: String) -> [ComposerOutboxItem] {
    items.filter { $0.accountDID == accountDID && $0.state != .paused }
  }

  func pausedItems(for accountDID: String) -> [ComposerOutboxItem] {
    items.filter { $0.accountDID == accountDID && $0.state == .paused }
  }

  func hasItems(for accountDID: String) -> Bool {
    items.contains { $0.accountDID == accountDID }
  }

  func hasPendingItems(for accountDID: String) -> Bool {
    items.contains { $0.accountDID == accountDID && $0.state != .paused }
  }

  // MARK: - Queue Mutations

  @discardableResult
  func enqueue(
    draft: PostComposerDraft,
    accountDID: String,
    recordKeys: [String] = []
  ) async -> ComposerOutboxItem {
    let requiredKeys = ComposerDraftPublisher.requiredRecordKeyCount(for: draft)
    let assignedKeys: [String]
    if recordKeys.count == requiredKeys, recordKeys.allSatisfy({ !$0.isEmpty }) {
      assignedKeys = recordKeys
    } else {
      var generated: [String] = []
      generated.reserveCapacity(requiredKeys)
      for _ in 0..<requiredKeys {
        generated.append(await TIDGenerator.nextTID().description)
      }
      assignedKeys = generated
    }

    let item = ComposerOutboxItem(
      id: UUID(),
      accountDID: accountDID,
      draft: draft,
      createdAt: nowProvider(),
      attemptCount: 0,
      nextRetryAt: nil,
      state: .pending,
      lastErrorMessage: nil,
      recordKeys: assignedKeys
    )
    items.append(item)
    persist()
    onScheduleBackgroundRetry()
    logger.info(
      "Outbox: enqueued \(item.isThread ? "thread" : "post") id=\(item.id.uuidString, privacy: .public) keys=\(assignedKeys.count)"
    )
    return item
  }

  /// Removes and returns an item so the caller can reopen its draft in the composer
  /// without deleting its referenced media files.
  @discardableResult
  func takeForEditing(id: UUID) -> ComposerOutboxItem? {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
    let removed = items.remove(at: index)
    persist()
    if !hasPendingItems {
      onCancelBackgroundRetry()
    }
    logger.info("Outbox: removed item for editing id=\(id.uuidString, privacy: .public)")
    return removed
  }

  /// Permanently discards a queued item and hands its media files to `DraftImageFileJanitor`.
  func discard(id: UUID, appState: AppState? = nil) {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return }
    let removed = items.remove(at: index)
    persist()
    let mediaURLs = Set(removed.referencedFileURLStrings)
    if !mediaURLs.isEmpty {
      cleanupHandler(mediaURLs, appState)
    }
    if !hasPendingItems {
      onCancelBackgroundRetry()
    }
    logger.info("Outbox: discarded item id=\(id.uuidString, privacy: .public)")
  }

  /// Resets an item (even if paused or backed off) and attempts immediate publication.
  func retryNow(id: UUID, appState: AppState) async {
    guard let index = items.firstIndex(where: { $0.id == id }),
          items[index].accountDID == appState.userDID else { return }
    items[index].state = .pending
    items[index].nextRetryAt = nil
    items[index].lastErrorMessage = nil
    if items[index].attemptCount >= maxRetryAttempts {
      items[index].attemptCount = 0
    }
    persist()
    await processAll(appState: appState, ignoreBackoff: true, targetItemID: id)
  }

  // MARK: - Processing

  /// Drains eligible items belonging to `appState.userDID`.
  func processAll(
    appState: AppState,
    maxItems: Int? = nil,
    ignoreBackoff: Bool = false,
    targetItemID: UUID? = nil
  ) async {
    guard !isProcessing else {
      if targetItemID == nil {
        let mergedIgnore = (pendingDrainPass?.ignoreBackoff ?? false) || ignoreBackoff
        pendingDrainPass = (appState: appState, ignoreBackoff: mergedIgnore)
      }
      return
    }

    isProcessing = true
    defer { isProcessing = false }

    await drainPass(
      appState: appState,
      maxItems: maxItems,
      ignoreBackoff: ignoreBackoff,
      targetItemID: targetItemID
    )

    if let followUp = pendingDrainPass, !Task.isCancelled {
      pendingDrainPass = nil
      await drainPass(
        appState: followUp.appState,
        maxItems: maxItems,
        ignoreBackoff: followUp.ignoreBackoff,
        targetItemID: nil
      )
    }
  }

  private func drainPass(
    appState: AppState,
    maxItems: Int?,
    ignoreBackoff: Bool,
    targetItemID: UUID?
  ) async {
    let activeDID = appState.userDID
    guard !activeDID.isEmpty, !appState.isAccountSwitchSuspended else { return }

    let now = nowProvider()
    let eligibleIDs = items.compactMap { item -> UUID? in
      guard item.accountDID == activeDID else { return nil }
      if let targetItemID, item.id != targetItemID { return nil }
      guard item.state == .pending else { return nil }
      if !ignoreBackoff, let nextRetryAt = item.nextRetryAt, nextRetryAt > now {
        return nil
      }
      return item.id
    }

    let cap = maxItems.map { max(0, $0) } ?? eligibleIDs.count
    let batchIDs = Array(eligibleIDs.prefix(cap))
    guard !batchIDs.isEmpty else { return }

    logger.info("Outbox: processing \(batchIDs.count) item(s) for active account")

    for itemID in batchIDs {
      if Task.isCancelled {
        logger.info("Outbox: processing cancelled")
        break
      }
      // Account may have switched while awaiting a previous item.
      guard appState.userDID == activeDID, !appState.isAccountSwitchSuspended else {
        logger.info("Outbox: stopping drain after account switch")
        break
      }
      guard let index = items.firstIndex(where: { $0.id == itemID }),
            items[index].accountDID == activeDID,
            items[index].state == .pending else {
        continue
      }

      items[index].state = .publishing
      let snapshot = items[index]

      do {
        try await publisher(snapshot, appState)

        // Remove the published item and persist before running media cleanup so the
        // janitor sees the updated queue file and live reference set.
        if let currentIndex = items.firstIndex(where: { $0.id == itemID }) {
          items.remove(at: currentIndex)
        }
        persist()
        onPublishedFeedback()

        let ownedMedia = Set(snapshot.referencedFileURLStrings)
        if !ownedMedia.isEmpty {
          cleanupHandler(ownedMedia, appState)
        }
        logger.info("Outbox: published item id=\(itemID.uuidString, privacy: .public)")
      } catch {
        handleFailure(error, for: itemID, appState: appState)
      }
    }

    if hasPendingItems {
      onScheduleBackgroundRetry()
    } else {
      onCancelBackgroundRetry()
    }
  }

  private func handleFailure(_ error: Error, for itemID: UUID, appState: AppState) {
    guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
    let disposition = PostComposerRetryClassifier.classify(
      error,
      isNetworkConnected: appState.networkMonitor.isConnected
    )

    switch disposition {
    case .cancelled:
      items[index].state = .pending
      logger.info("Outbox: item cancelled mid-flight id=\(itemID.uuidString, privacy: .public)")
    case .terminal:
      items[index].state = .paused
      items[index].nextRetryAt = nil
      items[index].lastErrorMessage = PostComposerErrorCopy.message(
        for: error,
        isThread: items[index].isThread
      ) ?? String(localized: "This post couldn’t be sent. Edit or retry it when ready.", comment: "Fallback message when a queued post pauses after a permanent error")
      logger.error("Outbox: paused item after terminal error id=\(itemID.uuidString, privacy: .public) error=\(String(describing: error), privacy: .public)")
    case .transient:
      items[index].attemptCount += 1
      let errorMessage = PostComposerErrorCopy.message(
        for: error,
        isThread: items[index].isThread
      )
      items[index].lastErrorMessage = errorMessage
      if items[index].attemptCount >= maxRetryAttempts {
        items[index].state = .paused
        items[index].nextRetryAt = nil
        logger.warning("Outbox: paused item after reaching retry cap (\(self.maxRetryAttempts)) id=\(itemID.uuidString, privacy: .public)")
      } else {
        items[index].state = .pending
        let delay = backoffDelay(forAttempt: items[index].attemptCount)
        items[index].nextRetryAt = nowProvider().addingTimeInterval(delay)
        logger.warning("Outbox: transient failure attempt=\(self.items[index].attemptCount) nextRetryIn=\(Int(delay))s id=\(itemID.uuidString, privacy: .public)")
      }
    }

    persist()
  }

  func backoffDelay(forAttempt attempt: Int) -> TimeInterval {
    let exponent = Double(max(0, attempt - 1))
    let delay = baseBackoffSeconds * pow(2.0, exponent)
    return min(Self.maxBackoffSeconds, delay)
  }

  // MARK: - Persistence

  private func persist() {
    do {
      let directory = queueURL.deletingLastPathComponent()
      if !FileManager.default.fileExists(atPath: directory.path) {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      }
      let data = try JSONEncoder().encode(items)
      try data.write(to: queueURL, options: .atomic)
    } catch {
      logger.error("Outbox: persist failed: \(error.localizedDescription)")
    }
  }

  private func load() {
    guard FileManager.default.fileExists(atPath: queueURL.path) else {
      items = []
      return
    }
    do {
      let data = try Data(contentsOf: queueURL)
      items = try JSONDecoder().decode([ComposerOutboxItem].self, from: data)
    } catch {
      logger.error("Outbox: load failed (starting clean): \(error.localizedDescription)")
      items = []
    }
  }
}
