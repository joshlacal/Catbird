import CoreGraphics
import Foundation
import ImageIO
import Testing
import simd

@testable import CatbirdStoryCanvas

@Suite("Rendering", .needsMetal)
struct RenderingTests {
  private let renderer: StoryRenderer

  init() throws {
    renderer = try StoryRenderer()
  }

  private func render(_ document: StoryDocument, width: Int = 1080, height: Int = 1920) throws -> Pixels {
    try Pixels(renderer.cgImage(document, width: width, height: height))
  }

  @Test("A photo is upright, in place and in its own colors")
  func photo() throws {
    let photo = try #require(StoryPhoto(data: Fixture.photo()))
    var document = StoryDocument(background: .solid(StoryColor(red: 0, green: 1, blue: 0)))
    document.add(StoryLayer(photo: photo))
    let pixels = try render(document)
    #expect(pixels[540, 700].isNear(.red))
    #expect(pixels[540, 1200].isNear(.blue))
    #expect(pixels[540, 300].isNear(.green))
    #expect(pixels[540, 1700].isNear(.green))
    // The photo reaches both sides without a seam.
    #expect(pixels[0, 700].isNear(.red))
    #expect(pixels[1079, 700].isNear(.red))
  }

  @Test("The camera's orientation is applied once")
  func orientedPhoto() throws {
    // Orientation 3 is upside down, so the blue half comes out on top.
    let photo = try #require(StoryPhoto(data: Fixture.photo(orientation: 3)))
    var document = StoryDocument()
    document.add(StoryLayer(photo: photo))
    let pixels = try render(document)
    #expect(pixels[540, 700].isNear(.blue))
    #expect(pixels[540, 1200].isNear(.red))
  }

  @Test("Turning is clockwise and opacity mixes with what's behind")
  func rotationAndOpacity() throws {
    let photo = try #require(StoryPhoto(data: Fixture.photo(width: 300, height: 300)))
    var layer = StoryLayer(photo: photo)
    layer.setScale(0.5)
    layer.setRotation(.pi / 2)
    layer.setOpacity(0.5)
    var document = StoryDocument(background: .solid(.white))
    document.add(layer)
    let pixels = try render(document)
    // The red top now points right.
    #expect(pixels[700, 960].isNear(Pixel(red: 255, green: 128, blue: 128)))
    #expect(pixels[400, 960].isNear(Pixel(red: 128, green: 128, blue: 255)))
  }

  @Test("Rounded corners show the background")
  func roundedCorners() throws {
    let photo = try #require(StoryPhoto(data: Fixture.photo(width: 300, height: 300)))
    var layer = StoryLayer(photo: photo)
    layer.setCornerRadius(200)
    var document = StoryDocument(background: .solid(.white))
    document.add(layer)
    let pixels = try render(document)
    #expect(pixels[10, 430] == .white)
    #expect(pixels[540, 430].isNear(.red))
  }

  @Test("Layers draw back to front")
  func order() throws {
    let brush = Brush(.fineliner, color: .white, width: 80)
    let photo = try #require(StoryPhoto(data: Fixture.photo()))
    var document = StoryDocument()
    document.add(try Fixture.stroke(from: [200, 700], to: [900, 700], brush: brush))
    document.add(StoryLayer(photo: photo))
    #expect(try render(document)[540, 700].isNear(.red))
    let drawing = try #require(document.layers.first)
    document.bringToFront(drawing.id)
    #expect(try render(document)[540, 700].isNear(.white))
  }

  @Test("A marker is see-through and doesn't darken where it crosses itself")
  func marker() throws {
    let points: [SIMD2<Double>] = [[200, 600], [800, 1200], [800, 600], [200, 1200]]
    let samples = points.enumerated().map { BrushSample($1, time: Double($0)) }
    var document = StoryDocument(background: .solid(.white))
    document.add(try BrushStroke(samples, brush: Brush(.marker, color: .black)))
    let pixels = try render(document)
    let gray = Pixel(red: 128, green: 128, blue: 128)
    #expect(pixels[500, 900].isNear(gray))
    #expect(pixels[350, 750].isNear(gray))
    #expect(pixels[500, 700] == .white)
  }

  @Test("Text draws in its color on its highlight, at the layer's place")
  func text() throws {
    let text = StoryText("HHHH", color: .black, highlight: .white, fontSize: 200)
    var document = StoryDocument(background: .solid(StoryColor(red: 0, green: 0, blue: 1)))
    let layer = StoryLayer(text: text, center: [540, 600])
    document.add(layer)
    let pixels = try render(document)
    let ink = pixels.count { $0.isNear(.black, within: 20) }
    let paper = pixels.count { $0.isNear(.white, within: 20) }
    #expect(ink > 10_000)
    #expect(paper > ink)
    #expect(pixels[540, Int(layer.bounds.maxY) + 20].isNear(.blue))
  }

  @Test("Every typeface makes different letters", arguments: StoryText.Typeface.allCases)
  func typefaces(typeface: StoryText.Typeface) throws {
    let bitmap = try #require(TextRasterizer.bitmap(StoryText("Rag 1", typeface: typeface), scale: 1))
    for other in StoryText.Typeface.allCases where other != typeface {
      let reference = try #require(TextRasterizer.bitmap(StoryText("Rag 1", typeface: other), scale: 1))
      let isSame = bitmap.withPixels { left in
        reference.withPixels { right in
          (bitmap.width, bitmap.height) == (reference.width, reference.height)
            && memcmp(left, right, bitmap.bytesPerRow * bitmap.height) == 0
        }
      }
      #expect(isSame == .some(false))
    }
  }

  @Test("A gradient runs from the photo's top color to its bottom color")
  func matchingBackground() throws {
    let photo = try #require(StoryPhoto(data: Fixture.photo(width: 64, height: 64)))
    let background = try #require(StoryBackground.matching(photo))
    let pixels = try render(StoryDocument(background: background))
    #expect(pixels[540, 2].isNear(.red, within: 8))
    #expect(pixels[540, 1917].isNear(.blue, within: 8))
    #expect(pixels[540, 960].isNear(Pixel(red: 128, green: 0, blue: 128), within: 8))
  }

  @Test("Radial and angular gradients keep their shape on a tall canvas")
  func gradientShapes() throws {
    let stops = [
      StoryGradient.Stop(color: .black, position: 0), StoryGradient.Stop(color: .white, position: 1)
    ]
    let radial = StoryGradient(shape: .radial(center: [0.5, 0.5], radius: 0.5), stops: stops)
    let circle = try render(StoryDocument(background: .gradient(radial)))
    #expect(circle[540, 960].isNear(.black))
    #expect(circle[810, 960].isNear(circle[540, 1230]))
    #expect(circle[540, 100].isNear(.white))

    let angular = StoryGradient(shape: .angular(center: [0.5, 0.5]), stops: stops)
    let sweep = try render(StoryDocument(background: .gradient(angular)))
    let quarter = Pixel(red: 64, green: 64, blue: 64)
    #expect(sweep[540, 1500].isNear(quarter))
    #expect(sweep[100, 960].isNear(Pixel(red: 128, green: 128, blue: 128)))
  }

  @Test("A smaller preview shows the same picture as the export")
  func previewMatchesExport() throws {
    let photo = try #require(StoryPhoto(data: Fixture.photo()))
    var document = StoryDocument(background: .gradient(StoryGradient(from: .white, to: .black)))
    document.add(StoryLayer(photo: photo).transformed(magnification: 0.7, rotation: 0.4, around: [540, 960]))
    document.add(StoryLayer(text: StoryText("Hello", fontSize: 200), center: [540, 400]))
    document.add(
      try Fixture.stroke(from: [200, 1500], to: [900, 1600], brush: Brush(.marker, color: .white, width: 90)))
    let full = try render(document)
    let small = try render(document, width: 540, height: 960)
    var different = 0
    for row in stride(from: 1, to: 959, by: 3) {
      for column in stride(from: 1, to: 539, by: 3)
      where !small[column, row].isNear(full[column * 2, row * 2], within: 24) { different += 1 }
    }
    // Only pixels on an edge may differ.
    #expect(different < 57_000 / 50)
  }

  @Test("The cache reuses textures for a move and drops them when asked")
  func cache() throws {
    let photo = try #require(StoryPhoto(data: Fixture.photo()))
    var document = StoryDocument()
    let layer = StoryLayer(photo: photo)
    document.add(layer)
    #expect(renderer.cachedFrame(document, pixelsPerUnit: 1) == nil)
    _ = try renderer.frame(document, pixelsPerUnit: 1)
    document.update(layer.transformed(translation: [50, 50], magnification: 3, around: .zero))
    #expect(renderer.cachedFrame(document, pixelsPerUnit: 1)?.isExact == true)
    #expect(renderer.textures.count == 1)

    // A line that's still being drawn isn't kept.
    let stroke = try Fixture.stroke(from: .zero, to: [300, 300], brush: Brush(.ink, color: .white))
    let frame = try renderer.frame(document, activeStroke: stroke, pixelsPerUnit: 1)
    #expect(frame.draws.count == 2)
    #expect(renderer.textures.count == 1)

    renderer.clearCache()
    #expect(renderer.cachedFrame(document, pixelsPerUnit: 1) == nil)
  }

  @Test("Old textures make room for new ones")
  func eviction() throws {
    let limit = 3 * 1024 * 1024
    let textures = LayerTextures(
      device: renderer.pipelines.device, queue: renderer.pipelines.queue, byteLimit: limit)
    let layers = (0..<12).map { StoryLayer(text: StoryText("Layer \($0)", fontSize: 300)) }
    for layer in layers { #expect(textures.texture(layer, pixelsPerUnit: 1) != nil) }
    #expect(textures.count < layers.count)
    #expect(textures.cached(layers[0], pixelsPerUnit: 1) == nil)
    #expect(textures.cached(layers[11], pixelsPerUnit: 1) != nil)
  }

  @Test("The export is a full size JPEG without the photo's location")
  func export() throws {
    let location: [CFString: Any] = [
      kCGImagePropertyGPSDictionary: [
        kCGImagePropertyGPSLatitude: 40.1, kCGImagePropertyGPSLatitudeRef: "N"
      ],
      kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Test Camera"]
    ]
    let data = try Fixture.photo(metadata: location)
    let original = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let before = CGImageSourceCopyPropertiesAtIndex(original, 0, nil) as? [CFString: Any]
    try #require(before?[kCGImagePropertyGPSDictionary] != nil)

    var document = StoryDocument()
    document.add(StoryLayer(photo: try #require(StoryPhoto(data: data))))
    let story = try renderer.export(document)
    #expect(story.pixelSize == [1080, 1920])
    let pixels = try Pixels(jpeg: story.jpeg)
    #expect((pixels.width, pixels.height) == (1080, 1920))
    #expect(pixels[540, 700].isNear(.red, within: 8))

    let source = try #require(CGImageSourceCreateWithData(story.jpeg as CFData, nil))
    let after = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    #expect(after[kCGImagePropertyGPSDictionary] == nil)
    let camera = after[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
    #expect(camera?[kCGImagePropertyTIFFModel] == nil)
  }

  @Test("The export fits a size limit or throws")
  func exportLimit() throws {
    var document = StoryDocument(background: .gradient(StoryGradient(from: .white, to: .black)))
    for index in 0..<20 {
      let place = SIMD2(540, 100 + Double(index) * 90)
      document.add(StoryLayer(text: StoryText("Words on every line", fontSize: 90), center: place))
    }
    let best = try renderer.export(document)
    let smaller = try renderer.export(document, maximumBytes: best.jpeg.count * 9 / 10)
    #expect(smaller.jpeg.count <= best.jpeg.count * 9 / 10)
    #expect(throws: StoryCanvasError.encodingFailed) { try renderer.export(document, maximumBytes: 1000) }
  }

  @Test("A layer that can't be drawn stops the export")
  func brokenPhoto() throws {
    let data = try Fixture.photo(width: 2000, height: 2000)
    // The header is intact, so the size reads, but the picture is missing.
    let photo = try #require(StoryPhoto(data: data.prefix(700)))
    var document = StoryDocument()
    document.add(StoryLayer(photo: photo))
    #expect(throws: StoryCanvasError.layerUnavailable) { try renderer.export(document) }
  }
}
