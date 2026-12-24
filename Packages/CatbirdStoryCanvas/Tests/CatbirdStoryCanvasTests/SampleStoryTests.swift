import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import simd

@testable import CatbirdStoryCanvas

@Suite("Sample story", .needsMetal)
struct SampleStoryTests {
  private let gold = StoryColor(red: 1, green: 0.8, blue: 0.25)

  /// Uses every kind of layer and pen at once. Set STORY_CANVAS_SAMPLE to a
  /// file path to keep the picture and look at it. CI attaches it to the run.
  @Test("A story with every kind of layer exports")
  func everything() throws {
    let photo = try #require(StoryPhoto(data: Self.landscape()))
    var document = StoryDocument(background: try #require(StoryBackground.matching(photo)))
    var picture = StoryLayer(photo: photo).transformed(magnification: 0.86, rotation: -0.06, around: [540, 840])
    picture.setCornerRadius(48)
    document.add(picture)
    let title = StoryText("Snow day 🐦 with the good friends", typeface: .rounded, highlight: .black, fontSize: 92)
    document.add(StoryLayer(text: title, center: [540, 270]))
    let caption = StoryText("gone in 24 hours", typeface: .serif, isBold: false, fontSize: 84)
    document.add(StoryLayer(text: caption, center: [540, 1440]))
    let code = StoryText("mono, left\nand طائر", typeface: .monospaced, color: gold, alignment: .left, fontSize: 48)
    document.add(StoryLayer(text: code, center: [300, 1290]))
    for (index, preset) in Brush.Preset.allCases.enumerated() {
      document.add(try wave(at: 1560 + Double(index) * 90, brush: Brush(preset, color: gold)))
    }
    document.add(
      try Fixture.stroke(
        through: [[700, 1130], [900, 1130], [800, 1300], [700, 1130]], brush: Brush(.ink, color: .white)))

    let story = try StoryRenderer().export(document)
    #expect(try Pixels(jpeg: story.jpeg).height == 1920)
    if let path = ProcessInfo.processInfo.environment["STORY_CANVAS_SAMPLE"] {
      try story.jpeg.write(to: URL(filePath: path))
    }
  }

  private func wave(at height: Double, brush: Brush) throws -> BrushStroke {
    let samples = (0...160).map { step in
      let part = Double(step) / 160
      return BrushSample(
        [120 + 840 * part, height + sin(part * 14) * 32], time: part * 1.4, pressure: 0.25 + 0.75 * abs(sin(part * 7)))
    }
    return try BrushStroke(samples, brush: brush)
  }

  private static func landscape() throws -> Data {
    let size = CGSize(width: 1600, height: 1200)
    let context = try #require(
      CGContext(
        data: nil, width: 1600, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
        space: Bitmap.colorSpace, bitmapInfo: Bitmap.bitmapInfo))
    context.setFillColor(CGColor(srgbRed: 0.45, green: 0.65, blue: 0.9, alpha: 1))
    context.fill(CGRect(origin: .zero, size: size))
    context.setFillColor(CGColor(srgbRed: 1, green: 0.9, blue: 0.6, alpha: 1))
    context.fillEllipse(in: CGRect(x: 1150, y: 800, width: 220, height: 220))
    for (index, shade) in [0.75, 0.88, 0.98].enumerated() {
      context.setFillColor(CGColor(srgbRed: shade - 0.08, green: shade - 0.03, blue: shade, alpha: 1))
      let width = 1500.0
      let left = Double(index) * 420 - 500
      context.fillEllipse(in: CGRect(x: left, y: -500 - Double(index) * 90, width: width, height: 1100))
    }
    let data = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    try #require(CGImageDestinationFinalize(destination))
    return data as Data
  }
}
