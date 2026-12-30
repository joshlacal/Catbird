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
  private let stagingCoordinator: ShareDraftStagingCoordinator
  private var hasLoaded = false

  init(
    defaults: UserDefaults = AppGroupConstants.sharedDefaults ?? .standard,
    containerURL: URL? = AppGroupConstants.containerURL,
    fileManager: FileManager = .default,
    maxPayloadBytes: Int = ShareComposerLimits.maxPayloadBytes
  ) {
    self.defaults = defaults
    self.stagingCoordinator = ShareDraftStagingCoordinator(
      defaults: defaults,
      containerURL: containerURL,
      fileManager: fileManager,
      maxPayloadBytes: maxPayloadBytes
    )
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

    let sessionStagingDir = stagingCoordinator.makeSessionStagingDirectory(for: initialAccountDID)

    let extracted = await ShareAttachmentExtractor.extractAll(
      from: inputItems,
      stagingDirectory: sessionStagingDir
    )
    stagingCoordinator.trackTemporaryFiles(extracted.createdFileURLs)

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
    stagingCoordinator.removeTrackedFile(removed.fileURL)
    inlineErrorMessage = nil
  }

  func removeVideo() {
    guard let removed = video else { return }
    video = nil
    stagingCoordinator.removeTrackedFile(removed.fileURL)
    inlineErrorMessage = nil
  }

  func stagePayloadForSelectedAccount() -> String? {
    guard let accountDID = selectedAccountDID, canSubmit else { return nil }
    inlineErrorMessage = nil
    phase = .saving

    let keptImages = showsPhotos ? images.map(\.fileURL) : []
    let keptVideos = showsVideo ? [video?.fileURL].compactMap { $0 } : []

    let trimmedText = postText.trimmingCharacters(in: .whitespacesAndNewlines)
    let textPayload: String? = trimmedText.isEmpty ? nil : postText
    let urlsPayload = ShareComposerHelpers.deduplicatedURLs(sharedURLs, excludingText: textPayload)

    let request = ShareDraftStagingRequest(
      accountDID: accountDID,
      text: textPayload,
      urls: urlsPayload,
      imageURLs: keptImages,
      videoURLs: keptVideos
    )

    switch stagingCoordinator.stageAndCommit(request) {
    case .success(let commit):
      return commit.accountDID
    case .failure(let error):
      shareLogger.warning("SharedDraftImporter: Transactional staging failed: \(String(describing: error))")
      phase = .ready
      inlineErrorMessage = errorMessage(for: error)
      return nil
    }
  }

  func markSavedInline(message: String) {
    phase = .savedInline(message)
  }

  func cleanupTemporaryFilesIfUncommitted() {
    stagingCoordinator.cleanupTemporaryFilesIfUncommitted()
  }
}

// MARK: - Private Error & Thumbnail Helpers

extension ShareComposerViewModel {
  private func errorMessage(for error: ShareDraftStagingError) -> String {
    switch error {
    case .payloadTooLarge:
      return String(
        localized: "This draft is too large to save. Try removing an attachment.",
        comment: "Inline error when a staged share payload exceeds the 1 MB UserDefaults limit."
      )
    case .storageUnavailable, .fileStagingFailed, .encodingFailed:
      return String(
        localized: "Couldn’t prepare your attachments. Please try again.",
        comment: "Inline error when transactional attachment staging fails in the Share Extension."
      )
    }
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
