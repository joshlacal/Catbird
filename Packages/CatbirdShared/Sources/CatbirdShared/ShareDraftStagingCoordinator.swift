import Foundation

/// Failures returned when transactionally staging a shared draft for main-app handoff.
public enum ShareDraftStagingError: Error, Equatable, Sendable {
  case storageUnavailable
  case fileStagingFailed
  case encodingFailed
  case payloadTooLarge
}

/// Inputs for a single transactional staging attempt.
public struct ShareDraftStagingRequest: Equatable, Sendable {
  public let accountDID: String
  public let text: String?
  public let urls: [URL]
  public let imageURLs: [URL]
  public let videoURLs: [URL]

  public init(
    accountDID: String,
    text: String?,
    urls: [URL],
    imageURLs: [URL],
    videoURLs: [URL]
  ) {
    self.accountDID = accountDID
    self.text = text
    self.urls = urls
    self.imageURLs = imageURLs
    self.videoURLs = videoURLs
  }
}

/// Committed payload metadata returned after a successful transactional staging commit.
public struct ShareDraftCommitResult: Equatable, Sendable {
  public let accountDID: String
  public let imageURLs: [URL]
  public let videoURLs: [URL]
  public let payloadData: Data

  public init(
    accountDID: String,
    imageURLs: [URL],
    videoURLs: [URL],
    payloadData: Data
  ) {
    self.accountDID = accountDID
    self.imageURLs = imageURLs
    self.videoURLs = videoURLs
    self.payloadData = payloadData
  }
}

/// Coordinates transactional file staging, payload encoding/commit, rollback on failure,
/// and reference-safe temporary file cleanup for Share Extension handoffs.
@MainActor
public final class ShareDraftStagingCoordinator {
  private let defaults: UserDefaults
  private let containerURL: URL?
  private let fileManager: FileManager
  private let maxPayloadBytes: Int

  public private(set) var stagingDirectory: URL?
  public private(set) var trackedFileURLs: Set<URL> = []
  public private(set) var hasCommitted = false

  public init(
    defaults: UserDefaults = AppGroupConstants.sharedDefaults ?? .standard,
    containerURL: URL? = AppGroupConstants.containerURL,
    fileManager: FileManager = .default,
    maxPayloadBytes: Int = ShareComposerLimits.maxPayloadBytes
  ) {
    self.defaults = defaults
    self.containerURL = containerURL
    self.fileManager = fileManager
    self.maxPayloadBytes = maxPayloadBytes
  }

  /// Creates and remembers a fresh session staging directory for initial attachment extraction.
  public func makeSessionStagingDirectory(for accountDID: String) -> URL? {
    guard let accountDir = try? prepareIncomingDirectory(for: accountDID) else {
      return nil
    }
    let sessionDir = accountDir.appendingPathComponent("Session-\(UUID().uuidString)", isDirectory: true)
    do {
      try fileManager.createDirectory(at: sessionDir, withIntermediateDirectories: true)
      stagingDirectory = sessionDir
      return sessionDir
    } catch {
      return nil
    }
  }

  /// Registers temporary files created during attachment extraction so they are cleaned up on cancel or commit.
  public func trackTemporaryFiles(_ urls: [URL]) {
    trackedFileURLs.formUnion(urls)
  }

  /// Deletes a single user-removed temporary file unless a committed payload still references it.
  public func removeTrackedFile(_ fileURL: URL) {
    let protectedPaths = committedPayloadFilePaths()
    if !protectedPaths.contains(fileURL.standardizedFileURL.path) {
      try? fileManager.removeItem(at: fileURL)
    }
    trackedFileURLs.remove(fileURL)
  }

  /// Transactionally stages all chosen media files, encodes and size-checks the payload,
  /// commits it to App Group `UserDefaults`, and cleans up unreferenced temporary files.
  ///
  /// On any failure, newly created destination copies are rolled back, original session files
  /// remain intact for retry, and any previously committed handoff in `UserDefaults` is preserved.
  public func stageAndCommit(
    _ request: ShareDraftStagingRequest
  ) -> Result<ShareDraftCommitResult, ShareDraftStagingError> {
    let destinationDir: URL
    do {
      destinationDir = try prepareIncomingDirectory(for: request.accountDID)
    } catch let error as ShareDraftStagingError {
      return .failure(error)
    } catch {
      return .failure(.fileStagingFailed)
    }

    var createdAttemptURLs: [URL] = []
    var reservedPaths: Set<String> = []

    let stagedImages: [URL]
    let stagedVideos: [URL]
    do {
      stagedImages = try copyFiles(
        request.imageURLs,
        to: destinationDir,
        createdAttemptURLs: &createdAttemptURLs,
        reservedPaths: &reservedPaths
      )
      stagedVideos = try copyFiles(
        request.videoURLs,
        to: destinationDir,
        createdAttemptURLs: &createdAttemptURLs,
        reservedPaths: &reservedPaths
      )
    } catch {
      rollback(createdAttemptURLs)
      return .failure(.fileStagingFailed)
    }

    let payloadData: Data
    switch encodePayload(request: request, imageURLs: stagedImages, videoURLs: stagedVideos) {
    case .success(let data):
      payloadData = data
    case .failure(let error):
      rollback(createdAttemptURLs)
      return .failure(error)
    }

    defaults.set(payloadData, forKey: AppGroupConstants.UserDefaultsKeys.incomingSharedDraft)
    defaults.synchronize()

    let committedURLs = Set(stagedImages + stagedVideos)
    hasCommitted = true
    cleanupAfterCommit(keeping: committedURLs)

    return .success(
      ShareDraftCommitResult(
        accountDID: request.accountDID,
        imageURLs: stagedImages,
        videoURLs: stagedVideos,
        payloadData: payloadData
      )
    )
  }

  /// Removes temporary files and the session directory when the user cancels or dismisses without committing.
  /// Never removes files or directories referenced by a committed payload in `UserDefaults`.
  public func cleanupTemporaryFilesIfUncommitted() {
    guard !hasCommitted else { return }
    let protectedPaths = committedPayloadFilePaths()
    removeUnprotectedTrackedFiles(protectedPaths: protectedPaths)
    trackedFileURLs.removeAll()
    removeStagingDirectoryIfUnreferenced(protectedPaths: protectedPaths)
  }
}

// MARK: - Private Staging & Cleanup Helpers

extension ShareDraftStagingCoordinator {
  private func prepareIncomingDirectory(for accountDID: String) throws -> URL {
    guard let containerURL,
      let dirName = ShareComposerHelpers.sanitizedAccountDirectoryName(for: accountDID)
    else {
      throw ShareDraftStagingError.storageUnavailable
    }
    let directory =
      containerURL
      .appendingPathComponent(AppGroupConstants.ContainerPaths.sharedDraftsDirectory, isDirectory: true)
      .appendingPathComponent("Incoming", isDirectory: true)
      .appendingPathComponent(dirName, isDirectory: true)
    try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func copyFiles(
    _ sourceURLs: [URL],
    to destinationDir: URL,
    createdAttemptURLs: inout [URL],
    reservedPaths: inout Set<String>
  ) throws -> [URL] {
    var copiedURLs: [URL] = []
    copiedURLs.reserveCapacity(sourceURLs.count)

    for sourceURL in sourceURLs {
      guard fileManager.fileExists(atPath: sourceURL.path) else {
        throw ShareDraftStagingError.fileStagingFailed
      }
      let destinationURL = makeUniqueDestinationURL(
        for: sourceURL,
        in: destinationDir,
        reservedPaths: &reservedPaths
      )
      try fileManager.copyItem(at: sourceURL, to: destinationURL)
      createdAttemptURLs.append(destinationURL)
      copiedURLs.append(destinationURL)
    }

    return copiedURLs
  }

  private func makeUniqueDestinationURL(
    for sourceURL: URL,
    in destinationDir: URL,
    reservedPaths: inout Set<String>
  ) -> URL {
    let baseName = sourceURL.lastPathComponent
    let preferred = destinationDir.appendingPathComponent(baseName)
    let preferredPath = preferred.standardizedFileURL.path
    if !fileManager.fileExists(atPath: preferred.path), !reservedPaths.contains(preferredPath) {
      reservedPaths.insert(preferredPath)
      return preferred
    }

    let unique = destinationDir.appendingPathComponent("\(UUID().uuidString)-\(baseName)")
    reservedPaths.insert(unique.standardizedFileURL.path)
    return unique
  }

  private func encodePayload(
    request: ShareDraftStagingRequest,
    imageURLs: [URL],
    videoURLs: [URL]
  ) -> Result<Data, ShareDraftStagingError> {
    let payload = SharedIncomingPayload(
      accountDID: request.accountDID,
      text: request.text,
      urls: request.urls.map(\.absoluteString),
      imageURLs: imageURLs.map(\.absoluteString),
      images: nil,
      videoURLs: videoURLs.map(\.absoluteString)
    )
    guard let data = SharedIPCSerialization.encode(payload, context: "ShareDraftStagingCoordinator.encodePayload")
    else {
      return .failure(.encodingFailed)
    }
    guard data.count <= maxPayloadBytes else {
      return .failure(.payloadTooLarge)
    }
    return .success(data)
  }

  private func rollback(_ createdURLs: [URL]) {
    for fileURL in createdURLs {
      try? fileManager.removeItem(at: fileURL)
    }
  }

  private func cleanupAfterCommit(keeping committedURLs: Set<URL>) {
    var protectedPaths = Set(committedURLs.map { $0.standardizedFileURL.path })
    protectedPaths.formUnion(committedPayloadFilePaths())
    removeUnprotectedTrackedFiles(protectedPaths: protectedPaths)
    trackedFileURLs = committedURLs
    removeStagingDirectoryIfUnreferenced(protectedPaths: protectedPaths)
  }

  private func removeUnprotectedTrackedFiles(protectedPaths: Set<String>) {
    for fileURL in trackedFileURLs where !protectedPaths.contains(fileURL.standardizedFileURL.path) {
      try? fileManager.removeItem(at: fileURL)
    }
  }

  private func removeStagingDirectoryIfUnreferenced(protectedPaths: Set<String>) {
    guard let stagingDirectory else { return }
    let stagingPath = stagingDirectory.standardizedFileURL.path
    let stagingPrefix = stagingPath.hasSuffix("/") ? stagingPath : "\(stagingPath)/"
    let hasProtectedDescendant = protectedPaths.contains { path in
      path == stagingPath || path.hasPrefix(stagingPrefix)
    }
    guard !hasProtectedDescendant else { return }
    try? fileManager.removeItem(at: stagingDirectory)
    self.stagingDirectory = nil
  }

  private func committedPayloadFilePaths() -> Set<String> {
    guard let data = defaults.data(forKey: AppGroupConstants.UserDefaultsKeys.incomingSharedDraft),
      let payload = SharedIPCSerialization.decode(
        SharedIncomingPayload.self,
        from: data,
        context: "ShareDraftStagingCoordinator.committedPayloadFilePaths"
      )
    else {
      return []
    }
    let urls = (payload.imageURLs + payload.videoURLs).compactMap(URL.init(string:)).filter(\.isFileURL)
    return Set(urls.map { $0.standardizedFileURL.path })
  }
}
