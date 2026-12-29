import Foundation
import Observation

/// What the share sheet tells the person after it has closed.
enum PostShareAnnouncement {
  case sent(target: PostShareTarget, conversation: PostShareTarget.Route)
  /// Multiple chats received the post in one batch.
  case sentBatch(targets: [PostShareTarget])
  /// Sending failed after the sheet was closed, so nothing on screen shows it.
  case failed(target: PostShareTarget, message: String, retry: @MainActor () -> Void)
  /// Sending to multiple chats failed (in part or in full) after the sheet was closed.
  case failedBatch(
    failedTargets: [PostShareTarget],
    sentCount: Int,
    message: String,
    retry: @MainActor () -> Void
  )
}

/// A send that failed for a reason worth showing as written.
struct PostShareSendError: LocalizedError, Equatable {
  let message: String
  var errorDescription: String? { message }
}

/// Encrypted shares that haven't been confirmed. A failed send may still have arrived, so sharing the
/// same thing again soon repeats it exactly, even from a new sheet, and can't arrive twice.
///
/// The chat library only recognizes a repeat when its text matches too, so the encoded message is kept with
/// its ID. Encoding it again would pick up new like and reply counts, and the repeat would be refused.
@MainActor
final class EncryptedShareAttempts {
  struct Key: Hashable {
    // periphery:ignore - used by synthesized Hashable conformance.
    let scope: String
    // periphery:ignore - used by synthesized Hashable conformance.
    let conversationID: String
    // periphery:ignore - used by synthesized Hashable conformance.
    let note: String
  }

  struct Attempt {
    let messageID: String
    let body: String
    fileprivate let startedAt: ContinuousClock.Instant
  }

  /// Sharing the same thing again after this long is meant as a new message, not a retry.
  static let lifetime: Duration = .seconds(600)
  static let shared = EncryptedShareAttempts()

  private let now: () -> ContinuousClock.Instant
  private var attempts: [Key: Attempt] = [:]

  init(now: @escaping () -> ContinuousClock.Instant = { .now }) {
    self.now = now
  }

  func isPendingRetry(_ key: Key) -> Bool {
    guard let attempt = attempts[key] else { return false }
    return attempt.startedAt.duration(to: now()) < Self.lifetime
  }

  func begin(_ key: Key, body: () -> String) -> (attempt: Attempt, isRetry: Bool) {
    let time = now()
    attempts = attempts.filter { $0.value.startedAt.duration(to: time) < Self.lifetime }
    if let attempt = attempts[key] { return (attempt, true) }
    let attempt = Attempt(messageID: UUID().uuidString.lowercased(), body: body(), startedAt: time)
    attempts[key] = attempt
    return (attempt, false)
  }

  /// The send was confirmed, so sharing the same thing again is a new message.
  func finish(_ key: Key) {
    attempts[key] = nil
  }
}

/// Picks one chat and sends the post there, without leaving the feed.
///
/// The send belongs to this model, not to the sheet, so swiping the sheet away doesn't stop it.
@MainActor
@Observable
final class PostShareModel {
  struct Services {
    typealias EncryptedSender =
      @MainActor (_ conversationID: String, _ messageID: String, _ body: String) async throws -> Void

    var isOriginValid: @MainActor () -> Bool
    var isOnline: @MainActor () -> Bool
    /// Warms up a chat that was just picked, so Send is quick.
    var prepare: @MainActor (PostShareTarget) -> Void = { _ in }
    var sendBluesky: @MainActor (_ conversationID: String, _ note: String) async throws -> Void
    /// The post and note as an encrypted message.
    var encryptedBody: @MainActor (_ note: String) -> String
    /// On a retry, the same message ID and body let the chat library resend the first attempt instead of
    /// adding a second.
    var sendEncrypted: EncryptedSender
    /// Finds or creates the Bluesky chat with someone.
    var resolvePerson: @MainActor (_ did: String) async throws -> String
    var failureMessage: @MainActor (Error) -> String
    var announce: @MainActor (PostShareAnnouncement) -> Void
    /// Catches an encrypted chat up before a retry, in case the first try failed because it was behind.
    var refreshEncrypted: @MainActor (_ conversationID: String) async -> Void = { _ in }
    /// Pre-fetches shared encrypted batch state (such as pending requests and member lists) once per batch.
    var prepareEncryptedBatch: (@MainActor (_ conversationIDs: [String]) async throws -> EncryptedSender)? = nil
  }

  enum DeliveryStatus: Equatable, Sendable {
    case idle
    case sending
    case sent
    case failed(String)
  }

  private struct UnreadFailure {
    let time: ContinuousClock.Instant
    let failedTargets: [(target: PostShareTarget, message: String)]
    let sentCount: Int
  }

  static let maxNoteLength = ChatManager.maxMessageGraphemes
  static let defaultMaxConcurrentDeliveries = 4

  /// A failure this close to the sheet closing can't have been read, so it is said again afterwards.
  private static let unreadWindow: Duration = .seconds(1)

  private let services: Services
  private let attempts: EncryptedShareAttempts
  /// The account and post being shared, which tell its attempts from others.
  private let attemptScope: String
  private let maxConcurrentDeliveries: Int
  @ObservationIgnored private var sendTask: Task<Void, Never>?
  @ObservationIgnored private var resolvedChats: [String: String] = [:]
  @ObservationIgnored private var isSheetOpen = true
  @ObservationIgnored private var unreadFailure: UnreadFailure?

  private(set) var selectedTargets: [PostShareTarget] = []
  private(set) var deliveryStatuses: [PostShareTarget.Route: DeliveryStatus] = [:]
  private(set) var sentTargets: [PostShareTarget] = []
  private(set) var isSending = false
  private(set) var didFinishSending = false
  private(set) var failureRevision = 0
  var note = ""

  init(
    services: Services,
    attempts: EncryptedShareAttempts? = nil,
    attemptScope: String = "",
    maxConcurrentDeliveries: Int = defaultMaxConcurrentDeliveries
  ) {
    self.services = services
    self.attempts = attempts ?? EncryptedShareAttempts()
    self.attemptScope = attemptScope
    self.maxConcurrentDeliveries = max(1, maxConcurrentDeliveries)
  }

  /// Characters over the limit, or 0.
  var excessCharacters: Int { max(0, trimmedNote.count - Self.maxNoteLength) }

  var canSend: Bool {
    !selectedTargets.isEmpty
      && selectedTargets.allSatisfy(\.isAvailable)
      && !isSending
      && !didFinishSending
      && excessCharacters == 0
  }

  var failedTargets: [(target: PostShareTarget, message: String)] {
    selectedTargets.compactMap { target in
      if case .failed(let message) = deliveryStatuses[target.id] {
        return (target: target, message: message)
      }
      return nil
    }
  }

  var inlineErrorMessage: String? {
    let failures = failedTargets
    guard !failures.isEmpty else { return nil }
    if failures.count == 1, let first = failures.first {
      if sentTargets.isEmpty, selectedTargets.count == 1 {
        return first.message
      }
      return String(
        localized: "Couldn’t send to \(first.target.title): \(first.message)",
        comment: "Share sheet: inline error naming the failed recipient and reason (%1$@ = chat name, %2$@ = reason)")
    }
    return Self.batchFailureSummary(for: failures)
  }

  func status(for target: PostShareTarget) -> DeliveryStatus {
    deliveryStatuses[target.id] ?? .idle
  }

  func isSelected(_ target: PostShareTarget) -> Bool {
    selectedTargets.contains { $0.id == target.id }
  }

  private var trimmedNote: String { note.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// Adds a chat to the selection, or removes it when tapped again.
  func toggle(_ target: PostShareTarget) {
    guard target.isAvailable, !isSending, !didFinishSending else { return }
    guard deliveryStatuses[target.id] != .sent else { return }
    if let index = selectedTargets.firstIndex(where: { $0.id == target.id }) {
      selectedTargets.remove(at: index)
      if case .failed = deliveryStatuses[target.id] {
        deliveryStatuses[target.id] = nil
      }
    } else {
      selectedTargets.append(target)
      deliveryStatuses[target.id] = .idle
      services.prepare(target)
    }
  }

  func send() {
    let targets = selectedTargets.filter { deliveryStatuses[$0.id] != .sent }
    guard canSend, !targets.isEmpty else { return }
    isSending = true
    unreadFailure = nil
    for target in targets {
      deliveryStatuses[target.id] = .sending
    }
    let note = trimmedNote
    sendTask = Task {
      await deliverBatch(targets, note: note)
      sendTask = nil
    }
  }

  func sheetClosed() {
    guard isSheetOpen else { return }
    isSheetOpen = false
    guard let unread = unreadFailure, !failedTargets.isEmpty,
      unread.time.duration(to: .now) < Self.unreadWindow,
      services.isOriginValid()
    else { return }
    announceFailure(failedTargets: unread.failedTargets, sentCount: unread.sentCount)
  }

  // periphery:ignore - PostShareModelTests waits for sends with it.
  /// Waits for a send in progress.
  func waitForSend() async {
    await sendTask?.value
  }

  // MARK: - Delivery

  private enum DeliveryOutcome: Sendable {
    case sent(PostShareTarget.Route)
    case failed(String)
  }

  private struct BatchItemResult: Sendable {
    let index: Int
    let outcome: DeliveryOutcome
  }

  @MainActor
  private final class EncryptedBatchPreparation {
    private var task: Task<Void, Error>?
    private var resolvedSender: Services.EncryptedSender?
    private let run: @MainActor () async throws -> Services.EncryptedSender

    init(run: @escaping @MainActor () async throws -> Services.EncryptedSender) {
      self.run = run
    }

    func sender() async throws -> Services.EncryptedSender {
      if let resolvedSender {
        return resolvedSender
      }
      let currentTask: Task<Void, Error>
      if let task {
        currentTask = task
      } else {
        let created = Task { @MainActor in
          self.resolvedSender = try await self.run()
        }
        task = created
        currentTask = created
      }
      try await currentTask.value
      guard let resolvedSender else {
        throw CancellationError()
      }
      return resolvedSender
    }

    func cancel() {
      task?.cancel()
    }
  }

  private func deliverBatch(_ targets: [PostShareTarget], note: String) async {
    var outcomes: [DeliveryOutcome?] = Array(repeating: nil, count: targets.count)

    func recordOutcome(_ outcome: DeliveryOutcome, at index: Int) {
      outcomes[index] = outcome
      let target = targets[index]
      switch outcome {
      case .sent:
        deliveryStatuses[target.id] = .sent
      case .failed(let message):
        deliveryStatuses[target.id] = .failed(message)
      }
    }

    func failRemaining(from startIndex: Int, with error: Error) {
      let message = services.failureMessage(error)
      for index in startIndex..<targets.count where outcomes[index] == nil {
        recordOutcome(.failed(message), at: index)
      }
    }

    if !services.isOriginValid() {
      failRemaining(from: 0, with: ShareRecipientError.accountChanged)
    } else if !services.isOnline() {
      failRemaining(from: 0, with: Self.offlineError)
    } else {
      let encryptedIDs = targets.compactMap { target -> String? in
        if case .encrypted(let conversationID) = target.route { return conversationID }
        return nil
      }
      let retryEncryptedIDs = encryptedIDs.filter { conversationID in
        attempts.isPendingRetry(
          EncryptedShareAttempts.Key(scope: attemptScope, conversationID: conversationID, note: note)
        )
      }
      let workerCap = maxConcurrentDeliveries
      let encryptedPreparation: EncryptedBatchPreparation? =
        if let prepareEncryptedBatch = services.prepareEncryptedBatch, !encryptedIDs.isEmpty {
          EncryptedBatchPreparation { [self] in
            if !retryEncryptedIDs.isEmpty {
              await self.refreshEncryptedBatch(retryEncryptedIDs, maxConcurrent: workerCap)
            }
            guard self.services.isOriginValid() else { throw ShareRecipientError.accountChanged }
            return try await prepareEncryptedBatch(encryptedIDs)
          }
        } else {
          nil
        }

      var nextIndex = 0
      var invalidatedOrigin = false

      await withTaskGroup(of: BatchItemResult.self) { group in
        func scheduleNext() {
          while nextIndex < targets.count {
            let index = nextIndex
            guard services.isOriginValid() else {
              invalidatedOrigin = true
              encryptedPreparation?.cancel()
              group.cancelAll()
              failRemaining(from: index, with: ShareRecipientError.accountChanged)
              nextIndex = targets.count
              return
            }
            guard services.isOnline() else {
              failRemaining(from: index, with: Self.offlineError)
              nextIndex = targets.count
              return
            }
            let route = targets[index].route
            nextIndex += 1
            group.addTask { @MainActor [self] in
              do {
                guard self.services.isOriginValid() else { throw ShareRecipientError.accountChanged }
                guard self.services.isOnline() else { throw Self.offlineError }
                let conversation = try await self.deliver(
                  route,
                  note: note,
                  encryptedPreparation: encryptedPreparation
                )
                return BatchItemResult(index: index, outcome: .sent(conversation))
              } catch {
                return BatchItemResult(index: index, outcome: .failed(self.services.failureMessage(error)))
              }
            }
            return
          }
        }

        for _ in 0..<min(workerCap, targets.count) {
          scheduleNext()
          if nextIndex >= targets.count { break }
        }

        while let result = await group.next() {
          recordOutcome(result.outcome, at: result.index)
          if !invalidatedOrigin, !services.isOriginValid() {
            invalidatedOrigin = true
            encryptedPreparation?.cancel()
            group.cancelAll()
            failRemaining(from: nextIndex, with: ShareRecipientError.accountChanged)
            nextIndex = targets.count
          } else if nextIndex < targets.count {
            scheduleNext()
          }
        }
      }
    }

    var batchSucceeded: [(target: PostShareTarget, route: PostShareTarget.Route)] = []
    var batchFailed: [(target: PostShareTarget, message: String)] = []
    for (index, target) in targets.enumerated() {
      switch outcomes[index] {
      case .sent(let route):
        sentTargets.append(target)
        batchSucceeded.append((target: target, route: route))
      case .failed(let message):
        batchFailed.append((target: target, message: message))
      case nil:
        let message = services.failureMessage(ShareRecipientError.accountChanged)
        deliveryStatuses[target.id] = .failed(message)
        batchFailed.append((target: target, message: message))
      }
    }

    isSending = false

    if batchFailed.isEmpty {
      didFinishSending = true
      // The account or window that sent it is gone, so there is nowhere right to say so.
      guard services.isOriginValid() else { return }
      if sentTargets.count == 1, let first = batchSucceeded.first {
        services.announce(.sent(target: first.target, conversation: first.route))
      } else {
        services.announce(.sentBatch(targets: sentTargets))
      }
      return
    }

    let succeededIDs = Set(batchSucceeded.map(\.target.id))
    selectedTargets.removeAll { succeededIDs.contains($0.id) }
    failureRevision += 1

    guard !isSheetOpen else {
      unreadFailure = UnreadFailure(time: .now, failedTargets: batchFailed, sentCount: batchSucceeded.count)
      return
    }
    guard services.isOriginValid() else { return }
    announceFailure(failedTargets: batchFailed, sentCount: batchSucceeded.count)
  }

  /// The message on screen keeps this model alive until it goes away, so Try Again still works without the sheet.
  private func announceFailure(
    failedTargets: [(target: PostShareTarget, message: String)],
    sentCount: Int
  ) {
    guard !failedTargets.isEmpty else { return }
    if failedTargets.count == 1, sentCount == 0, let first = failedTargets.first {
      services.announce(.failed(target: first.target, message: first.message) { self.send() })
    } else {
      let message = Self.batchFailureSummary(for: failedTargets)
      services.announce(
        .failedBatch(
          failedTargets: failedTargets.map(\.target),
          sentCount: sentCount,
          message: message
        ) { self.send() })
    }
  }

  private static func batchFailureSummary(for failures: [(target: PostShareTarget, message: String)]) -> String {
    guard let first = failures.first else { return "" }
    if failures.count == 1 {
      return first.message
    }
    let allSameMessage = failures.allSatisfy { $0.message == first.message }
    if allSameMessage {
      return String(
        localized: "Couldn’t send to \(failures.count) chats: \(first.message)",
        comment: "Share sheet: inline error when multiple recipients failed for the same reason")
    }
    return failures.map { "\($0.target.title): \($0.message)" }.joined(separator: "\n")
  }

  private func refreshEncryptedBatch(_ conversationIDs: [String], maxConcurrent: Int) async {
    var nextIndex = 0
    await withTaskGroup(of: Void.self) { group in
      func enqueueOne() {
        guard nextIndex < conversationIDs.count, services.isOriginValid() else { return }
        let conversationID = conversationIDs[nextIndex]
        nextIndex += 1
        group.addTask { @MainActor [self] in
          guard self.services.isOriginValid() else { return }
          await self.services.refreshEncrypted(conversationID)
        }
      }

      for _ in 0..<min(maxConcurrent, conversationIDs.count) {
        enqueueOne()
      }
      while await group.next() != nil {
        enqueueOne()
      }
    }
  }

  private func deliver(
    _ route: PostShareTarget.Route,
    note: String,
    encryptedPreparation: EncryptedBatchPreparation?
  ) async throws -> PostShareTarget.Route {
    switch route {
    case .bluesky(let conversationID):
      try await services.sendBluesky(conversationID, note)
      return route
    case .encrypted(let conversationID):
      let key = EncryptedShareAttempts.Key(scope: attemptScope, conversationID: conversationID, note: note)
      let (attempt, isRetry) = attempts.begin(key) { services.encryptedBody(note) }
      let sender: Services.EncryptedSender
      if let encryptedPreparation {
        sender = try await encryptedPreparation.sender()
      } else {
        if isRetry {
          await services.refreshEncrypted(conversationID)
          guard services.isOriginValid() else { throw ShareRecipientError.accountChanged }
        }
        sender = services.sendEncrypted
      }
      guard services.isOriginValid() else { throw ShareRecipientError.accountChanged }
      try await sender(conversationID, attempt.messageID, attempt.body)
      attempts.finish(key)
      return route
    case .person(let did):
      let conversationID: String
      if let known = resolvedChats[did] {
        conversationID = known
      } else {
        conversationID = try await services.resolvePerson(did)
        resolvedChats[did] = conversationID
      }
      guard services.isOriginValid() else { throw ShareRecipientError.accountChanged }
      try await services.sendBluesky(conversationID, note)
      return .bluesky(conversationID: conversationID)
    }
  }

  private static var offlineError: PostShareSendError {
    PostShareSendError(
      message: String(
        localized: "You’re offline, so this wasn’t sent. Try again when you’re connected.",
        comment: "Share sheet: error when sending a post to a chat without an internet connection"))
  }
}
