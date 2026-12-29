import CoreGraphics
import Foundation
import ImageIO
import OSLog
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Decodes and encodes composer photos with ImageIO, away from the main actor.
///
/// Each photo is decoded once, straight to the size it is used at, instead of decoding the
/// full 12–48 MP bitmap. Uploads are encoded once without metadata and re-encoded only while
/// searching for the highest quality that fits the blob limit.
enum ComposerImagePreparation {
  struct PreparedUpload: Sendable {
    let data: Data
    /// Pixel size of the encoded image, with EXIF orientation already applied.
    let pixelSize: CGSize
  }

  /// A small decoded rendition for composer thumbnails.
  struct Preview: @unchecked Sendable {
    // CGImage is immutable, so sharing it across tasks is safe.
    let cgImage: CGImage
    /// Pixel size of the original image, with EXIF orientation applied.
    let sourcePixelSize: CGSize

    var image: Image {
      #if os(iOS)
      Image(uiImage: UIImage(cgImage: cgImage))
      #elseif os(macOS)
      Image(nsImage: NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)))
      #endif
    }
  }

  /// A cropped or edited photo: full-size JPEG bytes plus their thumbnail.
  struct EditedImage: Sendable {
    let data: Data
    let preview: Preview
  }

  enum PreparationError: LocalizedError {
    case unreadableImage
    case encodingFailed

    var errorDescription: String? {
      switch self {
      case .unreadableImage:
        return String(localized: "This photo couldn’t be read.", comment: "Error when a selected photo cannot be decoded")
      case .encodingFailed:
        return String(localized: "This photo couldn’t be prepared for upload.", comment: "Error when encoding a photo for upload fails")
      }
    }
  }

  /// The official client uploads at most 2000 px on the long side.
  static let uploadMaxPixelSize = 2000
  /// Stays under the 1,000,000-byte blob limit of `app.bsky.embed.images`.
  static let uploadMaxBytes = BlueskyBlobLimits.maxImageBytes
  /// Thumbnails fill 100 pt squares and the alt-text editor draws the photo up to 220 pt tall.
  static let previewMaxPixelSize = 720

  /// Crops and edits keep full resolution; uploads downsample them later.
  static let editedImageQuality: CGFloat = 0.9

  private static let minimumDownscalePixelSize = 512
  private static let logger = Logger(subsystem: "blue.catbird", category: "ComposerImagePreparation")

  // MARK: - Upload

  /// Prepares an upload on a background thread; the caller's actor is free while it runs.
  static func prepareForUpload(
    _ data: Data,
    maxPixelSize: Int = uploadMaxPixelSize,
    maxBytes: Int = uploadMaxBytes
  ) async throws -> PreparedUpload {
    try await Task.detached(priority: .userInitiated) {
      try prepareForUploadSynchronously(data, maxPixelSize: maxPixelSize, maxBytes: maxBytes)
    }.value
  }

  /// Downsamples to `maxPixelSize`, strips all metadata, and picks the highest JPEG quality
  /// that fits `maxBytes`. Images that do not fit even at the lowest quality are downscaled.
  static func prepareForUploadSynchronously(
    _ data: Data,
    maxPixelSize: Int = uploadMaxPixelSize,
    maxBytes: Int = uploadMaxBytes
  ) throws -> PreparedUpload {
    // One interval per photo, in the shared "Intervals" category next to ComposerSubmit.
    let interval = PerformanceSignposts.beginInterval("ComposerImageProcess")
    defer { PerformanceSignposts.endInterval("ComposerImageProcess", interval) }

    guard let source = ImageIOPipeline.makeImageSource(from: data) else {
      throw PreparationError.unreadableImage
    }
    let config = ImageIOPipeline.ByteBoundedJPEGConfiguration(
      maxBytes: maxBytes,
      minimumDownscaleSide: CGFloat(minimumDownscalePixelSize)
    )
    do {
      let encoded = try ImageIOPipeline.encodeJPEGWithinLimit(
        from: source,
        maxPixelSize: maxPixelSize,
        configuration: config
      )
      logger.debug(
        "Prepared \(Int(encoded.pixelSize.width))x\(Int(encoded.pixelSize.height)) upload: \(encoded.data.count) bytes"
      )
      return PreparedUpload(data: encoded.data, pixelSize: encoded.pixelSize)
    } catch let error as ImageIOPipeline.EncodeError {
      switch error {
      case .unreadableImage:
        throw PreparationError.unreadableImage
      case .encodingFailed:
        throw PreparationError.encodingFailed
      }
    }
  }

  // MARK: - Preview

  /// Decodes a thumbnail rendition on a background thread.
  static func makePreview(
    from data: Data, maxPixelSize: Int = previewMaxPixelSize
  ) async -> Preview? {
    await Task.detached(priority: .userInitiated) {
      makePreviewSynchronously(from: data, maxPixelSize: maxPixelSize)
    }.value
  }

  /// Decodes only a thumbnail rendition; the source's pixel size comes from its header.
  static func makePreviewSynchronously(
    from data: Data, maxPixelSize: Int = previewMaxPixelSize
  ) -> Preview? {
    guard
      let source = ImageIOPipeline.makeImageSource(from: data),
      let image = ImageIOPipeline.downsample(source, maxPixelSize: maxPixelSize)
    else {
      return nil
    }
    let sourceSize =
      ImageIOPipeline.orientedPixelSize(of: source)
      ?? CGSize(width: image.width, height: image.height)
    return Preview(cgImage: image, sourcePixelSize: sourceSize)
  }

  // MARK: - Crop and Edit

  /// Crops the upright photo to its centred square on a background thread.
  static func squareCropped(_ data: Data) async -> EditedImage? {
    await Task.detached(priority: .userInitiated) {
      squareCroppedSynchronously(data)
    }.value
  }

  /// Decodes at full size with EXIF orientation applied before cropping, so portrait camera
  /// photos (stored landscape) crop around their visible centre.
  static func squareCroppedSynchronously(_ data: Data) -> EditedImage? {
    guard
      let source = ImageIOPipeline.makeImageSource(from: data),
      let size = ImageIOPipeline.orientedPixelSize(of: source),
      let upright = ImageIOPipeline.downsample(
        source,
        maxPixelSize: Int(max(size.width, size.height))
      )
    else {
      return nil
    }
    let side = min(upright.width, upright.height)
    let square = CGRect(
      x: (upright.width - side) / 2,
      y: (upright.height - side) / 2,
      width: side,
      height: side
    )
    let type = CGImageSourceGetType(source).flatMap { UTType($0 as String) }
    let opaque: CGImage?
    if type?.conforms(to: .heic) == true || type?.conforms(to: .heif) == true {
      // Cropping an ImageIO-backed HEIF CGImage can expose a broken subimage provider
      // on iOS. Draw the upright source into a crop-sized bitmap instead; no full-size
      // intermediate copy is needed, even for opaque camera photos.
      opaque = ImageIOPipeline.compositeOntoWhite(upright, croppingTo: square)
    } else {
      opaque = upright.cropping(to: square).flatMap {
        ImageIOPipeline.opaqueImageForJPEG($0, source: source)
      }
    }
    guard
      let opaque,
      let jpeg = ImageIOPipeline.encodeJPEG(opaque, quality: editedImageQuality)
    else {
      return nil
    }
    return editedImage(from: jpeg)
  }

  #if os(iOS)
  /// Encodes a photo returned by the editor on a background thread.
  static func prepareEditedImage(_ image: UIImage) async -> EditedImage? {
    await Task.detached(priority: .userInitiated) {
      image.jpegData(compressionQuality: editedImageQuality).flatMap(editedImage(from:))
    }.value
  }
  #elseif os(macOS)
  /// Encodes a photo returned by the editor on a background thread.
  static func prepareEditedImage(_ image: NSImage) async -> EditedImage? {
    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    return await Task.detached(priority: .userInitiated) {
        ImageIOPipeline.opaqueImageForJPEG(cgImage)
          .flatMap { ImageIOPipeline.encodeJPEG($0, quality: editedImageQuality) }
        .flatMap(editedImage(from:))
    }.value
  }
  #endif

  private static func editedImage(from jpeg: Data) -> EditedImage? {
    makePreviewSynchronously(from: jpeg).map { EditedImage(data: jpeg, preview: $0) }
  }
}

extension PostComposerViewModel.MediaItem {
  /// Shows a downsampled thumbnail while keeping the original bytes for upload and editing.
  mutating func applyPreview(_ preview: ComposerImagePreparation.Preview) {
    image = preview.image
    aspectRatio = preview.sourcePixelSize
  }
}
