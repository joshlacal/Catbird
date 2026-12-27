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

    let expected: [UInt8] = [51, 153, 102]
    let components = expected.map { CGFloat($0) / 255 } + [1]
    let sample = CGColor(colorSpace: colorSpace, components: components)
    let background = try #require(sample)
    AudioVisualizerService().renderStudioFrameContent(
      context: context,
      spec: AudioVisualizerFrameSpec(
        currentTime: 0,
        duration: 1,
        waveformPoints: [],
        username: "wren.test",
        accentColor: Color(cgColor: background),
        videoSize: size
      )
    )

    let data = try #require(context.data)
    let pixels = data.assumingMemoryBound(to: UInt8.self)
    let lowerCorner = pixels + (Int(size.height) - 1) * context.bytesPerRow
    #expect([lowerCorner[0], lowerCorner[1], lowerCorner[2]] == expected)
  }

  @Test("Toggling profile overlay draws or omits the avatar ring in the rendered frame")
  func profileOverlayToggleChangesFrame() throws {
    let size = CGSize(width: 640, height: 360)
    let withOverlay = try renderFrame(
      size: size,
      backdrop: .catbirdBlue,
      showProfileOverlay: true
    )
    let withoutOverlay = try renderFrame(
      size: size,
      backdrop: .catbirdBlue,
      showProfileOverlay: false
    )

    let centerX = Int(size.width / 2)
    let avatarCenterY = Int(size.height * 0.25)
    let withPixel = pixelRGB(in: withOverlay, column: centerX, row: avatarCenterY)
    let withoutPixel = pixelRGB(in: withoutOverlay, column: centerX, row: avatarCenterY)
    #expect(withPixel != withoutPixel)
  }

  @Test("Each studio backdrop swatch renders a distinct background color")
  func backdropSwatchesRenderDistinctBackgrounds() throws {
    let size = CGSize(width: 320, height: 180)
    var cornerColors: Set<[UInt8]> = []

    for backdrop in AudioVisualizerBackdrop.allCases {
      let context = try renderFrame(size: size, backdrop: backdrop, showProfileOverlay: false)
      let corner = pixelRGB(in: context, column: 0, row: Int(size.height) - 1)
      cornerColors.insert(corner)
    }

    #expect(cornerColors.count == AudioVisualizerBackdrop.allCases.count)
  }

  private func renderFrame(
    size: CGSize,
    backdrop: AudioVisualizerBackdrop,
    showProfileOverlay: Bool
  ) throws -> CGContext {
    let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(
      CGContext(
        data: nil,
        width: Int(size.width),
        height: Int(size.height),
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    )
    context.translateBy(x: 0, y: size.height)
    context.scaleBy(x: 1, y: -1)
    AudioVisualizerService().renderStudioFrameContent(
      context: context,
      spec: AudioVisualizerFrameSpec(
        currentTime: 14,
        duration: 42,
        waveformPoints: [],
        username: "maya.bsky.social",
        accentColor: backdrop.backgroundColor,
        videoSize: size,
        showProfileOverlay: showProfileOverlay,
        foregroundColor: backdrop.foregroundColor
      )
    )
    return context
  }

  private func pixelRGB(in context: CGContext, column: Int, row: Int) -> [UInt8] {
    guard let data = context.data else { return [] }
    let pixels = data.assumingMemoryBound(to: UInt8.self)
    let offset = row * context.bytesPerRow + column * 4
    return [pixels[offset], pixels[offset + 1], pixels[offset + 2]]
  }
}
