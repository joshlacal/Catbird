import Foundation

// MARK: - Media Directories & Off-Main Cleanup

extension IncomingSharedDraftHandler {
  nonisolated static func defaultSharedDraftsDirectory(fileManager: FileManager = .default) -> URL? {
    fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroupSuiteName)?
      .appendingPathComponent("SharedDrafts", isDirectory: true)
  }

  static func sanitizedAccountDirectoryName(for accountDID: String) -> String? {
    let trimmed = accountDID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else { return nil }
    let sanitized = String(trimmed.map { ":/\\#?\0".contains($0) ? "_" : $0 })
    guard !sanitized.isEmpty, sanitized != ".", sanitized != ".." else { return nil }
    return sanitized
  }

  static func incomingMediaRootDirectory(sharedDraftsDirectory: URL? = defaultSharedDraftsDirectory()) -> URL? {
    sharedDraftsDirectory?.appendingPathComponent(incomingMediaSubdirectory, isDirectory: true)
  }

  static func incomingMediaDirectory(
    for accountDID: String, sharedDraftsDirectory: URL? = defaultSharedDraftsDirectory()
  ) -> URL? {
    guard let incomingRoot = incomingMediaRootDirectory(sharedDraftsDirectory: sharedDraftsDirectory),
      let dirName = sanitizedAccountDirectoryName(for: accountDID)
    else { return nil }
    return incomingRoot.appendingPathComponent(dirName, isDirectory: true)
  }

  static func scheduleCopiedVideoCleanup(
    files: [URL], sharedDraftsDirectory: URL?, fileManager: FileManager
  ) -> Task<Void, Never>? {
    guard sharedDraftsDirectory != nil, !files.isEmpty else { return nil }
    nonisolated(unsafe) let workerFileManager = fileManager
    return Task.detached(priority: .utility) {
      SharedDraftImporter.removeCopiedManagedVideos(
        files, sharedDraftsDirectory: sharedDraftsDirectory, fileManager: workerFileManager
      )
    }
  }

  static func joinCleanupTasks(
    _ first: Task<Void, Never>?, _ second: Task<Void, Never>?
  ) -> Task<Void, Never>? {
    switch (first, second) {
    case (nil, nil): return nil
    case (let task?, nil), (nil, let task?): return task
    case (let firstTask?, let secondTask?):
      return Task {
        await firstTask.value
        await secondTask.value
      }
    }
  }

  static func scheduleCleanup(
    files: [URL], accountDir: URL?, sharedDraftsDirectory: URL?, fileManager: FileManager
  ) -> Task<Void, Never>? {
    let incomingRoot = incomingMediaRootDirectory(sharedDraftsDirectory: sharedDraftsDirectory)
    let fileURLs = incomingRoot != nil ? files.filter(\.isFileURL) : []
    guard !fileURLs.isEmpty || accountDir != nil else { return nil }
    nonisolated(unsafe) let workerFileManager = fileManager
    return Task.detached(priority: .utility) {
      if let incomingRoot, !fileURLs.isEmpty {
        performRemoveIncomingMediaFiles(fileURLs, incomingRoot: incomingRoot, fileManager: workerFileManager)
      }
      if let accountDir { performRemoveIncomingMediaDirectory(accountDir, fileManager: workerFileManager) }
    }
  }

  nonisolated private static func performRemoveIncomingMediaFiles(
    _ urls: [URL], incomingRoot: URL, fileManager: FileManager
  ) {
    dispatchPrecondition(condition: .notOnQueue(.main))
    let rootPath = incomingRoot.standardizedFileURL.path
    let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
    for url in urls where url.isFileURL {
      guard url.standardizedFileURL.path.hasPrefix(rootPrefix) else { continue }
      try? fileManager.removeItem(at: url)
    }
  }

  nonisolated private static func performRemoveIncomingMediaDirectory(_ accountDir: URL, fileManager: FileManager) {
    dispatchPrecondition(condition: .notOnQueue(.main))
    if fileManager.fileExists(atPath: accountDir.path) { try? fileManager.removeItem(at: accountDir) }
  }
}
