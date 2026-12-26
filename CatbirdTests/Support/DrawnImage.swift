import CoreGraphics
import Foundation
import SwiftUI
import Testing

// MARK: - Drawn Image

/// SwiftUI gave back an empty picture until the time was up.
struct NothingDrawnError: Error, CustomStringConvertible {
  let seconds: TimeInterval
  var description: String { "SwiftUI drew only one color, or nothing, for \(seconds) seconds" }
}

/// The picture SwiftUI draws of `content`, for tests that read its pixels.
///
/// `ImageRenderer` waits about two seconds for the graphics shaders. On a busy machine the first ones in a test run take
/// longer to build, and it then returns an empty picture without an error. This draws again until there is something to
/// see, and throws if there never is. `content` therefore has to show at least two colors, or one on a clear background.
@MainActor
func drawnImage(of content: some View, scale: CGFloat = 1) throws -> CGImage {
  try drawnImage {
    let renderer = ImageRenderer(content: content)
    renderer.scale = scale
    return renderer.cgImage
  }
}

/// The first picture from `draw` with more than one color in it.
@MainActor
func drawnImage(within seconds: TimeInterval = 30, draw: () -> CGImage?) throws -> CGImage {
  let deadline = Date(timeIntervalSinceNow: seconds)
  while true {
    if let image = draw(), try hasSeveralColors(image) { return image }
    guard Date() < deadline else { throw NothingDrawnError(seconds: seconds) }
    Thread.sleep(forTimeInterval: 0.05)
  }
}

private func hasSeveralColors(_ image: CGImage) throws -> Bool {
  var pixels = [UInt32](repeating: 0, count: image.width * image.height)
  let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
    guard
      let context = CGContext(
        data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return false }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return true
  }
  try #require(drawn)
  return pixels.contains { $0 != pixels[0] }
}

// MARK: - Tests

@Suite("Drawn image")
@MainActor
struct DrawnImageTests {
  @Test("An empty picture is drawn again until there is something in it")
  func drawsAgain() throws {
    let empty = try Self.picture(withSquare: false)
    let full = try Self.picture(withSquare: true)
    var attempts = 0
    let image = try drawnImage {
      attempts += 1
      return attempts < 3 ? empty : full
    }
    #expect(attempts == 3)
    #expect(image === full)
  }

  @Test("A picture that stays empty is an error")
  func staysEmpty() throws {
    let empty = try Self.picture(withSquare: false)
    #expect(throws: NothingDrawnError.self) { try drawnImage(within: 0.2) { empty } }
    #expect(throws: NothingDrawnError.self) { try drawnImage(within: 0.2) { nil } }
  }

  @Test("A view is drawn at the asked scale")
  func scale() throws {
    let image = try drawnImage(of: Text(verbatim: "A").frame(width: 20, height: 10), scale: 3)
    #expect(image.width == 60)
    #expect(image.height == 30)
  }

  private static func picture(withSquare: Bool) throws -> CGImage {
    let context = try #require(
      CGContext(
        data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    if withSquare {
      context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
      context.fill(CGRect(x: 2, y: 2, width: 4, height: 4))
    }
    return try #require(context.makeImage())
  }
}
