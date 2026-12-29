import CoreGraphics
import Foundation
import ImageIO

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

/// Shared profile image preparation for avatars and banners.
///
/// Center-crops images to the target aspect ratio, scales down to at most the target pixel
/// dimensions, composites transparent pixels onto an opaque white background, and encodes
/// JPEG bytes under Bluesky's 1,000,000-byte blob limit.
enum ProfileImagePreparation {
  enum PreparationError: LocalizedError, Equatable, Sendable {
    case unreadableImage
    case encodingFailed

    var errorDescription: String? {
      switch self {
      case .unreadableImage:
        return String(
          localized: "Couldn’t use that photo. Try choosing a different image.",
          comment: "Error when a selected profile photo cannot be decoded."
        )
      case .encodingFailed:
        return String(
          localized: "Couldn’t prepare that photo for upload. Try choosing a different image.",
          comment: "Error when a selected profile photo cannot be encoded within the size limit."
        )
      }
    }
  }

  /// Bluesky rejects profile image blobs over 1,000,000 bytes; stay safely below that.
  static let maxImageBytes = BlueskyBlobLimits.maxImageBytes
  static let avatarPixelSize = CGSize(width: 1000, height: 1000)
  static let bannerPixelSize = CGSize(width: 3000, height: 1000)
  static let jpegMIMEType = "image/jpeg"

  private static let minimumDownscaleSide: CGFloat = 64

  // MARK: - Raw Data Preparation

  /// Decodes raw image bytes off the main actor, center-crops to a square at most
  /// `avatarPixelSize`, and JPEG-encodes them under `maxBytes`.
  static func prepareAvatarData(from data: Data, maxBytes: Int = maxImageBytes) async throws -> Data {
    try await Task.detached(priority: .userInitiated) {
      try prepareImageData(from: data, targetSize: avatarPixelSize, maxBytes: maxBytes)
    }.value
  }

  /// Synchronously decodes raw image bytes with EXIF orientation applied, center-crops to
  /// `targetSize`, composites onto an opaque white background, and JPEG-encodes under `maxBytes`.
  static func prepareImageData(
    from data: Data, targetSize: CGSize = avatarPixelSize, maxBytes: Int = maxImageBytes
  ) throws -> Data {
    guard targetSize.width > 0, targetSize.height > 0, maxBytes > 0 else {
      throw PreparationError.encodingFailed
    }
    guard
      let source = ImageIOPipeline.makeImageSource(from: data),
      let orientedSize = ImageIOPipeline.orientedPixelSize(of: source)
    else {
      throw PreparationError.unreadableImage
    }

    let initialOutputSize = croppedOutputSize(for: orientedSize, targetSize: targetSize)
    let thumbnailLimit = requiredThumbnailMaxPixelSize(
      for: orientedSize, targetSize: targetSize, outputSize: initialOutputSize
    )
    guard let decoded = ImageIOPipeline.downsample(source, maxPixelSize: thumbnailLimit) else {
      throw PreparationError.unreadableImage
    }

    return try encodeCroppedImage(
      decoded,
      source: source,
      initialOutputSize: initialOutputSize,
      aspect: targetSize.width / targetSize.height,
      maxBytes: maxBytes
    )
  }

  // MARK: - PlatformImage Preparation

  /// Center-crops `image` to the aspect ratio of `targetSize`, scales it down to at most
  /// `targetSize` pixels, and JPEG-encodes it under `maxBytes`.
  static func preparedImageData(
    _ image: PlatformImage, targetSize: CGSize, maxBytes: Int = maxImageBytes
  ) -> Data? {
    let sourceSize = image.imageSize
    guard sourceSize.width > 0, sourceSize.height > 0,
      targetSize.width > 0, targetSize.height > 0, maxBytes > 0
    else { return nil }

    let aspect = targetSize.width / targetSize.height
    var currentSize = croppedOutputSize(for: sourceSize, targetSize: targetSize)

    while true {
      let drawRect = centeredDrawRect(sourceSize: sourceSize, canvasSize: currentSize)
      guard let rendered = renderImage(image, in: drawRect, canvasSize: currentSize) else { return nil }
      let result = ImageIOPipeline.encodeWithinLimit(maxBytes: maxBytes) { quality in
        rendered.jpegData(compressionQuality: quality)
      }
      if let encoded = result.data { return encoded }
      guard let smallestBytes = result.smallestBytes,
        let nextSize = ImageIOPipeline.nextDownscaleSize(
          currentSize: currentSize,
          aspect: aspect,
          smallestBytes: smallestBytes,
          maxBytes: maxBytes,
          minimumDownscaleSide: minimumDownscaleSide
        )
      else { return nil }
      currentSize = nextSize
    }
  }

  static func renderImage(_ image: PlatformImage, in drawRect: CGRect, canvasSize: CGSize) -> PlatformImage? {
    #if os(iOS)
      // Render at 1x on an opaque white background so output pixels match `canvasSize`.
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      format.opaque = true
      return UIGraphicsImageRenderer(size: canvasSize, format: format).image { context in
        context.cgContext.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.cgContext.fill(CGRect(origin: .zero, size: canvasSize))
        image.draw(in: drawRect)
      }
    #else
      return CrossPlatformImageRenderer(size: canvasSize).image { context in
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: canvasSize))
        image.draw(in: drawRect)
      }
    #endif
  }
}

// MARK: - Geometry & Encoding

extension ProfileImagePreparation {
  private static func croppedOutputSize(for sourceSize: CGSize, targetSize: CGSize) -> CGSize {
    let aspect = targetSize.width / targetSize.height
    let cropWidth = min(sourceSize.width, sourceSize.height * aspect)
    let outputWidth = max(1, min(targetSize.width, cropWidth).rounded())
    let outputHeight = max(1, (outputWidth / aspect).rounded())
    return CGSize(width: outputWidth, height: outputHeight)
  }

  private static func centeredDrawRect(sourceSize: CGSize, canvasSize: CGSize) -> CGRect {
    let aspect = canvasSize.width / canvasSize.height
    let cropWidth = min(sourceSize.width, sourceSize.height * aspect)
    let cropHeight = cropWidth / aspect
    let drawScale = canvasSize.width / cropWidth
    return CGRect(
      x: -((sourceSize.width - cropWidth) / 2) * drawScale,
      y: -((sourceSize.height - cropHeight) / 2) * drawScale,
      width: sourceSize.width * drawScale,
      height: sourceSize.height * drawScale
    )
  }

  private static func requiredThumbnailMaxPixelSize(
    for orientedSize: CGSize,
    targetSize: CGSize,
    outputSize: CGSize
  ) -> Int {
    let aspect = targetSize.width / targetSize.height
    let cropWidth = min(orientedSize.width, orientedSize.height * aspect)
    let drawScale = min(1, outputSize.width / cropWidth)
    let longSide = max(orientedSize.width, orientedSize.height)
    let desired = Int((longSide * drawScale).rounded(.up)) + 2
    return min(Int(longSide.rounded(.up)), max(1, desired))
  }

  private static func encodeCroppedImage(
    _ image: CGImage,
    source: CGImageSource,
    initialOutputSize: CGSize,
    aspect: CGFloat,
    maxBytes: Int
  ) throws -> Data {
    let sourceSize = CGSize(width: image.width, height: image.height)
    var currentSize = initialOutputSize
    while true {
      let targetWidth = max(1, Int(currentSize.width.rounded()))
      let targetHeight = max(1, Int(currentSize.height.rounded()))
      let rendered: CGImage?
      if targetWidth == image.width, targetHeight == image.height {
        rendered = ImageIOPipeline.opaqueImageForJPEG(image, source: source)
      } else {
        let canvasSize = CGSize(width: targetWidth, height: targetHeight)
        let drawRect = centeredDrawRect(sourceSize: sourceSize, canvasSize: canvasSize)
        rendered = ImageIOPipeline.renderOntoOpaqueWhite(
          image,
          canvasSize: canvasSize,
          drawRect: drawRect,
          interpolationQuality: .high
        )
      }
      guard let rendered else {
        throw PreparationError.encodingFailed
      }
      let result = ImageIOPipeline.encodeWithinLimit(maxBytes: maxBytes) { quality in
        ImageIOPipeline.encodeJPEG(rendered, quality: quality)
      }
      if let encoded = result.data {
        return encoded
      }
      guard
        let smallestBytes = result.smallestBytes,
        let nextSize = ImageIOPipeline.nextDownscaleSize(
          currentSize: currentSize,
          aspect: aspect,
          smallestBytes: smallestBytes,
          maxBytes: maxBytes,
          minimumDownscaleSide: minimumDownscaleSide
        )
      else {
        throw PreparationError.encodingFailed
      }
      currentSize = nextSize
    }
  }
}

struct OnboardingAvatarUploadFailure: Equatable, Sendable {
  let message: String
  let canRetry: Bool

  init(error: Error) {
    if let preparationError = error as? ProfileImagePreparation.PreparationError {
      self.message =
        preparationError.errorDescription
        ?? String(
          localized: "Couldn’t use that photo. Try choosing a different image.",
          comment: "Inline error shown when a selected profile photo cannot be prepared during onboarding."
        )
      self.canRetry = false
    } else {
      self.message = String(
        localized: "Couldn’t save your profile photo. Check your connection and try again.",
        comment: "Inline error shown when uploading a profile photo during onboarding fails."
      )
      self.canRetry = true
    }
  }
}
