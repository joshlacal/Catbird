import CoreGraphics
import Foundation

/// Premultiplied sRGB pixels in the byte order that Metal's BGRA textures use.
struct Bitmap {
  static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
  static let bitmapInfo =
    CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

  let width: Int
  let height: Int
  private let context: CGContext

  /// Returns nil when the size is empty or the memory isn't there.
  init?(width: Int, height: Int, draw: (CGContext) -> Void) {
    guard width > 0, height > 0,
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: Self.colorSpace, bitmapInfo: Self.bitmapInfo)
    else { return nil }
    self.width = width
    self.height = height
    self.context = context
    context.interpolationQuality = .high
    draw(context)
  }

  var bytesPerRow: Int { width * 4 }

  /// The first row is the top of the picture.
  func withPixels<Result>(_ body: (UnsafeRawPointer) throws -> Result) rethrows -> Result? {
    try withExtendedLifetime(context) {
      guard let data = context.data else { return nil }
      return try body(UnsafeRawPointer(data))
    }
  }

  func averageColor(rows: Range<Int>) -> StoryColor? {
    withPixels { pixels in
      var sum = SIMD4<Float>.zero
      for index in (rows.lowerBound * width)..<(rows.upperBound * width) {
        let pixel = pixels.loadUnaligned(fromByteOffset: index * 4, as: SIMD4<UInt8>.self)
        sum += SIMD4<Float>(Float(pixel.z), Float(pixel.y), Float(pixel.x), Float(pixel.w))
      }
      // Fully clear rows have no color of their own.
      guard sum.w > 0 else { return .black }
      return StoryColor(red: sum.x / sum.w, green: sum.y / sum.w, blue: sum.z / sum.w)
    }
  }
}
