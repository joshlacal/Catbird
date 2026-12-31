import AVFoundation
import CatbirdShared
import CoreMedia
import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Result of extracting all attachments from an `NSExtensionContext` into a staging directory.
struct ShareExtractionResult: Sendable {
  let summary: ShareAttachmentSummary
  let stagingDirectory: URL?
  let createdFileURLs: [URL]
}

/// Extracted video preview metadata generated off the main thread.
struct ShareVideoPreviewMetadata: Sendable {
  let thumbnail: UIImage?
  let formattedDuration: String?
}

/// Extracts text, web links, images, and video from Share Extension `NSItemProvider`s
/// while enforcing memory-safe file-backed staging and downsampled thumbnail decoding.
enum ShareAttachmentExtractor {
  private static let thumbnailMaxPixelSize: CGFloat = 320
  private static let videoPosterMaxSize = CGSize(width: 640, height: 360)

  private struct ExtractionAccumulator {
    var text: String?
    var urls: [URL] = []
    var keptImages: [URL] = []
    var droppedExcessImages = 0
    var keptVideo: URL?
    var droppedExcessVideos = 0
    var createdFiles: [URL] = []
  }

  static func extractAll(
    from inputItems: [NSExtensionItem],
    stagingDirectory: URL?
  ) async -> ShareExtractionResult {
    let providers = inputItems.compactMap(\.attachments).flatMap { $0 }
    let linkTitle = extractLinkTitle(from: inputItems)
    var state = ExtractionAccumulator(text: extractFallbackText(from: inputItems))

    for provider in providers {
      await processProvider(provider, stagingDirectory: stagingDirectory, state: &state)
    }

    let (resolvedText, resolvedURLs) = normalizeTextAndURLs(text: state.text, urls: state.urls)
    let summary = ShareAttachmentSummary(
      text: resolvedText,
      linkTitle: linkTitle,
      urls: resolvedURLs,
      keptImageURLs: state.keptImages,
      droppedExcessImageCount: state.droppedExcessImages,
      keptVideoURL: state.keptVideo,
      droppedExcessVideoCount: state.droppedExcessVideos
    )
    return ShareExtractionResult(
      summary: summary,
      stagingDirectory: stagingDirectory,
      createdFileURLs: state.createdFiles
    )
  }

  private static func processProvider(
    _ provider: NSItemProvider,
    stagingDirectory: URL?,
    state: inout ExtractionAccumulator
  ) async {
    if state.text == nil, let loadedText = await loadPlainText(from: provider) {
      state.text = loadedText
    }
    if let loadedURL = await loadWebURL(from: provider) {
      state.urls.append(loadedURL)
    }

    if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
      if state.keptVideo == nil, let stagingDirectory,
        let savedMovie = await saveMovie(from: provider, toDirectory: stagingDirectory)
      {
        state.keptVideo = savedMovie
        state.createdFiles.append(savedMovie)
      } else if state.keptVideo != nil {
        state.droppedExcessVideos += 1
      }
      return
    }

    let isImageProvider =
      provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
      || provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
    guard isImageProvider else { return }

    if state.keptImages.count < ShareComposerLimits.maxImages {
      if let stagingDirectory,
        let savedImage = await SharedImageAttachmentExtractor.saveImage(from: provider, toDirectory: stagingDirectory)
      {
        state.keptImages.append(savedImage)
        state.createdFiles.append(savedImage)
      }
    } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
      state.droppedExcessImages += 1
    }
  }

  /// Decodes a downsampled display thumbnail via ImageIO to stay well within the Share Extension memory budget.
  nonisolated static func makeThumbnail(forImageAt url: URL) -> UIImage? {
    let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else {
      return nil
    }
    let thumbnailOptions: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: thumbnailMaxPixelSize
    ]
    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
      return nil
    }
    return UIImage(cgImage: cgImage)
  }

  /// Extracts a downsampled poster frame and formatted duration string for a staged video file.
  nonisolated static func makeVideoPreview(for url: URL) async -> ShareVideoPreviewMetadata {
    let asset = AVURLAsset(url: url)
    let formattedDuration = await loadFormattedDuration(for: asset)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = videoPosterMaxSize
    let thumbnail: UIImage?
    if let result = try? await generator.image(at: .zero) {
      thumbnail = UIImage(cgImage: result.image)
    } else {
      thumbnail = nil
    }
    return ShareVideoPreviewMetadata(thumbnail: thumbnail, formattedDuration: formattedDuration)
  }
}

// MARK: - Private Extraction Helpers

extension ShareAttachmentExtractor {
  private static func extractLinkTitle(from items: [NSExtensionItem]) -> String? {
    for item in items {
      if let title = item.attributedTitle?.string.trimmingCharacters(in: .whitespacesAndNewlines),
        !title.isEmpty
      {
        return title
      }
    }
    return nil
  }

  private static func extractFallbackText(from items: [NSExtensionItem]) -> String? {
    for item in items {
      if let content = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines),
        !content.isEmpty
      {
        return content
      }
    }
    return nil
  }

  private static func normalizeTextAndURLs(text: String?, urls: [URL]) -> (String?, [URL]) {
    let uniqueWebURLs = ShareComposerHelpers.deduplicatedURLs(urls, excludingText: nil)
    if let trimmedText = text?.trimmingCharacters(in: .whitespacesAndNewlines),
      !trimmedText.isEmpty,
      uniqueWebURLs.count == 1,
      trimmedText == uniqueWebURLs[0].absoluteString
    {
      // Safari frequently sends the shared URL as both plainText and URL; show it in the link preview card.
      return (nil, uniqueWebURLs)
    }
    let deduplicated = ShareComposerHelpers.deduplicatedURLs(uniqueWebURLs, excludingText: text)
    return (text, deduplicated)
  }

  private static func loadPlainText(from provider: NSItemProvider) async -> String? {
    guard provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) else {
      return nil
    }
    nonisolated(unsafe) let unsafeProvider = provider
    return await withCheckedContinuation { continuation in
      unsafeProvider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
        continuation.resume(returning: decodeText(item))
      }
    }
  }

  private static func loadWebURL(from provider: NSItemProvider) async -> URL? {
    guard provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) else {
      return nil
    }
    nonisolated(unsafe) let unsafeProvider = provider
    return await withCheckedContinuation { continuation in
      unsafeProvider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { item, _ in
        guard let url = decodeURL(item),
          let scheme = url.scheme?.lowercased(),
          scheme == "http" || scheme == "https"
        else {
          continuation.resume(returning: nil)
          return
        }
        continuation.resume(returning: url)
      }
    }
  }

  private static func decodeURL(_ item: NSSecureCoding?) -> URL? {
    if let url = item as? URL { return url }
    if let text = item as? String { return URL(string: text) }
    if let data = item as? Data {
      if let url = URL(dataRepresentation: data, relativeTo: nil) { return url }
      if let text = String(data: data, encoding: .utf8) { return URL(string: text) }
    }
    return nil
  }

  private static func decodeText(_ item: NSSecureCoding?) -> String? {
    if let text = item as? String { return text }
    if let attributed = item as? NSAttributedString { return attributed.string }
    if let data = item as? Data { return String(data: data, encoding: .utf8) }
    return nil
  }

  private static func preferredMovieTypeIdentifier(in provider: NSItemProvider) -> String {
    provider.registeredTypeIdentifiers.first { identifier in
      identifier != UTType.movie.identifier && UTType(identifier)?.conforms(to: .movie) == true
    } ?? UTType.movie.identifier
  }

  private static func saveMovie(from provider: NSItemProvider, toDirectory directory: URL) async -> URL? {
    let typeIdentifier = preferredMovieTypeIdentifier(in: provider)
    nonisolated(unsafe) let unsafeProvider = provider

    let copiedURL: URL? = await withCheckedContinuation { continuation in
      _ = unsafeProvider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { tempURL, _ in
        guard let tempURL else {
          continuation.resume(returning: nil)
          return
        }
        let ext = tempURL.pathExtension.isEmpty ? "mov" : tempURL.pathExtension.lowercased()
        let destURL = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        do {
          try FileManager.default.copyItem(at: tempURL, to: destURL)
          continuation.resume(returning: destURL)
        } catch {
          continuation.resume(returning: nil)
        }
      }
    }
    if let copiedURL { return copiedURL }

    let destURL = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")
    return await withCheckedContinuation { continuation in
      _ = unsafeProvider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, _ in
        guard let data, !data.isEmpty else {
          continuation.resume(returning: nil)
          return
        }
        do {
          try data.write(to: destURL, options: .atomic)
          continuation.resume(returning: destURL)
        } catch {
          continuation.resume(returning: nil)
        }
      }
    }
  }

  nonisolated private static func loadFormattedDuration(for asset: AVURLAsset) async -> String? {
    guard let duration = try? await asset.load(.duration) else {
      return nil
    }
    let totalSeconds = duration.seconds
    guard totalSeconds.isFinite, totalSeconds > 0 else {
      return nil
    }
    let rounded = Int(totalSeconds.rounded())
    let minutes = rounded / 60
    let seconds = rounded % 60
    return String(format: "%d:%02d", minutes, seconds)
  }
}
