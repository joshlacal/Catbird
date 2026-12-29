import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Shared blob upload byte ceilings for Bluesky / AT Protocol media endpoints.
enum BlueskyBlobLimits: Sendable {
  /// Stays safely under Bluesky's 1,000,000-byte image blob limit across profile and post uploads.
  static let maxImageBytes = 976_560
}

/// Shared, concurrency-safe ImageIO decoding, compositing, and metadata-stripping encoding primitives.
///
/// Centralizes non-caching `CGImageSource` creation, HEIF primary-image index resolution,
/// EXIF-oriented dimension inspection and thumbnail downsampling, opaque white-background
/// compositing with an opaque-HEIC fast path, bare-`CGImage` encoding via `CGImageDestination`,
/// and byte-bounded JPEG quality/downscale convergence.
enum ImageIOPipeline: Sendable {
  /// Quality search policy used when fitting an encoded JPEG within a byte budget.
  enum JPEGQualityStrategy: Sendable, Equatable {
    /// Binary search between `initial` and `minimum` quality bounds in `steps` iterations.
    case binarySearch(initial: CGFloat = 0.85, minimum: CGFloat = 0.3, steps: Int = 4)
    /// Evaluates an explicit ordered list of qualities from highest to lowest.
    case discrete([CGFloat])
  }

  /// Configuration for byte-bounded JPEG encoding and area-based downscaling.
  struct ByteBoundedJPEGConfiguration: Sendable, Equatable {
    var maxBytes: Int
    var qualityStrategy: JPEGQualityStrategy
    var minimumDownscaleSide: CGFloat
    var maxScaleStep: Double?

    init(
      maxBytes: Int = BlueskyBlobLimits.maxImageBytes,
      qualityStrategy: JPEGQualityStrategy = .binarySearch(),
      minimumDownscaleSide: CGFloat = 512,
      maxScaleStep: Double? = nil
    ) {
      self.maxBytes = maxBytes
      self.qualityStrategy = qualityStrategy
      self.minimumDownscaleSide = minimumDownscaleSide
      self.maxScaleStep = maxScaleStep
    }
  }

  /// Result of a single quality-search pass at a fixed pixel resolution.
  struct QualitySearchResult: Sendable, Equatable {
    /// Encoded bytes when a quality within `maxBytes` was found, or `nil` if even the lowest
    /// quality exceeded the budget (or encoding failed).
    let data: Data?
    /// Smallest byte count observed during the pass, used to estimate area-based downscaling.
    let smallestBytes: Int?
  }

  /// Result of a complete byte-bounded JPEG encode from a `CGImageSource`.
  struct EncodedJPEG: Sendable, Equatable {
    let data: Data
    /// Pixel size of the encoded image, with EXIF orientation already applied.
    let pixelSize: CGSize
  }

  /// Failure modes for `encodeJPEGWithinLimit(from:maxPixelSize:configuration:)`.
  enum EncodeError: Error, Equatable, Sendable {
    case unreadableImage
    case encodingFailed
  }

  // MARK: - Source Creation & Inspection

  /// Creates a non-caching `CGImageSource` from raw image bytes if it contains at least one image.
  static func makeImageSource(from data: Data) -> CGImageSource? {
    guard !data.isEmpty else { return nil }
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard
      let source = CGImageSourceCreateWithData(data as CFData, options),
      CGImageSourceGetCount(source) > 0
    else {
      return nil
    }
    return source
  }

  /// Creates a non-caching `CGImageSource` from a file URL if it contains at least one image.
  static func makeImageSource(from url: URL) -> CGImageSource? {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard
      let source = CGImageSourceCreateWithURL(url as CFURL, options),
      CGImageSourceGetCount(source) > 0
    else {
      return nil
    }
    return source
  }

  /// Resolves the designated primary image index for multi-image containers (such as HEIC/HEIF).
  ///
  /// Checks the container's `kCGImagePropertyPrimaryImage` property first because
  /// `CGImageSourceGetPrimaryImageIndex` can return 0 for plain HEIF (`public.heif`) containers
  /// whose `pitm` box designates a non-zero primary item.
  static func primaryImageIndex(in source: CGImageSource) -> Int {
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

  /// Copies the ImageIO properties dictionary for the primary image of `source`.
  static func primaryImageProperties(of source: CGImageSource) -> [CFString: Any]? {
    CGImageSourceCopyPropertiesAtIndex(
      source,
      primaryImageIndex(in: source),
      nil
    ) as? [CFString: Any]
  }

  /// Returns the upright pixel dimensions of the primary image of `source`, swapping width and
  /// height for EXIF orientations 5 through 8.
  static func orientedPixelSize(of source: CGImageSource) -> CGSize? {
    guard
      let properties = primaryImageProperties(of: source),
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

  // MARK: - Downsampling & Decoding

  /// Decodes the primary image of `source` with EXIF orientation applied.
  ///
  /// When `maxPixelSize` is provided (and positive), ImageIO decodes directly at most that pixel
  /// size on the longest side without enlarging smaller images. When `maxPixelSize` is `nil`,
  /// decodes at the primary image's full oriented resolution.
  static func downsample(
    _ source: CGImageSource,
    maxPixelSize: Int? = nil,
    shouldCacheImmediately: Bool = true
  ) -> CGImage? {
    var options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: shouldCacheImmediately
    ]
    if let maxPixelSize, maxPixelSize > 0 {
      options[kCGImageSourceThumbnailMaxPixelSize] = maxPixelSize
    } else if let orientedSize = orientedPixelSize(of: source) {
      let fullEdge = Int(max(orientedSize.width, orientedSize.height).rounded())
      if fullEdge > 0 {
        options[kCGImageSourceThumbnailMaxPixelSize] = fullEdge
      }
    }
    return CGImageSourceCreateThumbnailAtIndex(
      source,
      primaryImageIndex(in: source),
      options as CFDictionary
    )
  }

  /// Convenience wrapper that creates a non-caching source from `data` and downsamples its primary image.
  static func downsample(
    data: Data,
    maxPixelSize: Int? = nil,
    shouldCacheImmediately: Bool = true
  ) -> CGImage? {
    guard let source = makeImageSource(from: data) else { return nil }
    return downsample(
      source,
      maxPixelSize: maxPixelSize,
      shouldCacheImmediately: shouldCacheImmediately
    )
  }

  /// Convenience wrapper that creates a non-caching source from `url` and downsamples its primary image.
  static func downsample(
    url: URL,
    maxPixelSize: Int? = nil,
    shouldCacheImmediately: Bool = true
  ) -> CGImage? {
    guard let source = makeImageSource(from: url) else { return nil }
    return downsample(
      source,
      maxPixelSize: maxPixelSize,
      shouldCacheImmediately: shouldCacheImmediately
    )
  }

  /// Decodes the raw primary image at its resolved index without thumbnail resizing.
  static func decodePrimaryImage(
    from source: CGImageSource,
    shouldCacheImmediately: Bool = true
  ) -> CGImage? {
    let options: [CFString: Any] = [
      kCGImageSourceShouldCacheImmediately: shouldCacheImmediately
    ]
    return CGImageSourceCreateImageAtIndex(
      source,
      primaryImageIndex(in: source),
      options as CFDictionary
    )
  }

  // MARK: - Alpha Compositing

  /// Returns an opaque `CGImage` suitable for JPEG encoding, compositing transparent pixels onto
  /// a white background.
  ///
  /// When `source` is provided and its primary image properties omit `kCGImagePropertyHasAlpha`
  /// or set it to `false`, returns `image` unchanged to avoid copying opaque HEIC camera photos
  /// that ImageIO decodes with an unused alpha channel.
  static func opaqueImageForJPEG(_ image: CGImage, source: CGImageSource? = nil) -> CGImage? {
    if let source,
      let properties = primaryImageProperties(of: source)
    {
      let alpha = properties[kCGImagePropertyHasAlpha]
      if alpha == nil || (alpha as? Bool) == false {
        return image
      }
    }
    switch image.alphaInfo {
    case .none, .noneSkipFirst, .noneSkipLast:
      return image
    default:
      break
    }
    return compositeOntoWhite(image)
  }

  /// Composites `image` onto an opaque white RGB bitmap, optionally cropping to a top-left `crop`
  /// rectangle (matching `CGImage.cropping(to:)` coordinates).
  static func compositeOntoWhite(_ image: CGImage, croppingTo crop: CGRect? = nil) -> CGImage? {
    let cropRect = crop ?? CGRect(x: 0, y: 0, width: image.width, height: image.height)
    let width = max(1, Int(cropRect.width.rounded()))
    let height = max(1, Int(cropRect.height.rounded()))
    // `cropRect` is top-left based like CGImage.cropping(to:); CGContext's origin is bottom-left.
    let drawRect = CGRect(
      x: -cropRect.minX,
      y: cropRect.maxY - CGFloat(image.height),
      width: CGFloat(image.width),
      height: CGFloat(image.height)
    )
    return renderOntoOpaqueWhite(
      image,
      canvasSize: CGSize(width: width, height: height),
      drawRect: drawRect
    )
  }

  /// Draws `image` into `drawRect` on an opaque white RGB canvas of `canvasSize`, preserving the
  /// source RGB color space when supported and falling back to sRGB.
  static func renderOntoOpaqueWhite(
    _ image: CGImage,
    canvasSize: CGSize,
    drawRect: CGRect,
    interpolationQuality: CGInterpolationQuality = .default
  ) -> CGImage? {
    let width = max(1, Int(canvasSize.width.rounded()))
    let height = max(1, Int(canvasSize.height.rounded()))
    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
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
      context.interpolationQuality = interpolationQuality
      context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
      context.fill(bounds)
      context.draw(image, in: drawRect)
      return context.makeImage()
    }
    return nil
  }

  // MARK: - Bare-CGImage Encoding (Metadata Stripping)

  /// Encodes a bare `CGImage` via `CGImageDestination`, writing zero EXIF, GPS, TIFF, or IPTC
  /// properties.
  static func encode(
    _ image: CGImage,
    as type: UTType,
    quality: CGFloat? = nil
  ) -> Data? {
    let output = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        output as CFMutableData,
        type.identifier as CFString,
        1,
        nil
      )
    else {
      return nil
    }
    var properties: [CFString: Any] = [:]
    if let quality {
      properties[kCGImageDestinationLossyCompressionQuality] = quality
    }
    CGImageDestinationAddImage(
      destination,
      image,
      properties.isEmpty ? nil : properties as CFDictionary
    )
    guard CGImageDestinationFinalize(destination) else {
      return nil
    }
    return output as Data
  }

  /// Encodes a bare `CGImage` as JPEG with zero EXIF, GPS, TIFF, or IPTC properties.
  static func encodeJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
    encode(image, as: .jpeg, quality: quality)
  }

  /// Encodes a bare `CGImage` as PNG with zero EXIF, GPS, TIFF, or IPTC properties.
  static func encodePNG(_ image: CGImage) -> Data? {
    encode(image, as: .png)
  }

  // MARK: - Byte-Bounded Quality Search & Downscale Convergence

  /// Searches for the highest JPEG quality that fits within `maxBytes` using `strategy`.
  static func encodeWithinLimit(
    maxBytes: Int,
    strategy: JPEGQualityStrategy = .binarySearch(),
    encode: (CGFloat) -> Data?
  ) -> QualitySearchResult {
    guard maxBytes > 0 else {
      return QualitySearchResult(data: nil, smallestBytes: nil)
    }

    switch strategy {
    case .binarySearch(let initial, let minimum, let steps):
      guard let first = encode(initial) else {
        return QualitySearchResult(data: nil, smallestBytes: nil)
      }
      if first.count <= maxBytes {
        return QualitySearchResult(data: first, smallestBytes: first.count)
      }

      var low = minimum
      var high = initial
      var best: Data?
      var smallest = first.count
      for _ in 0..<max(0, steps) {
        let quality = (low + high) / 2
        guard let encoded = encode(quality) else {
          return QualitySearchResult(data: nil, smallestBytes: nil)
        }
        smallest = min(smallest, encoded.count)
        if encoded.count <= maxBytes {
          best = encoded
          low = quality
        } else {
          high = quality
        }
      }
      if let best {
        return QualitySearchResult(data: best, smallestBytes: best.count)
      }

      guard let lowest = encode(minimum) else {
        return QualitySearchResult(data: nil, smallestBytes: nil)
      }
      smallest = min(smallest, lowest.count)
      if lowest.count <= maxBytes {
        return QualitySearchResult(data: lowest, smallestBytes: lowest.count)
      }
      return QualitySearchResult(data: nil, smallestBytes: lowest.count)

    case .discrete(let qualities):
      var smallest: Int?
      for quality in qualities {
        guard let encoded = encode(quality) else {
          return QualitySearchResult(data: nil, smallestBytes: nil)
        }
        if encoded.count <= maxBytes {
          return QualitySearchResult(data: encoded, smallestBytes: encoded.count)
        }
        smallest = smallest.map { min($0, encoded.count) } ?? encoded.count
      }
      return QualitySearchResult(data: nil, smallestBytes: smallest)
    }
  }

  /// Computes the area-based linear scale factor `sqrt(maxBytes / smallestBytes) * 0.9` when
  /// `smallestBytes > maxBytes`.
  static func areaDownscaleFactor(
    smallestBytes: Int,
    maxBytes: Int,
    maxScaleStep: Double? = nil
  ) -> Double? {
    guard smallestBytes > maxBytes, maxBytes > 0 else { return nil }
    let rawScale = (Double(maxBytes) / Double(smallestBytes)).squareRoot() * 0.9
    if let maxScaleStep {
      return min(rawScale, maxScaleStep)
    }
    return rawScale
  }

  /// Computes the next long-side pixel bound for area-based downscaling, or `nil` when further
  /// shrinking would drop below `minimumDownscaleSide` or fail to decrease `currentLongSide`.
  static func nextDownscaleLongSide(
    currentLongSide: Int,
    smallestBytes: Int,
    maxBytes: Int,
    minimumDownscaleSide: Int,
    maxScaleStep: Double? = nil
  ) -> Int? {
    guard
      let scale = areaDownscaleFactor(
        smallestBytes: smallestBytes,
        maxBytes: maxBytes,
        maxScaleStep: maxScaleStep
      )
    else {
      return nil
    }
    let nextLimit = Int(Double(currentLongSide) * scale)
    guard nextLimit >= minimumDownscaleSide, nextLimit < currentLongSide else {
      return nil
    }
    return nextLimit
  }

  /// Computes the next aspect-preserving `CGSize` for area-based downscaling, or `nil` when either
  /// dimension would drop below `minimumDownscaleSide` or fail to decrease `currentSize.width`.
  static func nextDownscaleSize(
    currentSize: CGSize,
    aspect: CGFloat,
    smallestBytes: Int,
    maxBytes: Int,
    minimumDownscaleSide: CGFloat,
    maxScaleStep: Double? = 0.85
  ) -> CGSize? {
    guard
      let scale = areaDownscaleFactor(
        smallestBytes: smallestBytes,
        maxBytes: maxBytes,
        maxScaleStep: maxScaleStep
      )
    else {
      return nil
    }
    let nextWidth = (currentSize.width * scale).rounded(.down)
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

  /// Downsamples `source` to at most `maxPixelSize`, ensures an opaque pixel buffer with the
  /// opaque-HEIC fast path, strips all metadata, and searches for the highest JPEG quality within
  /// `configuration.maxBytes`, downscaling by area when even the lowest quality exceeds the budget.
  static func encodeJPEGWithinLimit(
    from source: CGImageSource,
    maxPixelSize: Int,
    configuration: ByteBoundedJPEGConfiguration = ByteBoundedJPEGConfiguration()
  ) throws -> EncodedJPEG {
    guard maxPixelSize > 0, configuration.maxBytes > 0 else {
      throw EncodeError.encodingFailed
    }

    var pixelLimit = maxPixelSize
    let minSide = max(1, Int(configuration.minimumDownscaleSide.rounded(.down)))
    while true {
      guard let image = downsample(source, maxPixelSize: pixelLimit) else {
        throw EncodeError.unreadableImage
      }
      let pixelSize = CGSize(width: image.width, height: image.height)
      guard let opaque = opaqueImageForJPEG(image, source: source) else {
        throw EncodeError.encodingFailed
      }
      let result = encodeWithinLimit(
        maxBytes: configuration.maxBytes,
        strategy: configuration.qualityStrategy
      ) { quality in
        encodeJPEG(opaque, quality: quality)
      }
      if let data = result.data {
        return EncodedJPEG(data: data, pixelSize: pixelSize)
      }
      let currentLongSide = max(image.width, image.height)
      guard
        let smallestBytes = result.smallestBytes,
        let nextLimit = nextDownscaleLongSide(
          currentLongSide: currentLongSide,
          smallestBytes: smallestBytes,
          maxBytes: configuration.maxBytes,
          minimumDownscaleSide: minSide,
          maxScaleStep: configuration.maxScaleStep
        )
      else {
        throw EncodeError.encodingFailed
      }
      pixelLimit = nextLimit
    }
  }
}
