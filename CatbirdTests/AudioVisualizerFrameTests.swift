import CoreGraphics
import SwiftUI
import Testing

@testable import Catbird

@MainActor
@Suite("Audio video frames")
struct AudioVisualizerFrameTests {
  @Test("The video's background takes the color it was asked for")
  func backgroundColor() throws {
    let size = CGSize(width: 1280, height: 720)
    let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(
      CGContext(
        data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
        space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))

    AudioVisualizerService().renderMemoryEfficientFrameContent(
      context: context, currentTime: 0, duration: 1, waveformPoints: [], username: "wren.test",
      accentColor: Color(.sRGB, red: 0.2, green: 0.6, blue: 0.4), videoSize: size)

    let data = try #require(context.data)
    let pixels = data.assumingMemoryBound(to: UInt8.self)
    let lowerCorner = pixels + (Int(size.height) - 1) * context.bytesPerRow
    #expect([lowerCorner[0], lowerCorner[1], lowerCorner[2]] == [51, 153, 102])
  }
}
