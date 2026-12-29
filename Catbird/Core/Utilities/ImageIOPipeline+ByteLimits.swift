import CoreGraphics
import Foundation
import ImageIO

extension ImageIOPipeline {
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
      return binarySearch(
        maxBytes: maxBytes, initial: initial, minimum: minimum, steps: steps, encode: encode
      )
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

  private static func binarySearch(
    maxBytes: Int,
    initial: CGFloat,
    minimum: CGFloat,
    steps: Int,
    encode: (CGFloat) -> Data?
  ) -> QualitySearchResult {
    guard let first = encode(initial) else {
      return QualitySearchResult(data: nil, smallestBytes: nil)
    }
    if first.count <= maxBytes {
      return QualitySearchResult(data: first, smallestBytes: first.count)
    }

    var low = minimum
    var high = initial
    var best: Data?
    for _ in 0..<max(0, steps) {
      let quality = (low + high) / 2
      guard let encoded = encode(quality) else {
        return QualitySearchResult(data: nil, smallestBytes: nil)
      }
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
    if lowest.count <= maxBytes {
      return QualitySearchResult(data: lowest, smallestBytes: lowest.count)
    }
    return QualitySearchResult(data: nil, smallestBytes: lowest.count)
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
