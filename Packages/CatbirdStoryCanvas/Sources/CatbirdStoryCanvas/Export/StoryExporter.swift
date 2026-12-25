import CoreGraphics
import Foundation
import ImageIO
@preconcurrency import Metal
import UniformTypeIdentifiers
import simd

/// The finished picture. It lives in memory and never touches the disk here,
/// because the caller encrypts it before it goes anywhere.
public struct StoryImage: Equatable, Sendable {
  public let jpeg: Data
  public let pixelSize: SIMD2<Int>
}

extension StoryRenderer {
  private static let qualities = [0.86, 0.76, 0.66, 0.56, 0.46]

  /// Draws the story at full size and encodes it. The result carries nothing
  /// from the photos' own metadata, such as where they were taken.
  ///
  /// This blocks until the picture is done, so call it off the main thread.
  /// - Parameter maximumBytes: Lowers the quality in steps until the picture
  ///   fits, and throws when even the lowest one is too large.
  public func export(_ document: StoryDocument, maximumBytes: Int? = nil) throws -> StoryImage {
    let width = Int(StoryDocument.canvasSize.x)
    let height = Int(StoryDocument.canvasSize.y)
    let image = try cgImage(document, width: width, height: height)
    for quality in Self.qualities {
      let data = try Self.jpeg(image, quality: quality)
      if data.count <= maximumBytes ?? .max { return StoryImage(jpeg: data, pixelSize: [width, height]) }
    }
    throw StoryCanvasError.encodingFailed
  }

  func cgImage(_ document: StoryDocument, width: Int, height: Int) throws -> CGImage {
    let scale = Self.scale(fitting: [Double(width), Double(height)])
    let frame = try frame(document, pixelsPerUnit: scale)
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: MetalPipelines.pixelFormat, width: width, height: height, mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = .shared
    guard let target = pipelines.device.makeTexture(descriptor: descriptor),
      let commands = pipelines.queue.makeCommandBuffer(), encode(frame, into: target, commands: commands)
    else { throw StoryCanvasError.renderingFailed }
    commands.commit()
    commands.waitUntilCompleted()
    guard commands.status == .completed else { throw StoryCanvasError.renderingFailed }

    let bytesPerRow = width * 4
    var pixels = Data(count: bytesPerRow * height)
    pixels.withUnsafeMutableBytes { buffer in
      guard let base = buffer.baseAddress else { return }
      target.getBytes(
        base, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
    }
    // A story has no transparency, and JPEG couldn't hold it.
    let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
    guard let provider = CGDataProvider(data: pixels as CFData),
      let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
        space: Bitmap.colorSpace, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
        decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { throw StoryCanvasError.renderingFailed }
    return image
  }

  private static func jpeg(_ image: CGImage, quality: Double) throws -> Data {
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw StoryCanvasError.encodingFailed }
    let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
    CGImageDestinationAddImage(destination, image, options)
    guard CGImageDestinationFinalize(destination) else { throw StoryCanvasError.encodingFailed }
    return data as Data
  }
}
