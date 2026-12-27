import CatbirdShared
import Foundation
import OSLog

/// Utility to convert inbound share payloads into a PostComposerDraft.
enum SharedDraftImporter {
  private static let logger = Logger(subsystem: "blue.catbird", category: "SharedDraftImporter")

  struct ImportedDraft: @unchecked Sendable {
    let draft: PostComposerDraft
    /// Incoming media source URLs that were copied into managed composer storage
    /// and can be deleted once the composer accepts the draft.
    let importedIncomingMediaURLs: [URL]
    /// Managed `SharedDrafts/CapturedMedia/` video copies created during import
    /// that must be removed if the import is cancelled, superseded, or dropped.
    let copiedManagedVideoURLs: [URL]

    init(
      draft: PostComposerDraft,
      importedIncomingMediaURLs: [URL],
      copiedManagedVideoURLs: [URL] = []
    ) {
      self.draft = draft
      self.importedIncomingMediaURLs = importedIncomingMediaURLs
      self.copiedManagedVideoURLs = copiedManagedVideoURLs
    }
  }

  nonisolated static func makeDraft(
    text: String?,
    urls: [URL]?,
    imageURLs: [URL]?,
    imagesData: [Data]?,
    videoURLs: [URL]?
  ) -> PostComposerDraft {
    makeDraftWithManagedMedia(
      text: text,
      urls: urls,
      imageURLs: imageURLs,
      imagesData: imagesData,
      videoURLs: videoURLs
    ).draft
  }

  nonisolated static func makeDraftWithManagedMedia(
    text: String?,
    urls: [URL]?,
    imageURLs: [URL]?,
    imagesData: [Data]?,
    videoURLs: [URL]?,
    managedDraftsDirectory: URL? = CodableMediaItem.draftImagesDirectory,
    fileManager: FileManager = .default
  ) -> ImportedDraft {
    dispatchPrecondition(condition: .notOnQueue(.main))
    logger.info("🏗️ makeDraft called")

    var combined = text ?? ""
    var importedIncomingMediaURLs: [URL] = []
    var copiedManagedVideoURLs: [URL] = []

    // Safely append URLs if present
    if let urls = urls, !urls.isEmpty {
      let urlText = urls.map { $0.absoluteString }.joined(separator: " ")
      combined += (combined.isEmpty ? "" : " ") + urlText
      logger.debug("  Added \(urls.count) URLs to text")
    }

    let mediaItems = makeMediaItems(
      imageURLs: imageURLs,
      imagesData: imagesData,
      managedDraftsDirectory: managedDraftsDirectory,
      fileManager: fileManager,
      importedIncomingMediaURLs: &importedIncomingMediaURLs
    )
    let videoDraftItem = importVideoURLs(
      videoURLs,
      managedDraftsDirectory: managedDraftsDirectory,
      fileManager: fileManager,
      importedIncomingMediaURLs: &importedIncomingMediaURLs,
      copiedManagedVideoURLs: &copiedManagedVideoURLs
    )

    let draft = PostComposerDraft(
      postText: combined,
      mediaItems: mediaItems,
      videoItem: videoDraftItem,
      selectedGif: nil,
      selectedLanguages: [],
      selectedLabels: [],
      outlineTags: [],
      threadEntries: [],
      isThreadMode: false,
      currentThreadIndex: 0,
      parentPostURI: nil,
      quotedPostURI: nil
    )

    logger.info(
      "✅ Draft created - Post text length: \(draft.postText.count), Media items: \(draft.mediaItems.count), Has video: \(draft.videoItem != nil)"
    )

    return ImportedDraft(
      draft: draft,
      importedIncomingMediaURLs: importedIncomingMediaURLs,
      copiedManagedVideoURLs: copiedManagedVideoURLs
    )
  }

  nonisolated private static func makeMediaItems(
    imageURLs: [URL]?,
    imagesData: [Data]?,
    managedDraftsDirectory: URL?,
    fileManager: FileManager,
    importedIncomingMediaURLs: inout [URL]
  ) -> [CodableMediaItem] {
    if let imageURLs, !imageURLs.isEmpty {
      return importImageURLs(
        imageURLs,
        managedDraftsDirectory: managedDraftsDirectory,
        fileManager: fileManager,
        importedIncomingMediaURLs: &importedIncomingMediaURLs
      )
    }
    if let imagesData, !imagesData.isEmpty {
      return importLegacyImagesData(
        imagesData,
        managedDraftsDirectory: managedDraftsDirectory,
        fileManager: fileManager
      )
    }
    return []
  }

  nonisolated private static func importImageURLs(
    _ imageURLs: [URL],
    managedDraftsDirectory: URL?,
    fileManager: FileManager,
    importedIncomingMediaURLs: inout [URL]
  ) -> [CodableMediaItem] {
    logger.info("📷 Processing \(imageURLs.count) image URLs (max 4)")
    var mediaItems: [CodableMediaItem] = []

    for url in imageURLs.prefix(4) {
      guard !Task.isCancelled else { break }
      let rawImageURLString: String
      if let managedDraftsDirectory,
        let rawData = try? Data(contentsOf: url),
        let write = CodableMediaItem.writeImageData(
          SharedImageAttachmentExtractor.rescuedImageData(from: rawData),
          directory: managedDraftsDirectory,
          fileManager: fileManager
        )
      {
        rawImageURLString = write.urlString
        importedIncomingMediaURLs.append(url)
      } else {
        rawImageURLString = url.absoluteString
      }
      mediaItems.append(
        CodableMediaItem(
          altText: "",
          aspectRatio: nil,
          isLoading: false,
          isAudioVisualizerVideo: false,
          rawVideoURLString: nil,
          rawImageURLString: rawImageURLString
        )
      )
      logger.debug("  Added image: \(url.lastPathComponent)")
    }

    logger.info("  Created \(mediaItems.count) media items from image URLs")
    return mediaItems
  }

  nonisolated private static func importLegacyImagesData(
    _ imagesData: [Data],
    managedDraftsDirectory: URL?,
    fileManager: FileManager
  ) -> [CodableMediaItem] {
    logger.info("📷 Processing \(imagesData.count) legacy image data items (max 4)")
    guard let dir = managedDraftsDirectory else {
      logger.error("❌ Cannot access App Group container - skipping image import")
      return []
    }

    try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
    logger.debug("  Created SharedDrafts directory at: \(dir.path)")

    var mediaItems: [CodableMediaItem] = []
    for (index, rawData) in imagesData.prefix(4).enumerated() {
      guard !Task.isCancelled else { break }
      guard
        let write = CodableMediaItem.writeImageData(
          SharedImageAttachmentExtractor.rescuedImageData(from: rawData),
          directory: dir,
          fileManager: fileManager
        )
      else {
        logger.error("  ❌ Failed to write image \(index + 1)")
        continue
      }
      mediaItems.append(
        CodableMediaItem(
          altText: "",
          aspectRatio: nil,
          isLoading: false,
          isAudioVisualizerVideo: false,
          rawVideoURLString: nil,
          rawImageURLString: write.urlString
        )
      )
    }

    logger.info("  Created \(mediaItems.count) media items from legacy image data")
    return mediaItems
  }

  nonisolated private static func importVideoURLs(
    _ videoURLs: [URL]?,
    managedDraftsDirectory: URL?,
    fileManager: FileManager,
    importedIncomingMediaURLs: inout [URL],
    copiedManagedVideoURLs: inout [URL]
  ) -> CodableMediaItem? {
    guard !Task.isCancelled, let videoURLs = videoURLs, let url = videoURLs.first else {
      logger.debug("  No video URLs provided")
      return nil
    }

    logger.info("🎥 Processing video URL: \(url.lastPathComponent)")

    var resolvedVideoURL = url
    if let managedDraftsDirectory, url.isFileURL, fileManager.fileExists(atPath: url.path) {
      let capturedDir = managedDraftsDirectory.appendingPathComponent("CapturedMedia", isDirectory: true)
      let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension
      let destinationURL = capturedDir.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
      do {
        try fileManager.createDirectory(at: capturedDir, withIntermediateDirectories: true)
        try fileManager.copyItem(at: url, to: destinationURL)
        if Task.isCancelled {
          try? fileManager.removeItem(at: destinationURL)
          return nil
        }
        resolvedVideoURL = destinationURL
        importedIncomingMediaURLs.append(url)
        copiedManagedVideoURLs.append(destinationURL)
      } catch {
        logger.error("  ❌ Failed to copy incoming video to managed storage: \(error.localizedDescription)")
      }
    }

    var item = CodableMediaItem(
      altText: "",
      aspectRatio: nil,
      isLoading: false,
      isAudioVisualizerVideo: false,
      rawVideoURLString: resolvedVideoURL.absoluteString,
      rawImageURLString: nil
    )
    item.attachmentID = UUID()
    return item
  }

  /// Removes managed video copies strictly scoped to `<sharedDraftsDirectory>/CapturedMedia/`.
  nonisolated static func removeCopiedManagedVideos(
    _ urls: [URL],
    sharedDraftsDirectory: URL?,
    fileManager: FileManager = .default
  ) {
    dispatchPrecondition(condition: .notOnQueue(.main))
    guard let sharedDraftsDirectory, !urls.isEmpty else { return }
    let capturedDir =
      sharedDraftsDirectory
      .appendingPathComponent("CapturedMedia", isDirectory: true)
      .standardizedFileURL
    let prefix = capturedDir.path.hasSuffix("/") ? capturedDir.path : capturedDir.path + "/"
    for url in urls where url.isFileURL {
      guard url.standardizedFileURL.path.hasPrefix(prefix) else { continue }
      try? fileManager.removeItem(at: url)
    }
  }
}
