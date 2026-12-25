import CoreGraphics
import Foundation
import ImageIO
import simd

enum ImageDecoder {
  /// Enough to fill the canvas and zoom in a little, without holding a
  /// 48 megapixel picture in memory.
  static let maximumPixelSize = 2560

  /// The size a picture has once its camera orientation is applied.
  static func orientedSize(of data: Data) -> SIMD2<Double>? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
      let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
      width > 0, height > 0
    else { return nil }
    let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
    return (5...8).contains(orientation) ? [height, width] : [width, height]
  }

  static func decode(_ data: Data, maximumPixelSize: Int = maximumPixelSize) -> Bitmap? {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { return nil }
    return Bitmap(width: image.width, height: image.height) { context in
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
  }

  /// The average colors of the top and bottom quarters.
  static func edgeColors(of data: Data) -> (top: StoryColor, bottom: StoryColor)? {
    guard let bitmap = decode(data, maximumPixelSize: 32) else { return nil }
    let rows = max(1, bitmap.height / 4)
    guard let top = bitmap.averageColor(rows: 0..<rows),
      let bottom = bitmap.averageColor(rows: (bitmap.height - rows)..<bitmap.height)
    else { return nil }
    return (top, bottom)
  }
}
