import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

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
  static let maxImageBytes = 976_000
  static let avatarPixelSize = CGSize(width: 1000, height: 1000)
  static let bannerPixelSize = CGSize(width: 3000, height: 1000)
  static let jpegMIMEType = "image/jpeg"

  private static let initialQuality: CGFloat = 0.85
  private static let qualityStep: CGFloat = 0.15
  private static let minimumQuality: CGFloat = 0.3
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
    guard let source = makeImageSource(data), let orientedSize = orientedPixelSize(of: source) else {
      throw PreparationError.unreadableImage
    }

    let initialOutputSize = croppedOutputSize(for: orientedSize, targetSize: targetSize)
    let thumbnailLimit = requiredThumbnailMaxPixelSize(
      for: orientedSize, targetSize: targetSize, outputSize: initialOutputSize
    )
    guard let decoded = downsample(source, maxPixelSize: thumbnailLimit) else {
      throw PreparationError.unreadableImage
    }

    return try encodeCroppedImage(
      decoded, initialOutputSize: initialOutputSize,
      aspect: targetSize.width / targetSize.height, maxBytes: maxBytes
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
      let (encoded, smallestSize) = encodeWithinLimit(maxBytes: maxBytes) { quality in
        rendered.jpegData(compressionQuality: quality)
      }
      if let encoded { return encoded }
      guard let smallestSize,
        let nextSize = downscaledSize(
          from: currentSize, aspect: aspect, smallestBytes: smallestSize, maxBytes: maxBytes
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

// MARK: - Geometry, Encoding & ImageIO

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

  private static func downscaledSize(
    from currentSize: CGSize,
    aspect: CGFloat,
    smallestBytes: Int,
    maxBytes: Int
  ) -> CGSize? {
    guard smallestBytes > maxBytes else { return nil }
    let byteScale = (Double(maxBytes) / Double(smallestBytes)).squareRoot() * 0.9
    let clampedScale = min(byteScale, 0.85)
    let nextWidth = (currentSize.width * clampedScale).rounded(.down)
    let nextHeight = (nextWidth / aspect).rounded(.down)
    guard
      nextWidth >= minimumDownscaleSide,
      nextHeight >= minimumDownscaleSide,
      nextWidth < currentSize.width
    else {
      return nil
    }
    return CGSize(width: nextWidth, height: nextHeight)
  }

  private static func encodeCroppedImage(
    _ image: CGImage,
    initialOutputSize: CGSize,
    aspect: CGFloat,
    maxBytes: Int
  ) throws -> Data {
    var currentSize = initialOutputSize
    while true {
      guard let rendered = renderCGImage(image, canvasSize: currentSize) else {
        throw PreparationError.encodingFailed
      }
      let (encoded, smallestSize) = encodeWithinLimit(maxBytes: maxBytes) { quality in
        encodeJPEG(rendered, quality: quality)
      }
      if let encoded {
        return encoded
      }
      guard
        let smallestSize,
        let nextSize = downscaledSize(
          from: currentSize,
          aspect: aspect,
          smallestBytes: smallestSize,
          maxBytes: maxBytes
        )
      else {
        throw PreparationError.encodingFailed
      }
      currentSize = nextSize
    }
  }

  private static func renderCGImage(_ image: CGImage, canvasSize: CGSize) -> CGImage? {
    let width = max(1, Int(canvasSize.width.rounded()))
    let height = max(1, Int(canvasSize.height.rounded()))
    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    let sourceSize = CGSize(width: image.width, height: image.height)
    let drawRect = centeredDrawRect(sourceSize: sourceSize, canvasSize: bounds.size)
    let sourceSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
    let colorSpaces = [sourceSpace, CGColorSpace(name: CGColorSpace.sRGB)].compactMap { $0 }

    for space in colorSpaces {
      guard
        let context = CGContext(
          data: nil,
          width: width,
          height: height,
          bitsPerComponent: 8,
          bytesPerRow: 0,
          space: space,
          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )
      else {
        continue
      }
      context.interpolationQuality = .high
      context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
      context.fill(bounds)
      context.draw(image, in: drawRect)
      return context.makeImage()
    }
    return nil
  }

  private static func encodeWithinLimit(
    maxBytes: Int,
    encode: (CGFloat) -> Data?
  ) -> (Data?, smallestSize: Int?) {
    var quality = initialQuality
    var smallestSize: Int?
    while quality > minimumQuality {
      guard let encoded = encode(quality) else { return (nil, nil) }
      if encoded.count <= maxBytes { return (encoded, encoded.count) }
      smallestSize = smallestSize.map { min($0, encoded.count) } ?? encoded.count
      quality -= qualityStep
    }

    guard let lowest = encode(minimumQuality) else { return (nil, nil) }
    if lowest.count <= maxBytes { return (lowest, lowest.count) }
    let bestSize = smallestSize.map { min($0, lowest.count) } ?? lowest.count
    return (nil, bestSize)
  }

  private static func encodeJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
    let output = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        output as CFMutableData,
        UTType.jpeg.identifier as CFString,
        1,
        nil
      )
    else {
      return nil
    }
    let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
    CGImageDestinationAddImage(destination, image, options)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return output as Data
  }

  private static func makeImageSource(_ data: Data) -> CGImageSource? {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard
      let source = CGImageSourceCreateWithData(data as CFData, options),
      CGImageSourceGetCount(source) > 0
    else {
      return nil
    }
    return source
  }

  private static func downsample(_ source: CGImageSource, maxPixelSize: Int) -> CGImage? {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
    ]
    return CGImageSourceCreateThumbnailAtIndex(
      source,
      primaryImageIndex(in: source),
      options as CFDictionary
    )
  }

  private static func orientedPixelSize(of source: CGImageSource) -> CGSize? {
    guard
      let properties = CGImageSourceCopyPropertiesAtIndex(
        source,
        primaryImageIndex(in: source),
        nil
      ) as? [CFString: Any],
      let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
      let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
      width > 0,
      height > 0
    else {
      return nil
    }

    let rawOrientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.uint32Value ?? 1
    switch CGImagePropertyOrientation(rawValue: rawOrientation) {
    case .left, .leftMirrored, .right, .rightMirrored:
      return CGSize(width: height, height: width)
    default:
      return CGSize(width: width, height: height)
    }
  }

  private static func primaryImageIndex(in source: CGImageSource) -> Int {
    let count = CGImageSourceGetCount(source)
    guard count > 1 else { return 0 }
    let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
    if let index = properties?[kCGImagePropertyPrimaryImage] as? Int,
      (0..<count).contains(index)
    {
      return index
    }
    let index = CGImageSourceGetPrimaryImageIndex(source)
    return (0..<count).contains(index) ? index : 0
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
