import CoreGraphics
import Foundation

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

/// Prepares profile avatar and banner images as cropped, resized JPEGs under Bluesky's size cap.
enum ProfileImagePreparer {
  /// Bluesky rejects profile image blobs over 1,000,000 bytes; stay safely below that.
  static let maxImageBytes = 976_000
  static let avatarPixelSize = CGSize(width: 1000, height: 1000)
  static let bannerPixelSize = CGSize(width: 3000, height: 1000)
  static let bannerAspectRatio = bannerPixelSize.width / bannerPixelSize.height

  private static let compressionQualities: [CGFloat] = [0.85, 0.70, 0.55, 0.40, 0.30]
  private static let downscaleFactor: CGFloat = 0.75
  private static let minimumOutputWidth: CGFloat = 160

  /// Decodes raw image bytes and prepares a center-cropped JPEG under `maxBytes`.
  static func preparedImageData(
    from rawData: Data,
    targetSize: CGSize,
    maxBytes: Int = maxImageBytes
  ) -> Data? {
    guard let image = PlatformImage(data: rawData) else { return nil }
    return preparedImageData(image, targetSize: targetSize, maxBytes: maxBytes)
  }

  /// Center-crops and scales `image` to at most `targetSize` pixels and JPEG-encodes it under `maxBytes`.
  static func preparedImageData(
    _ image: PlatformImage,
    targetSize: CGSize,
    maxBytes: Int = maxImageBytes
  ) -> Data? {
    let sourceSize = image.imageSize
    guard sourceSize.width > 0, sourceSize.height > 0,
      targetSize.width > 0, targetSize.height > 0,
      maxBytes > 0
    else {
      return nil
    }

    let aspect = targetSize.width / targetSize.height
    let cropWidth = min(sourceSize.width, sourceSize.height * aspect)
    let cropHeight = cropWidth / aspect
    var outputWidth = min(targetSize.width, cropWidth).rounded()

    while outputWidth >= 1 {
      let outputHeight = max(1, (outputWidth / aspect).rounded())
      let outputSize = CGSize(width: outputWidth, height: outputHeight)
      let drawScale = outputSize.width / cropWidth
      let drawRect = CGRect(
        x: -((sourceSize.width - cropWidth) / 2) * drawScale,
        y: -((sourceSize.height - cropHeight) / 2) * drawScale,
        width: sourceSize.width * drawScale,
        height: sourceSize.height * drawScale
      )

      guard let rendered = renderImage(image, in: drawRect, canvasSize: outputSize) else {
        return nil
      }

      if let data = encodedJPEGData(from: rendered, maxBytes: maxBytes) {
        return data
      }

      let nextWidth = (outputWidth * downscaleFactor).rounded(.down)
      if nextWidth < minimumOutputWidth || nextWidth >= outputWidth {
        break
      }
      outputWidth = nextWidth
    }

    return nil
  }

  private static func encodedJPEGData(from image: PlatformImage, maxBytes: Int) -> Data? {
    for quality in compressionQualities {
      if let data = jpegData(from: image, compressionQuality: quality), data.count <= maxBytes {
        return data
      }
    }
    return nil
  }

  private static func jpegData(from image: PlatformImage, compressionQuality: CGFloat) -> Data? {
    #if os(iOS)
      return image.jpegData(compressionQuality: compressionQuality)
    #elseif os(macOS)
      return image.jpegImageData(compressionQuality: compressionQuality)
    #endif
  }

  private static func renderImage(
    _ image: PlatformImage,
    in drawRect: CGRect,
    canvasSize: CGSize
  ) -> PlatformImage? {
    #if os(iOS)
      // Render at 1x so the output's pixel size matches `canvasSize`.
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      return UIGraphicsImageRenderer(size: canvasSize, format: format).image { _ in
        image.draw(in: drawRect)
      }
    #elseif os(macOS)
      // Render into a 1x bitmap so Retina backing scales do not double pixel dimensions.
      let width = max(1, Int(canvasSize.width.rounded()))
      let height = max(1, Int(canvasSize.height.rounded()))
      guard
        let rep = NSBitmapImageRep(
          bitmapDataPlanes: nil,
          pixelsWide: width,
          pixelsHigh: height,
          bitsPerSample: 8,
          samplesPerPixel: 4,
          hasAlpha: true,
          isPlanar: false,
          colorSpaceName: .deviceRGB,
          bytesPerRow: 0,
          bitsPerPixel: 0
        ),
        let graphicsContext = NSGraphicsContext(bitmapImageRep: rep)
      else {
        return nil
      }
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = graphicsContext
      defer { NSGraphicsContext.restoreGraphicsState() }
      image.draw(in: drawRect)
      let rendered = NSImage(size: canvasSize)
      rendered.addRepresentation(rep)
      return rendered
    #endif
  }
}
