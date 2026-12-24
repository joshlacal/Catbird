import CoreGraphics
import Foundation
import ImageIO
import Metal
import Testing
import UniformTypeIdentifiers

@testable import CatbirdStoryCanvas

extension Trait where Self == ConditionTrait {
  static var needsMetal: Self {
    .enabled(if: MTLCreateSystemDefaultDevice() != nil, "This machine has no Metal device")
  }
}

struct Pixel: Equatable, CustomStringConvertible {
  let red: Int
  let green: Int
  let blue: Int

  var description: String { "(\(red), \(green), \(blue))" }

  func isNear(_ other: Pixel, within tolerance: Int = 4) -> Bool {
    abs(red - other.red) <= tolerance && abs(green - other.green) <= tolerance
      && abs(blue - other.blue) <= tolerance
  }

  static let white = Pixel(red: 255, green: 255, blue: 255)
  static let black = Pixel(red: 0, green: 0, blue: 0)
  static let red = Pixel(red: 255, green: 0, blue: 0)
  static let green = Pixel(red: 0, green: 255, blue: 0)
  static let blue = Pixel(red: 0, green: 0, blue: 255)
}

/// Pixels of a rendered or decoded picture, addressed from the top left.
struct Pixels {
  let width: Int
  let height: Int
  private let bytes: [UInt8]

  init(_ image: CGImage) throws {
    width = image.width
    height = image.height
    let bitmap = try #require(
      Bitmap(width: image.width, height: image.height) { context in
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      })
    let count = bitmap.bytesPerRow * bitmap.height
    bytes = try #require(
      bitmap.withPixels { Array(UnsafeRawBufferPointer(start: $0, count: count)) })
  }

  init(jpeg: Data) throws {
    let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
    try self.init(try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)))
  }

  subscript(_ column: Int, _ row: Int) -> Pixel {
    let start = (row * width + column) * 4
    return Pixel(red: Int(bytes[start + 2]), green: Int(bytes[start + 1]), blue: Int(bytes[start]))
  }

  func count(where matches: (Pixel) -> Bool) -> Int {
    var total = 0
    for row in 0..<height {
      for column in 0..<width where matches(self[column, row]) { total += 1 }
    }
    return total
  }
}

enum Fixture {
  /// A picture whose top half is red and bottom half is blue.
  static func photo(
    width: Int = 400, height: Int = 300, orientation: Int = 1, metadata: [CFString: Any] = [:]
  ) throws -> Data {
    let context = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: Bitmap.colorSpace, bitmapInfo: Bitmap.bitmapInfo))
    context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: height / 2, width: width, height: height - height / 2))
    let data = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
    var properties = metadata
    properties[kCGImagePropertyOrientation] = orientation
    properties[kCGImageDestinationLossyCompressionQuality] = 1
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), properties as CFDictionary)
    try #require(CGImageDestinationFinalize(destination))
    return data as Data
  }

  static func stroke(
    from start: SIMD2<Double>, to end: SIMD2<Double>, brush: Brush, steps: Int = 40
  ) throws -> BrushStroke {
    try stroke(through: [start, end], brush: brush, steps: steps)
  }

  /// Sends events along each side, the way a finger does.
  static func stroke(through corners: [SIMD2<Double>], brush: Brush, steps: Int = 40) throws -> BrushStroke {
    var samples = [BrushSample(corners[0], time: 0, pressure: 1)]
    for (start, end) in zip(corners, corners.dropFirst()) {
      let time = samples[samples.count - 1].time
      samples += (1...steps).map { step in
        let part = Double(step) / Double(steps)
        return BrushSample(start + (end - start) * part, time: time + part, pressure: 1)
      }
    }
    return try BrushStroke(samples, brush: brush)
  }

  /// A picture whose size can be read although its pixels are missing.
  static func brokenPhoto() throws -> StoryPhoto {
    let context = try #require(
      CGContext(
        data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
        space: Bitmap.colorSpace, bitmapInfo: Bitmap.bitmapInfo))
    let data = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    try #require(CGImageDestinationFinalize(destination))
    let whole = data as Data
    let broken = (20..<whole.count).lazy.compactMap { length -> StoryPhoto? in
      let part = Data(whole.prefix(length))
      guard let photo = StoryPhoto(data: part), ImageDecoder.decode(part) == nil else { return nil }
      return photo
    }
    return try #require(broken.first)
  }
}
