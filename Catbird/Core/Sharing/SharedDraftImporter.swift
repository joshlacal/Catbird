import Foundation
import SwiftUI
import OSLog


/// Utility to convert inbound share payloads into a PostComposerDraft.
enum SharedDraftImporter {
    private static let logger = Logger(subsystem: "blue.catbird", category: "SharedDraftImporter")

  static func makeDraft(
    text: String?,
    urls: [URL]?,
    imageURLs: [URL]?,
    imagesData: [Data]?,
    videoURLs: [URL]?,
    draftImagesDirectory: URL? = CodableMediaItem.draftImagesDirectory,
    capturedVideosDirectory: URL? = try? CapturedVideoStore.applicationStore().managedDirectory
  ) -> PostComposerDraft {
    logger.info("🏗️ makeDraft called")
    logger.debug("  Text: \(text?.prefix(50) ?? "nil"), URLs: \(urls?.count ?? 0), Image URLs: \(imageURLs?.count ?? 0), Image data: \(imagesData?.count ?? 0), Video URLs: \(videoURLs?.count ?? 0)")
    
    var combined = text ?? ""
    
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
        let persistedURLString: String
        if url.isFileURL,
           let data = try? Data(contentsOf: url),
           let managed = CodableMediaItem.writeImageData(data, directory: draftImagesDirectory)?.urlString {
          persistedURLString = managed
        } else {
          persistedURLString = url.absoluteString
        }
        let codable = CodableMediaItem(
          altText: item.altText,
          aspectRatio: item.aspectRatio,
          isLoading: item.isLoading,
          isAudioVisualizerVideo: item.isAudioVisualizerVideo,
          rawVideoURLString: nil,
          rawImageURLString: persistedURLString
        )
        mediaItems.append(codable)
        logger.debug("  Added image: \(url.lastPathComponent)")
      }
      
      logger.info("  Created \(mediaItems.count) media items from image URLs")
    } else if let imagesData = imagesData, !imagesData.isEmpty {
      logger.info("📷 Processing \(imagesData.count) legacy image data items (max 4)")
      // Legacy path: write imagesData to managed draft images directory
      for (index, data) in imagesData.prefix(4).enumerated() {
        if let managed = CodableMediaItem.writeImageData(data, directory: draftImagesDirectory)?.urlString {
          logger.debug("  Wrote image \(index + 1) (\(data.count) bytes)")
          let item = PostComposerViewModel.MediaItem()
          let codable = CodableMediaItem(
            altText: item.altText,
            aspectRatio: item.aspectRatio,
            isLoading: item.isLoading,
            isAudioVisualizerVideo: item.isAudioVisualizerVideo,
            rawVideoURLString: nil,
            rawImageURLString: managed
          )
          mediaItems.append(codable)
        } else {
          logger.error("  ❌ Failed to write image \(index + 1)")
        }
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
      let targetURL = Self.copyIncomingVideoIfPossible(from: url, into: capturedVideosDirectory) ?? url
      var vmItem = PostComposerViewModel.MediaItem(url: targetURL)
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
    
    return draft
  }

  private static func copyIncomingVideoIfPossible(from sourceURL: URL, into directory: URL?) -> URL? {
    guard sourceURL.isFileURL, let directory else { return nil }
    let fileManager = FileManager.default
    guard fileManager.fileExists(atPath: sourceURL.path) else { return nil }
    do {
      try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
      let fileExtension = sourceURL.pathExtension.isEmpty ? "mov" : sourceURL.pathExtension
      let destinationURL = directory
        .appendingPathComponent(UUID().uuidString)
        .appendingPathExtension(fileExtension)
      try fileManager.copyItem(at: sourceURL, to: destinationURL)
      return destinationURL
    } catch {
      logger.error("❌ Failed to copy incoming video to managed directory: \(error.localizedDescription)")
      return nil
    }
  }
}
