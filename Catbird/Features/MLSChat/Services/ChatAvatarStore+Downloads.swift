import Foundation
import OSLog

// MARK: - Concurrency & Disk Commit Helpers

extension ChatAvatarStore {
  func preparePendingAvatars(
    from avatars: [(did: String, avatarURL: URL?)],
    context: SaveContext
  ) -> [PendingAvatar] {
    var pending: [PendingAvatar] = []
    for entry in deduplicatedAvatars(from: avatars, context: context) {
      let path = entry.file.path
      let sourceRecord = ChatAvatarFiles.sourceRecordURL(for: entry.file)
      let sourceDigest = entry.avatarURL.map(ChatAvatarFiles.sourceDigest(for:)) ?? ""
      let requestSequence = recordLatestRequest(forPath: path, sourceDigest: sourceDigest)
      if knownSources[path] == sourceDigest { continue }

      guard let avatarURL = entry.avatarURL else {
        try? FileManager.default.removeItem(at: entry.file)
        try? FileManager.default.removeItem(at: sourceRecord)
        knownSources[path] = ""
        continue
      }

      if FileManager.default.fileExists(atPath: path),
        (try? String(contentsOf: sourceRecord, encoding: .utf8)) == sourceDigest
      {
        knownSources[path] = sourceDigest
        continue
      }

      pending.append(
        PendingAvatar(
          file: entry.file, sourceRecord: sourceRecord, avatarURL: avatarURL,
          sourceDigest: sourceDigest, requestSequence: requestSequence
        ))
    }
    return pending
  }

  func fetchAndSave(_ item: PendingAvatar, context: SaveContext) async {
    guard purgeGenerations[context.accountHash, default: 0] == context.generationToMatch else {
      logger.debug("Stopped a chat avatar write because the account was purged mid-batch")
      return
    }
    guard isCurrentRequest(item) else { return }
    if knownSources[item.file.path] == item.sourceDigest { return }

    let entry = acquireInFlightDownload(for: item, context: context)
    do {
      let jpeg = try await entry.task.value
      finishInFlightDownload(entry, jpeg: jpeg, item: item, context: context)
    } catch is CancellationError {
      clearInFlightEntry(token: entry.token, forPath: item.file.path)
    } catch {
      clearInFlightEntry(token: entry.token, forPath: item.file.path)
      logger.debug("Chat member picture not saved: \(error.localizedDescription)")
    }
  }

  func cancelInFlightDownloads(forAccountHash accountHash: String) {
    for (path, entry) in inFlightDownloads where entry.accountHash == accountHash {
      inFlightDownloads.removeValue(forKey: path)?.task.cancel()
    }
  }

  private func deduplicatedAvatars(
    from avatars: [(did: String, avatarURL: URL?)],
    context: SaveContext
  ) -> [(file: URL, avatarURL: URL?)] {
    var orderedPaths: [String] = []
    var latestByPath: [String: (file: URL, avatarURL: URL?)] = [:]
    for (did, avatarURL) in avatars {
      guard
        let file = ChatAvatarFiles.fileURL(
          forDID: did, accountHash: context.accountHash, container: context.container)
      else { continue }
      if latestByPath[file.path] == nil { orderedPaths.append(file.path) }
      latestByPath[file.path] = (file: file, avatarURL: avatarURL)
    }
    return orderedPaths.compactMap { latestByPath[$0] }
  }

  private func recordLatestRequest(forPath path: String, sourceDigest: String) -> UInt64 {
    if let existing = latestRequests[path], existing.sourceDigest == sourceDigest {
      return existing.sequence
    }
    nextRequestSequence &+= 1
    let sequence = nextRequestSequence
    latestRequests[path] = LatestRequest(sequence: sequence, sourceDigest: sourceDigest)
    if let inFlight = inFlightDownloads[path],
      inFlight.sourceDigest != sourceDigest || inFlight.requestSequence != sequence
    {
      inFlightDownloads.removeValue(forKey: path)?.task.cancel()
    }
    return sequence
  }

  private func isCurrentRequest(_ item: PendingAvatar) -> Bool {
    latestRequests[item.file.path]
      == LatestRequest(sequence: item.requestSequence, sourceDigest: item.sourceDigest)
  }

  private func acquireInFlightDownload(for item: PendingAvatar, context: SaveContext) -> InFlightDownload {
    if let existing = inFlightDownloads[item.file.path],
      existing.requestSequence == item.requestSequence,
      existing.sourceDigest == item.sourceDigest,
      existing.generation == context.generationToMatch
    {
      return existing
    }
    inFlightDownloads.removeValue(forKey: item.file.path)?.task.cancel()

    let download = self.download
    let avatarURL = item.avatarURL
    let task = Task.detached(priority: Task.currentPriority) { () async throws -> Data? in
      try Task.checkCancellation()
      let data = try await download(avatarURL)
      try Task.checkCancellation()
      return Self.thumbnailJPEG(from: data)
    }
    let entry = InFlightDownload(
      token: UUID(), accountHash: context.accountHash, generation: context.generationToMatch,
      requestSequence: item.requestSequence, sourceDigest: item.sourceDigest, task: task
    )
    inFlightDownloads[item.file.path] = entry
    return entry
  }

  private func finishInFlightDownload(
    _ entry: InFlightDownload,
    jpeg: Data?,
    item: PendingAvatar,
    context: SaveContext
  ) {
    defer { clearInFlightEntry(token: entry.token, forPath: item.file.path) }
    // Re-check purge generation and latest request after the off-actor download and decode so
    // `clear` and newer updates or removals always win.
    guard purgeGenerations[context.accountHash, default: 0] == context.generationToMatch else {
      logger.debug("Dropped a downloaded chat avatar because the account was purged")
      return
    }
    guard isCurrentRequest(item) else { return }
    guard inFlightDownloads[item.file.path]?.token == entry.token else { return }
    if knownSources[item.file.path] == item.sourceDigest { return }

    guard let jpeg else {
      logger.debug("Chat member picture could not be decoded; not saved")
      knownSources[item.file.path] = item.sourceDigest
      return
    }
    do {
      try ensureProtectedAccountDirectory(for: context)
      // The extension runs while the phone is locked, any time after its first unlock.
      try jpeg.write(to: item.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      LocalCacheFileProtection.protect(item.file, logger: logger)
      try Data(item.sourceDigest.utf8).write(
        to: item.sourceRecord, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      LocalCacheFileProtection.protect(item.sourceRecord, logger: logger)
      knownSources[item.file.path] = item.sourceDigest
    } catch {
      protectedAccountHashes.remove(context.accountHash)
      protectedRootDir = false
      logger.debug("Chat member picture not saved: \(error.localizedDescription)")
    }
  }

  private func ensureProtectedAccountDirectory(for context: SaveContext) throws {
    guard !protectedAccountHashes.contains(context.accountHash) else { return }
    try FileManager.default.createDirectory(at: context.accountDir, withIntermediateDirectories: true)
    if !protectedRootDir {
      let rootDir = ChatAvatarFiles.directory(in: context.container)
      LocalCacheFileProtection.protect(rootDir, logger: logger)
      protectedRootDir = true
    }
    LocalCacheFileProtection.protect(context.accountDir, logger: logger)
    protectedAccountHashes.insert(context.accountHash)
  }

  private func clearInFlightEntry(token: UUID, forPath path: String) {
    if inFlightDownloads[path]?.token == token {
      inFlightDownloads.removeValue(forKey: path)
    }
  }
}
