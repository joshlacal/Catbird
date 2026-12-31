import Foundation

enum PostShareDeliveryOutcome: Sendable {
  case sent(PostShareTarget.Route)
  case failed(String)
}

private struct BatchItemResult: Sendable {
  let index: Int
  let outcome: PostShareDeliveryOutcome
}

@MainActor
private final class EncryptedBatchPreparation {
  private var task: Task<Void, Error>?
  private var resolvedSender: PostShareEncryptedSender?
  private let run: @MainActor () async throws -> PostShareEncryptedSender

  init(run: @escaping @MainActor () async throws -> PostShareEncryptedSender) {
    self.run = run
  }

  func sender() async throws -> PostShareEncryptedSender {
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

// MARK: - Bounded-Concurrency Batch Delivery

extension PostShareModel {
  func deliverBatch(_ targets: [PostShareTarget], note: String) async {
    var outcomes: [PostShareDeliveryOutcome?] = Array(repeating: nil, count: targets.count)

    if !services.isOriginValid() {
      failRemainingTargets(targets, outcomes: &outcomes, from: 0, with: ShareRecipientError.accountChanged)
    } else if !services.isOnline() {
      failRemainingTargets(targets, outcomes: &outcomes, from: 0, with: Self.offlineError)
    } else {
      await runBatchTaskGroup(targets, note: note, outcomes: &outcomes)
    }

    finalizeBatch(targets: targets, outcomes: outcomes)
  }

  private func recordOutcome(
    _ outcome: PostShareDeliveryOutcome,
    at index: Int,
    targets: [PostShareTarget],
    outcomes: inout [PostShareDeliveryOutcome?]
  ) {
    outcomes[index] = outcome
    applyDeliveryOutcome(outcome, for: targets[index])
  }

  private func failRemainingTargets(
    _ targets: [PostShareTarget],
    outcomes: inout [PostShareDeliveryOutcome?],
    from startIndex: Int,
    with error: Error
  ) {
    let message = services.failureMessage(error)
    for index in startIndex..<targets.count where outcomes[index] == nil {
      recordOutcome(.failed(message), at: index, targets: targets, outcomes: &outcomes)
    }
  }

  private func makeEncryptedBatchPreparation(
    for targets: [PostShareTarget],
    note: String
  ) -> EncryptedBatchPreparation? {
    let encryptedIDs = targets.compactMap { target -> String? in
      if case .encrypted(let conversationID) = target.route { return conversationID }
      return nil
    }
    guard let prepareEncryptedBatch = services.prepareEncryptedBatch, !encryptedIDs.isEmpty else {
      return nil
    }
    let retryEncryptedIDs = encryptedIDs.filter { conversationID in
      attempts.isPendingRetry(
        EncryptedShareAttempts.Key(scope: attemptScope, conversationID: conversationID, note: note)
      )
    }
    let workerCap = maxConcurrentDeliveries
    return EncryptedBatchPreparation { [self] in
      if !retryEncryptedIDs.isEmpty {
        await self.refreshEncryptedBatch(retryEncryptedIDs, maxConcurrent: workerCap)
      }
      guard self.services.isOriginValid() else { throw ShareRecipientError.accountChanged }
      return try await prepareEncryptedBatch(encryptedIDs)
    }
  }

  private func runBatchTaskGroup(
    _ targets: [PostShareTarget],
    note: String,
    outcomes: inout [PostShareDeliveryOutcome?]
  ) async {
    let encryptedPreparation = makeEncryptedBatchPreparation(for: targets, note: note)
    let workerCap = maxConcurrentDeliveries
    var nextIndex = 0
    var invalidatedOrigin = false

    await withTaskGroup(of: BatchItemResult.self) { group in
      @MainActor
      func scheduleNext() {
        guard nextIndex < targets.count else { return }
        guard services.isOriginValid() else {
          invalidatedOrigin = true
          encryptedPreparation?.cancel()
          group.cancelAll()
          failRemainingTargets(targets, outcomes: &outcomes, from: nextIndex, with: ShareRecipientError.accountChanged)
          nextIndex = targets.count
          return
        }
        guard services.isOnline() else {
          failRemainingTargets(targets, outcomes: &outcomes, from: nextIndex, with: Self.offlineError)
          nextIndex = targets.count
          return
        }
        let index = nextIndex
        let route = targets[index].route
        nextIndex += 1
        group.addTask { @MainActor [self] in
          await self.executeBatchWorker(
            index: index,
            route: route,
            note: note,
            encryptedPreparation: encryptedPreparation
          )
        }
      }

      for _ in 0..<min(workerCap, targets.count) {
        scheduleNext()
        if nextIndex >= targets.count { break }
      }

      while let result = await group.next() {
        recordOutcome(result.outcome, at: result.index, targets: targets, outcomes: &outcomes)
        if !invalidatedOrigin, !services.isOriginValid() {
          invalidatedOrigin = true
          encryptedPreparation?.cancel()
          group.cancelAll()
          failRemainingTargets(targets, outcomes: &outcomes, from: nextIndex, with: ShareRecipientError.accountChanged)
          nextIndex = targets.count
        } else if nextIndex < targets.count {
          scheduleNext()
        }
      }
    }
  }

  private func executeBatchWorker(
    index: Int,
    route: PostShareTarget.Route,
    note: String,
    encryptedPreparation: EncryptedBatchPreparation?
  ) async -> BatchItemResult {
    do {
      guard services.isOriginValid() else { throw ShareRecipientError.accountChanged }
      guard services.isOnline() else { throw Self.offlineError }
      let conversation = try await deliver(
        route,
        note: note,
        encryptedPreparation: encryptedPreparation
      )
      return BatchItemResult(index: index, outcome: .sent(conversation))
    } catch {
      return BatchItemResult(index: index, outcome: .failed(services.failureMessage(error)))
    }
  }

  /// The message on screen keeps this model alive until it goes away, so Try Again still works without the sheet.
  func announceFailure(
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

  static func batchFailureSummary(for failures: [(target: PostShareTarget, message: String)]) -> String {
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
      @MainActor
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
      let sender: PostShareEncryptedSender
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
