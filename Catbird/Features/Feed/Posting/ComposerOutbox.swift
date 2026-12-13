import Foundation
import Observation
import os
import Petrel

/// A queued post or thread stored in `composer_outbox.json` for automatic offline retry.
struct ComposerOutboxItem: Codable, Identifiable, Equatable {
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

/// Account-scoped, full-fidelity outbox that persists `PostComposerDraft` snapshots with
/// pre-assigned TID record keys and drains them automatically on reconnect, foregrounding,
/// and background refresh.
@MainActor
@Observable
final class ComposerOutbox: DraftMediaReferenceHolder {
  static let shared = ComposerOutbox()
  static let maxRetryAttempts = 5
  static let baseBackoffSeconds: TimeInterval = 15
  static let maxBackoffSeconds: TimeInterval = 15 * 60

  @ObservationIgnored private let logger = Logger(subsystem: "blue.catbird", category: "ComposerOutbox")
  @ObservationIgnored private let queueURL: URL
  @ObservationIgnored private let now: @MainActor () -> Date
  @ObservationIgnored private let isConnectedProvider: @MainActor () -> Bool
  @ObservationIgnored private let defaultPublishHandler: (@MainActor (ComposerOutboxItem, AppState) async throws -> Void)
  @ObservationIgnored private let feedbackHandler: @MainActor () -> Void

  private(set) var items: [ComposerOutboxItem] = []
  private(set) var isProcessing = false
  @ObservationIgnored private var pendingDrainPass = false
  @ObservationIgnored private var pendingDrainForceRetry = false

  /// True when any queued item exists across accounts.
  var hasPendingItems: Bool {
    !items.isEmpty
  }

  /// True when at least one non-paused item is eligible for automatic or background retry.
  var hasRetryableItems: Bool {
    items.contains { $0.status != .paused }
  }

  /// Draft photo/video URLs currently held by queued outbox items, protecting them from
  /// `DraftImageFileJanitor` while in memory.
  var heldDraftMediaURLStrings: [String] {
    items.flatMap { $0.draft.referencedFileURLStrings }
  }

  /// Where the queue is stored. `DraftImageFileJanitor` scans this file so queued photos
  /// remain protected on disk.
  nonisolated static var queueFileURL: URL {
    let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    return dir.appendingPathComponent("composer_outbox.json")
  }

  init(
    queueURL: URL = ComposerOutbox.queueFileURL,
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
    self.queueURL = queueURL
    self.now = now
    self.isConnectedProvider = isConnectedProvider
    self.defaultPublishHandler = publishHandler
    self.feedbackHandler = feedbackHandler
    load()
    LiveDraftMediaReferences.register(self)
  }

  // MARK: - Account-Scoped Queries

  func items(for accountDID: String) -> [ComposerOutboxItem] {
    guard !accountDID.isEmpty else { return [] }
    return items.filter { $0.accountDID == accountDID }
  }

  func hasPendingItems(for accountDID: String) -> Bool {
    !items(for: accountDID).isEmpty
  }

  func hasRetryableItems(for accountDID: String) -> Bool {
    items.contains { $0.accountDID == accountDID && $0.status != .paused }
  }

  // MARK: - Enqueue & Management

  @discardableResult
  func enqueue(
    draft: PostComposerDraft,
    accountDID: String,
    recordKeys: [String] = []
  ) async -> ComposerOutboxItem {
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

    let item = ComposerOutboxItem(
      id: UUID(),
      accountDID: accountDID,
      draft: draft,
      recordKeys: resolvedKeys,
      createdAt: now(),
      attemptCount: 0,
      nextRetryAt: nil,
      status: .pending,
      lastErrorMessage: nil
    )
    items.append(item)
    persist()
    logger.info("Outbox: enqueued \(item.isThread ? "thread" : "post") id=\(item.id.uuidString) rkeys=\(resolvedKeys.count)")
    return item
  }

  /// Removes an item from the outbox and hands its owned draft media URLs to `DraftImageFileJanitor`.
  func discard(id: UUID, appState: AppState) {
    discard(id: id) { mediaURLs in
      appState.composerDraftManager.removeUnreferencedDraftImageFiles(mediaURLs)
    }
  }

  /// Removes an item from the outbox and invokes `cleanupMedia` with its referenced file URLs.
  func discard(id: UUID, cleanupMedia: @MainActor (Set<String>) -> Void) {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return }
    let removed = items.remove(at: index)
    persist()
    logger.info("Outbox: discarded item id=\(removed.id.uuidString)")
    let mediaURLs = removed.referencedFileURLStrings
    if !mediaURLs.isEmpty {
      cleanupMedia(mediaURLs)
    }
  }

  /// Removes an item from the outbox without deleting its media files.
  /// Callers MUST install `item.draft` into a live `SceneComposerEditingSession` first so
  /// `LiveDraftMediaReferences` continues protecting the media files.
  @discardableResult
  func takeForEditing(id: UUID) -> ComposerOutboxItem? {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
    let removed = items.remove(at: index)
    persist()
    logger.info("Outbox: moved item id=\(removed.id.uuidString) back to composer")
    return removed
  }

  /// Resets backoff/paused state for a single item and attempts to publish it immediately.
  func retryNow(id: UUID, appState: AppState) async {
    guard let index = items.firstIndex(where: { $0.id == id }),
          items[index].accountDID == appState.userDID else { return }
    if items[index].attemptCount >= Self.maxRetryAttempts {
      items[index].attemptCount = 0
    }
    items[index].status = .pending
    items[index].nextRetryAt = nil
    items[index].lastErrorMessage = nil
    persist()
    await processAll(appState: appState, targetItemID: id, forceRetry: true)
  }

  /// Unpauses and retries all items for the active account immediately.
  func retryAll(for accountDID: String, appState: AppState) async {
    guard accountDID == appState.userDID else { return }
    var mutated = false
    for index in items.indices where items[index].accountDID == accountDID {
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
      persist()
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
    guard !isProcessing else {
      pendingDrainPass = true
      if forceRetry {
        pendingDrainForceRetry = true
      }
      logger.debug("Outbox: coalesced concurrent drain request into follow-up pass")
      return
    }

    isProcessing = true
    defer {
      isProcessing = false
      pendingDrainPass = false
      pendingDrainForceRetry = false
    }

    var effectiveForceRetry = forceRetry
    var effectiveTargetItemID = targetItemID

    repeat {
      pendingDrainPass = false
      let currentTime = now()
      let eligibleIDs: [UUID] = items.compactMap { item in
        guard item.accountDID == accountDID else { return nil }
        if let effectiveTargetItemID, item.id != effectiveTargetItemID { return nil }
        if !effectiveForceRetry {
          guard item.status != .paused else { return nil }
          if let nextRetryAt = item.nextRetryAt, nextRetryAt > currentTime {
            return nil
          }
        }
        return item.id
      }

      let cap = maxItems.map { max(0, $0) } ?? eligibleIDs.count
      let batchIDs = Array(eligibleIDs.prefix(cap))
      if batchIDs.isEmpty {
        break
      }

      if batchIDs.count < eligibleIDs.count {
        logger.info("Outbox: processing bounded batch size=\(batchIDs.count) remaining=\(eligibleIDs.count - batchIDs.count)")
      }

      for itemID in batchIDs {
        if Task.isCancelled {
          break
        }

        guard let startIndex = items.firstIndex(where: { $0.id == itemID }),
              items[startIndex].accountDID == accountDID else {
          continue
        }

        items[startIndex].status = .sending
        let snapshot = items[startIndex]

        do {
          try await publish(snapshot)

          if let doneIndex = items.firstIndex(where: { $0.id == itemID }) {
            let publishedItem = items.remove(at: doneIndex)
            persist()
            logger.info("Outbox: published item id=\(publishedItem.id.uuidString)")
            feedbackHandler()
            let mediaURLs = publishedItem.referencedFileURLStrings
            if !mediaURLs.isEmpty {
              cleanupMedia(mediaURLs)
            }
          }
        } catch {
          guard let failIndex = items.firstIndex(where: { $0.id == itemID }) else {
            continue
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
            items[failIndex].lastErrorMessage = PostComposerErrorCopy.message(
              for: error,
              isThread: snapshot.isThread
            ) ?? String(
              localized: "This post couldn’t be sent. Edit it or try again.",
              comment: "Fallback error message when a queued outbox post hits a terminal failure."
            )
            logger.error("Outbox: paused item id=\(itemID.uuidString) after terminal error: \(error.localizedDescription)")
          case .transient:
            let nextAttempt = items[failIndex].attemptCount + 1
            items[failIndex].attemptCount = nextAttempt
            let copy = PostComposerErrorCopy.message(for: error, isThread: snapshot.isThread)
            items[failIndex].lastErrorMessage = copy
            if nextAttempt >= Self.maxRetryAttempts {
              items[failIndex].status = .paused
              items[failIndex].nextRetryAt = nil
              logger.warning("Outbox: paused item id=\(itemID.uuidString) after \(nextAttempt) transient attempts")
            } else {
              items[failIndex].status = .pending
              let delay = Self.backoffDelay(forAttempt: nextAttempt)
              items[failIndex].nextRetryAt = now().addingTimeInterval(delay)
              logger.info("Outbox: scheduled retry #\(nextAttempt) for item id=\(itemID.uuidString) in \(Int(delay))s")
            }
          }
          persist()
        }
      }

      if pendingDrainPass {
        effectiveForceRetry = pendingDrainForceRetry
        pendingDrainForceRetry = false
        effectiveTargetItemID = nil
      }
    } while pendingDrainPass && !Task.isCancelled
  }

  static func backoffDelay(forAttempt attempt: Int) -> TimeInterval {
    let clamped = max(1, attempt)
    let multiplier = pow(2.0, Double(clamped - 1))
    return min(baseBackoffSeconds * multiplier, maxBackoffSeconds)
  }

  // MARK: - Persistence

  private func persist() {
    do {
      let data = try JSONEncoder().encode(items)
      try data.write(to: queueURL, options: .atomic)
      LiveDraftMediaReferences.recordMutation()
    } catch {
      logger.error("Outbox: persist failed: \(error.localizedDescription)")
    }
  }

  private func load() {
    do {
      let data = try Data(contentsOf: queueURL)
      let decoded = try JSONDecoder().decode([LossyOutboxItem].self, from: data).compactMap(\.value)
      items = decoded.map { item in
        var normalized = item
        if normalized.status == .sending {
          normalized.status = .pending
        }
        return normalized
      }
    } catch {
      items = []
    }
  }
}
