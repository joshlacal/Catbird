import Foundation
import Petrel

extension CircleStoryService {
  static let attempts = 3
  private static let retryDelays: [Duration] = [2, 4, 8, 16, 32, 60].map { .seconds($0) }

  func pause(after attempt: Int) async throws {
    guard attempt + 1 < Self.attempts else { return }
    try await dependencies.sleep(.seconds(1 << attempt))
  }

  /// Ends a story first, so it is unreadable at once, then deletes the record.
  /// Whatever fails is retried until it succeeds.
  func delete(_ story: CircleStory) async throws {
    guard story.circle.owner.didString() == accountDID else { throw CircleStoryError.notOwner }
    let token = currentGeneration
    let id = story.id
    busy.insert(id)
    defer { busy.remove(id) }
    store.setPending(.endAndDelete, story: id, space: story.circle.uri.uriString())
    for attempt in 0..<Self.attempts {
      await finish(story: story.uri, space: story.circle.uri, token: token)
      try check(token)
      if store.pending.first(where: { $0.story == id })?.step != .endAndDelete { break }
      try await pause(after: attempt)
    }
    let step = store.pending.first { $0.story == id }?.step
    if step != nil { scheduleRetry(token: token) }
    if step == .endAndDelete { throw CircleStoryError.network }
    forget(story: id)
  }

  /// A half that was stored for a story that will never be published.
  func endUnpublished(_ story: ATProtocolURI, space: SpaceRef, token: UInt64) async {
    guard currentGeneration == token else { return }
    store.setPending(.end, story: story.uriString(), space: space.uriString())
    await finish(story: story, space: space, token: token)
    if store.pending.contains(where: { $0.story == story.uriString() }) { scheduleRetry(token: token) }
  }

  func finishPending(token: UInt64) async {
    for item in store.pending where !busy.contains(item.story) {
      guard currentGeneration == token,
        let story = try? ATProtocolURI(uriString: item.story),
        let space = try? SpaceRef(uriString: item.space)
      else { continue }
      await finish(story: story, space: space, token: token)
    }
  }

  /// Finishes what a failed delete or post left behind, without waiting for
  /// Circles to be opened.
  func resumePending() async {
    guard !store.pending.isEmpty else { return }
    let token = currentGeneration
    await finishPending(token: token)
    if currentGeneration == token, !store.pending.isEmpty { scheduleRetry(token: token) }
  }

  /// One pass over what one story still needs. A second caller waits for the
  /// pass already running instead of sending the same requests again.
  private func finish(story: ATProtocolURI, space: SpaceRef, token: UInt64) async {
    let id = story.uriString()
    if let running = passes[id] { return await running.value }
    let pass = Task { await runPass(story: story, space: space, token: token) }
    passes[id] = pass
    await pass.value
    passes[id] = nil
  }

  private func runPass(story: ATProtocolURI, space: SpaceRef, token: UInt64) async {
    let id = story.uriString()
    let spaceText = space.uriString()
    guard currentGeneration == token, var step = store.pending.first(where: { $0.story == id })?.step else { return }
    let started = step
    // A delete asked for meanwhile replaces the step, and must not be cleared.
    let settle = { [store] in
      guard store.pending.first(where: { $0.story == id })?.step == started else { return }
      store.setPending(nil, story: id, space: spaceText)
    }
    let transport = dependencies.transport
    do {
      if step == .resolve {
        guard try await !transport.storyRecordExists(space: space, story: story) else {
          settle()
          return
        }
        step = .end
      }
      guard currentGeneration == token else { return }
      if step == .end {
        try await transport.endStory(space: space, story: story)
        forget(story: id)
        settle()
        return
      }
      if step == .endAndDelete {
        try await transport.endStory(space: space, story: story)
        // Ended: a listing answered before this must not bring it back.
        forget(story: id)
        store.setPending(.delete, story: id, space: spaceText)
      }
      guard currentGeneration == token else { return }
      try await deleteRecord(story: story, space: space)
      store.setPending(nil, story: id, space: spaceText)
    } catch {
      Self.logger.notice("Story cleanup deferred (\(String(describing: type(of: error)), privacy: .public))")
    }
  }

  private func deleteRecord(story: ATProtocolURI, space: SpaceRef) async throws {
    do {
      try await dependencies.transport.deleteStoryRecord(space: space, story: story)
    } catch {
      // Already gone counts as deleted.
      if try await dependencies.transport.storyRecordExists(space: space, story: story) { throw error }
    }
  }

  func scheduleRetry(token: UInt64) {
    guard retryTask == nil else { return }
    let sleep = dependencies.sleep
    retryTask = Task { [weak self] in
      for delay in Self.retryDelays {
        do { try await sleep(delay) } catch { break }
        guard let self, self.currentGeneration == token else { break }
        await self.finishPending(token: token)
        if self.store.pending.isEmpty { break }
      }
      await self?.clearRetry()
    }
  }

  private func clearRetry() { retryTask = nil }

  private static let maxEndedCleanupConcurrency = 4

  /// The owner's records of stories that have ended. The service already
  /// destroyed their halves; this removes what is left in the repo.
  func deleteEndedRecords(token: UInt64) async {
    guard currentGeneration == token, !Task.isCancelled else { return }
    if let running = endedCleanupTask {
      if running.generation == token {
        await running.task.value
        return
      }
      running.task.cancel()
      endedCleanupTask = nil
    }
    guard let startedAt = serverNow() else { return }
    if let last = lastEndedCleanup,
      last.generation == token,
      startedAt.timeIntervalSince(last.date) < dependencies.endedRecordCleanupCooldown
    {
      return
    }
    let task = Task<Void, Never> { [weak self] in
      await self?.performDeleteEndedRecords(token: token, startedAt: startedAt)
    }
    endedCleanupTask = (token, task)
    await task.value
    if endedCleanupTask?.generation == token {
      endedCleanupTask = nil
    }
  }

  private func performDeleteEndedRecords(token: UInt64, startedAt: Date) async {
    let transport = dependencies.transport
    let accountDID = self.accountDID
    do {
      var circles: [CircleSummary] = []
      var cursor: String?
      repeat {
        try check(token)
        let page = try await transport.listCircles(cursor: cursor)
        try check(token)
        circles += page.circles.filter { $0.isEncrypted && $0.owner.didString() == accountDID }
        cursor = page.cursor
      } while !(cursor?.isEmpty ?? true) && circles.count < 500

      let allSucceeded = try await cleanEndedRecords(in: circles, token: token)
      try check(token)
      if allSucceeded {
        lastEndedCleanup = (token, serverNow() ?? startedAt)
      }
    } catch is CancellationError {
      return
    } catch {
      Self.logger.notice("Ended stories not cleared (\(String(describing: type(of: error)), privacy: .public))")
    }
  }

  private func cleanEndedRecords(in circles: [CircleSummary], token: UInt64) async throws -> Bool {
    let maxConcurrency = min(Self.maxEndedCleanupConcurrency, circles.count)
    guard maxConcurrency > 0 else { return true }
    return try await withThrowingTaskGroup(of: Bool.self) { group in
      var nextIndex = circles.startIndex
      for _ in 0..<maxConcurrency {
        let circle = circles[nextIndex]
        nextIndex = circles.index(after: nextIndex)
        group.addTask { [self] in
          try await self.cleanEndedRecords(in: circle, token: token)
        }
      }
      var allSucceeded = true
      while let succeeded = try await group.next() {
        if !succeeded { allSucceeded = false }
        try check(token)
        if nextIndex < circles.endIndex {
          let circle = circles[nextIndex]
          nextIndex = circles.index(after: nextIndex)
          group.addTask { [self] in
            try await self.cleanEndedRecords(in: circle, token: token)
          }
        }
      }
      return allSucceeded
    }
  }

  private nonisolated func cleanEndedRecords(in circle: CircleSummary, token: UInt64) async throws -> Bool {
    do {
      let transport = dependencies.transport
      var recordCursor: String?
      var ended: [ATProtocolURI] = []
      for _ in 0..<10 {
        try check(token)
        let page = try await transport.storyRecords(space: circle.uri, cursor: recordCursor)
        try check(token)
        if let now = serverNow() {
          ended += page.records.filter { $0.endsAt <= now }.map(\.story)
        }
        recordCursor = page.cursor
        if recordCursor?.isEmpty ?? true { break }
      }
      guard !ended.isEmpty else { return true }
      try check(token)
      try await transport.deleteStoryRecords(space: circle.uri, stories: ended)
      try check(token)
      return true
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      try check(token)
      Self.logger.notice("Ended stories not cleared (\(String(describing: type(of: error)), privacy: .public))")
      return false
    }
  }
}
