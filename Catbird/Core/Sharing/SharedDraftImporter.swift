import CatbirdShared
import Foundation
import SwiftUI
import OSLog


/// Utility to convert inbound share payloads into a PostComposerDraft.
enum SharedDraftImporter {
    private static let logger = Logger(subsystem: "blue.catbird", category: "SharedDraftImporter")

  struct ImportedDraft {
    let draft: PostComposerDraft
    /// Incoming media source URLs that were copied into managed composer storage
    /// and can be deleted once the composer accepts the draft.
    let importedIncomingMediaURLs: [URL]
  }

  static func makeDraft(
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

  static func makeDraftWithManagedMedia(
    text: String?,
    urls: [URL]?,
    imageURLs: [URL]?,
    imagesData: [Data]?,
    videoURLs: [URL]?,
    managedDraftsDirectory: URL? = CodableMediaItem.draftImagesDirectory,
    fileManager: FileManager = .default
  ) -> ImportedDraft {
    logger.info("🏗️ makeDraft called")
    logger.debug("  Text: \(text?.prefix(50) ?? "nil"), URLs: \(urls?.count ?? 0), Image URLs: \(imageURLs?.count ?? 0), Image data: \(imagesData?.count ?? 0), Video URLs: \(videoURLs?.count ?? 0)")

    var combined = text ?? ""
    var importedIncomingMediaURLs: [URL] = []

    // Safely append URLs if present
    if let urls = urls, !urls.isEmpty {
      let urlText = urls.map { $0.absoluteString }.joined(separator: " ")
      combined += (combined.isEmpty ? "" : " ") + urlText
      logger.debug("  Added \(urls.count) URLs to text")
    }

    // Build image media items from imageURLs if available
    var mediaItems: [CodableMediaItem] = []
    if let imageURLs = imageURLs, !imageURLs.isEmpty {
      logger.info("📷 Processing \(imageURLs.count) image URLs (max 4)")

      for url in imageURLs.prefix(4) {
        let item = PostComposerViewModel.MediaItem()
        let rawImageURLString: String
        if let managedDraftsDirectory,
           let data = try? Data(contentsOf: url),
           let write = CodableMediaItem.writeImageData(
             data,
             directory: managedDraftsDirectory,
             fileManager: fileManager
           ) {
          rawImageURLString = write.urlString
          importedIncomingMediaURLs.append(url)
        } else {
          rawImageURLString = url.absoluteString
        }
        let codable = CodableMediaItem(
          altText: item.altText,
          aspectRatio: item.aspectRatio,
          isLoading: item.isLoading,
          isAudioVisualizerVideo: item.isAudioVisualizerVideo,
          rawVideoURLString: nil,
          rawImageURLString: rawImageURLString
        )
        mediaItems.append(codable)
        logger.debug("  Added image: \(url.lastPathComponent)")
      }

      logger.info("  Created \(mediaItems.count) media items from image URLs")
    } else if let imagesData = imagesData, !imagesData.isEmpty {
      logger.info("📷 Processing \(imagesData.count) legacy image data items (max 4)")
      // Legacy path: write imagesData to App Group for consistency
      guard let dir = managedDraftsDirectory else {
        logger.error("❌ Cannot access App Group container - skipping image import")
        let draft = PostComposerDraft(
          postText: combined,
          mediaItems: [],
          videoItem: nil,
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
        return ImportedDraft(draft: draft, importedIncomingMediaURLs: importedIncomingMediaURLs)
      }

      try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
      logger.debug("  Created SharedDrafts directory at: \(dir.path)")

      for (index, data) in imagesData.prefix(4).enumerated() {
        guard let write = CodableMediaItem.writeImageData(
          data,
          directory: dir,
          fileManager: fileManager
        ) else {
          logger.error("  ❌ Failed to write image \(index + 1)")
          continue
        }
        let item = PostComposerViewModel.MediaItem()
        let codable = CodableMediaItem(
          altText: item.altText,
          aspectRatio: item.aspectRatio,
          isLoading: item.isLoading,
          isAudioVisualizerVideo: item.isAudioVisualizerVideo,
          rawVideoURLString: nil,
          rawImageURLString: write.urlString
        )
        mediaItems.append(codable)
      }

      logger.info("  Created \(mediaItems.count) media items from legacy image data")
    }

    // Prefer first video URL if available (safely unwrap)
    let videoDraftItem: CodableMediaItem? = {
      guard let videoURLs = videoURLs, let url = videoURLs.first else {
        logger.debug("  No video URLs provided")
        return nil
      }

      logger.info("🎥 Processing video URL: \(url.lastPathComponent)")

      var resolvedVideoURL = url
      if let managedDraftsDirectory, url.isFileURL, fileManager.fileExists(atPath: url.path) {
        let capturedDir = managedDraftsDirectory.appendingPathComponent("CapturedMedia", isDirectory: true)
        let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension
        let destinationURL = capturedDir
          .appendingPathComponent(UUID().uuidString)
          .appendingPathExtension(ext)
        do {
          try fileManager.createDirectory(at: capturedDir, withIntermediateDirectories: true)
          try fileManager.copyItem(at: url, to: destinationURL)
          resolvedVideoURL = destinationURL
          importedIncomingMediaURLs.append(url)
        } catch {
          logger.error("  ❌ Failed to copy incoming video to managed storage: \(error.localizedDescription)")
        }
      }

      var vmItem = PostComposerViewModel.MediaItem(url: resolvedVideoURL)
      vmItem.isLoading = false
      return CodableMediaItem(from: vmItem)
    }()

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

    logger.info("✅ Draft created - Post text length: \(draft.postText.count), Media items: \(draft.mediaItems.count), Has video: \(draft.videoItem != nil)")

    return ImportedDraft(draft: draft, importedIncomingMediaURLs: importedIncomingMediaURLs)
  }
}
