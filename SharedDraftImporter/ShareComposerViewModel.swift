import CatbirdShared
import Foundation
import OSLog
import Observation
import UIKit

private let shareLogger = Logger(subsystem: "blue.catbird", category: "ShareExtension")

/// ViewModel managing attachment extraction, account selection, media editing,
/// payload staging, and temporary file cleanup for the Share Extension inline composer.
@MainActor
@Observable
final class ShareComposerViewModel {
  struct StagedImageItem: Identifiable {
    let id = UUID()
    let fileURL: URL
    var thumbnail: UIImage?
  }

  struct StagedVideoItem: Identifiable {
    let id = UUID()
    let fileURL: URL
    var thumbnail: UIImage?
    var formattedDuration: String?
  }

  enum Phase: Equatable {
    case loading
    case signedOut
    case empty
    case ready
    case saving
    case savedInline(String)
  }

  var phase: Phase = .loading
  var accounts: [WidgetAccount] = []
  var selectedAccountDID: String?
  var postText = ""
  var linkTitle: String?
  var sharedURLs: [URL] = []
  var images: [StagedImageItem] = []
  var video: StagedVideoItem?
  var droppedExcessImageCount = 0
  var mixedMediaChoice: ShareMixedMediaChoice = .photos
  var inlineErrorMessage: String?

  private let defaults: UserDefaults
  private let containerURL: URL?
  private let fileManager: FileManager
  private var stagingDirectory: URL?
  private var trackedFileURLs: Set<URL> = []
  private var hasCommitted = false
  private var hasLoaded = false

  init(
    defaults: UserDefaults = AppGroupConstants.sharedDefaults ?? .standard,
    containerURL: URL? = AppGroupConstants.containerURL,
    fileManager: FileManager = .default
  ) {
    self.defaults = defaults
    self.containerURL = containerURL
    self.fileManager = fileManager
  }

  var selectedAccount: WidgetAccount? {
    guard let selectedAccountDID else { return accounts.first }
    return accounts.first(where: { $0.did == selectedAccountDID }) ?? accounts.first
  }

  var canSwitchAccounts: Bool {
    accounts.count >= 2
  }

  var hasMixedMediaConflict: Bool {
    !images.isEmpty && video != nil
  }

  var showsPhotos: Bool {
    !images.isEmpty && (!hasMixedMediaConflict || mixedMediaChoice == .photos)
  }

  var showsVideo: Bool {
    video != nil && (!hasMixedMediaConflict || mixedMediaChoice == .video)
  }

  var primaryLinkURL: URL? {
    sharedURLs.first
  }

  var remainingGraphemes: Int {
    ShareComposerHelpers.remainingGraphemes(for: postText)
  }

  var isOverCharacterLimit: Bool {
    remainingGraphemes < 0
  }

  var warningBannerMessage: String? {
    ShareComposerHelpers.warningBannerMessage(
      droppedExcessImageCount: droppedExcessImageCount,
      hasMixedMediaConflict: hasMixedMediaConflict,
      selectedChoice: mixedMediaChoice
    )
  }

  var canSubmit: Bool {
    guard phase == .ready, selectedAccountDID != nil, !isOverCharacterLimit else {
      return false
    }
    let hasText = !postText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return hasText || !sharedURLs.isEmpty || showsPhotos || showsVideo
  }

  func load(from inputItems: [NSExtensionItem]) async {
    guard !hasLoaded else { return }
    hasLoaded = true

    let selection = ShareComposerHelpers.loadAvailableAccounts(from: defaults)
    accounts = selection.accounts
    selectedAccountDID = selection.defaultAccountDID

    guard let initialAccountDID = selection.defaultAccountDID else {
      shareLogger.warning("SharedDraftImporter: No signed-in account available")
      phase = .signedOut
      return
    }

    let sessionStagingDir = makeSessionStagingDirectory(for: initialAccountDID)
    stagingDirectory = sessionStagingDir

    let extracted = await ShareAttachmentExtractor.extractAll(
      from: inputItems,
      stagingDirectory: sessionStagingDir
    )
    trackedFileURLs.formUnion(extracted.createdFileURLs)

    guard !extracted.summary.isEmpty else {
      cleanupTemporaryFilesIfUncommitted()
      phase = .empty
      return
    }

    postText = extracted.summary.text ?? ""
    linkTitle = extracted.summary.linkTitle
    sharedURLs = extracted.summary.urls
    droppedExcessImageCount = extracted.summary.droppedExcessImageCount
    images = extracted.summary.keptImageURLs.map { StagedImageItem(fileURL: $0) }
    if let videoURL = extracted.summary.keptVideoURL {
      video = StagedVideoItem(fileURL: videoURL)
    }
    phase = .ready

    await loadPreviewThumbnails()
  }

  func selectAccount(_ account: WidgetAccount) {
    selectedAccountDID = account.did
    inlineErrorMessage = nil
  }

  func removeImage(id: UUID) {
    guard let index = images.firstIndex(where: { $0.id == id }) else { return }
    let removed = images.remove(at: index)
    deleteTrackedFile(removed.fileURL)
  }

  func removeVideo() {
    guard let removed = video else { return }
    video = nil
    deleteTrackedFile(removed.fileURL)
  }

  func stagePayloadForSelectedAccount() -> String? {
    guard let accountDID = selectedAccountDID, canSubmit else { return nil }
    inlineErrorMessage = nil
    phase = .saving

    let keptImages = showsPhotos ? images.map(\.fileURL) : []
    let keptVideos = showsVideo ? [video?.fileURL].compactMap { $0 } : []

    let relocatedImages = relocateFiles(keptImages, toAccountDID: accountDID)
    let relocatedVideos = relocateFiles(keptVideos, toAccountDID: accountDID)

    let trimmedText = postText.trimmingCharacters(in: .whitespacesAndNewlines)
    let textPayload: String? = trimmedText.isEmpty ? nil : postText
    let urlsPayload = ShareComposerHelpers.deduplicatedURLs(sharedURLs, excludingText: textPayload)

    guard
      let data = encodePayload(
        accountDID: accountDID,
        text: textPayload,
        urls: urlsPayload,
        imageURLs: relocatedImages,
        videoURLs: relocatedVideos
      )
    else {
      phase = .ready
      inlineErrorMessage = String(
        localized: "This draft is too large to save. Try removing an attachment.",
        comment: "Inline error when a staged share payload exceeds the 1 MB UserDefaults limit."
      )
      return nil
    }

    defaults.set(data, forKey: AppGroupConstants.UserDefaultsKeys.incomingSharedDraft)
    defaults.synchronize()

    let committedSet = Set(relocatedImages + relocatedVideos)
    cleanupUnselectedFiles(keeping: committedSet)
    hasCommitted = true
    return accountDID
  }

  func markSavedInline(message: String) {
    phase = .savedInline(message)
  }

  func cleanupTemporaryFilesIfUncommitted() {
    guard !hasCommitted else { return }
    for fileURL in trackedFileURLs {
      try? fileManager.removeItem(at: fileURL)
    }
    trackedFileURLs.removeAll()
    if let stagingDirectory {
      try? fileManager.removeItem(at: stagingDirectory)
      self.stagingDirectory = nil
    }
  }
}

// MARK: - Private Staging & Thumbnail Helpers

extension ShareComposerViewModel {
  private func incomingDirectory(for accountDID: String) -> URL? {
    guard let containerURL,
      let dirName = ShareComposerHelpers.sanitizedAccountDirectoryName(for: accountDID)
    else {
      return nil
    }
    let dir =
      containerURL
      .appendingPathComponent(AppGroupConstants.ContainerPaths.sharedDraftsDirectory, isDirectory: true)
      .appendingPathComponent("Incoming", isDirectory: true)
      .appendingPathComponent(dirName, isDirectory: true)
    try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func makeSessionStagingDirectory(for accountDID: String) -> URL? {
    guard let accountDir = incomingDirectory(for: accountDID) else { return nil }
    let sessionDir = accountDir.appendingPathComponent("Session-\(UUID().uuidString)", isDirectory: true)
    try? fileManager.createDirectory(at: sessionDir, withIntermediateDirectories: true)
    return sessionDir
  }

  private func relocateFiles(_ urls: [URL], toAccountDID accountDID: String) -> [URL] {
    guard let destinationDir = incomingDirectory(for: accountDID) else { return urls }
    var relocated: [URL] = []
    for sourceURL in urls {
      let destURL = destinationDir.appendingPathComponent(sourceURL.lastPathComponent)
      if sourceURL.standardizedFileURL == destURL.standardizedFileURL {
        relocated.append(sourceURL)
        continue
      }
      do {
        if fileManager.fileExists(atPath: destURL.path) {
          try fileManager.removeItem(at: destURL)
        }
        try fileManager.moveItem(at: sourceURL, to: destURL)
        trackedFileURLs.remove(sourceURL)
        trackedFileURLs.insert(destURL)
        relocated.append(destURL)
      } catch {
        shareLogger.warning("SharedDraftImporter: Keeping original staging path after move error")
        relocated.append(sourceURL)
      }
    }
    return relocated
  }

  private func deleteTrackedFile(_ fileURL: URL) {
    try? fileManager.removeItem(at: fileURL)
    trackedFileURLs.remove(fileURL)
  }

  private func cleanupUnselectedFiles(keeping committedURLs: Set<URL>) {
    for fileURL in trackedFileURLs where !committedURLs.contains(fileURL) {
      try? fileManager.removeItem(at: fileURL)
    }
    trackedFileURLs = committedURLs
    if let stagingDirectory {
      try? fileManager.removeItem(at: stagingDirectory)
      self.stagingDirectory = nil
    }
  }

  private func encodePayload(
    accountDID: String,
    text: String?,
    urls: [URL],
    imageURLs: [URL],
    videoURLs: [URL]
  ) -> Data? {
    let payload = SharedIncomingPayload(
      accountDID: accountDID,
      text: text,
      urls: urls.map(\.absoluteString),
      imageURLs: imageURLs.map(\.absoluteString),
      images: nil,
      videoURLs: videoURLs.map(\.absoluteString)
    )
    guard let data = SharedIPCSerialization.encode(payload, context: "ShareComposerViewModel.encodePayload") else {
      return nil
    }
    guard data.count <= ShareComposerLimits.maxPayloadBytes else {
      shareLogger.warning("SharedDraftImporter: Payload too large (\(data.count) bytes)")
      return nil
    }
    return data
  }

  private func loadPreviewThumbnails() async {
    let imageItems = images.map { ($0.id, $0.fileURL) }
    for (itemID, fileURL) in imageItems {
      let decoded = await Task.detached(priority: .userInitiated) {
        ShareAttachmentExtractor.makeThumbnail(forImageAt: fileURL)
      }.value
      if let index = images.firstIndex(where: { $0.id == itemID }) {
        images[index].thumbnail = decoded
      }
    }

    if let videoItem = video {
      let videoURL = videoItem.fileURL
      let metadata = await Task.detached(priority: .userInitiated) {
        await ShareAttachmentExtractor.makeVideoPreview(for: videoURL)
      }.value
      if video?.id == videoItem.id {
        video?.thumbnail = metadata.thumbnail
        video?.formattedDuration = metadata.formattedDuration
      }
    }
  }
}
