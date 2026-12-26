import CatbirdStoryCanvas
import CoreGraphics
import Foundation
import ImageIO
import Metal
import Testing
import UniformTypeIdentifiers

@testable import Catbird

@Suite("Story editor", .enabled(if: MTLCreateSystemDefaultDevice() != nil, "Needs a Metal device"))
@MainActor
struct StoryEditorModelTests {
  private let model: StoryEditorModel

  init() throws {
    model = StoryEditorModel(renderer: try StoryRenderer())
  }

  private func addText(_ words: String) throws -> StoryLayer.ID {
    model.startText()
    model.draftText = StoryText(words)
    model.finishTool()
    return try #require(model.selection)
  }

  private func drag(from start: SIMD2<Double>, by distance: SIMD2<Double>) throws {
    model.beginMove(at: start, tolerance: 0)
    model.move(try #require(StoryMovement(from: [start], to: [start + distance])), threshold: 0)
  }

  private nonisolated static func photo() throws -> Data {
    let context = try #require(
      CGContext(
        data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.4, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
    let data = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    try #require(CGImageDestinationFinalize(destination))
    return data as Data
  }

  @Test("A sticker keeps the background, supports transforms and takes one undo step")
  func stickerLayer() throws {
    let before = model.document
    model.addSticker(data: try Self.photo(), alt: "Green leaf")
    let layer = try #require(model.selectedLayer)
    #expect(model.document.background == before.background)
    #expect(layer.center == StoryDocument.canvasSize * 0.5)
    #expect(layer.bounds.size.x == StoryDocument.canvasSize.x / 3)
    guard case .photo(let photo) = layer.content else {
      Issue.record("Expected a sticker image")
      return
    }
    #expect(photo.accessibilityLabel == "Green leaf")
    model.nudge(layer.id, by: [20, 40])
    #expect(model.selectedLayer?.center == layer.center + [20, 40])
    model.undo()
    #expect(model.document[layer.id] == layer)
    model.undo()
    #expect(model.document == before)
    model.redo()
    #expect(model.document[layer.id] == layer)
  }

  @Test("A corrupt sticker leaves the existing story intact")
  func invalidSticker() throws {
    _ = try addText("My story")
    let before = model.document
    model.addSticker(data: Data(), alt: "Unavailable")
    #expect(model.document == before)
    #expect(model.problem == .photoUnreadable)
  }

  @Test("Text shows while it's written and becomes one undo step")
  func textTool() throws {
    model.startText()
    model.draftText = StoryText("He")
    #expect(model.document.layers.count == 1)
    model.draftText = StoryText("Hello")
    #expect(!model.history.canUndo)
    model.finishTool()
    #expect(model.mode == .arrange)
    #expect(model.document.layers.count == 1)
    #expect(model.selectedLayer != nil)
    model.undo()
    #expect(model.document.layers.isEmpty)
    #expect(model.selection == nil)
    #expect(!model.history.canUndo)
  }

  @Test("Cancel leaves the old words, and clearing them removes the layer")
  func textEditing() throws {
    let id = try addText("Hello")
    model.startText(editing: id)
    #expect(model.draftText.string == "Hello")
    model.draftText = StoryText("Other")
    model.cancelText()
    #expect(model.mode == .arrange)
    guard case .text(let kept) = model.document[id]?.content else {
      Issue.record("The text layer is gone")
      return
    }
    #expect(kept.string == "Hello")

    model.startText(editing: id)
    model.draftText = StoryText("  ")
    model.finishTool()
    #expect(model.document.layers.isEmpty)
    #expect(model.selection == nil)
  }

  @Test("Opening the text tool and leaving it empty changes nothing")
  func emptyText() {
    model.startText()
    model.finishTool()
    #expect(!model.hasUnsavedWork)
    #expect(model.document.layers.isEmpty)
  }

  @Test("The first tap selects text and the second opens it")
  func tapping() throws {
    let id = try addText("Hello")
    model.select(nil)
    model.tap(at: [540, 960], tolerance: 0)
    #expect(model.selection == id)
    #expect(model.mode == .arrange)
    model.tap(at: [540, 960], tolerance: 0)
    #expect(model.mode == .text)
    model.cancelText()
    model.tap(at: [10, 10], tolerance: 0)
    #expect(model.selection == nil)
  }

  @Test("A drag previews, commits once, and can be cancelled")
  func dragging() throws {
    let id = try addText("Hello")
    try drag(from: [540, 960], by: [100, 50])
    #expect(model.document[id]?.center == [640, 1010])
    #expect(model.history.document[id]?.center == [540, 960])
    model.cancelMove()
    #expect(model.document[id]?.center == [540, 960])

    try drag(from: [540, 960], by: [100, 50])
    model.endMove()
    #expect(model.history.document[id]?.center == [640, 1010])
    model.undo()
    #expect(model.document[id]?.center == [540, 960])
  }

  @Test("Going on with another finger doesn't make the layer jump")
  func addingAFinger() throws {
    let id = try addText("Hello")
    try drag(from: [540, 960], by: [100, 0])
    model.rebaseMove()
    let fingers: [SIMD2<Double>] = [[640, 960], [740, 960]]
    model.move(try #require(StoryMovement(from: fingers, to: fingers)), threshold: 0)
    #expect(model.document[id]?.center == [640, 960])
    let wider: [SIMD2<Double>] = [[590, 960], [790, 960]]
    model.move(try #require(StoryMovement(from: fingers, to: wider)), threshold: 0)
    model.endMove()
    #expect(model.document[id]?.scale == 2)
  }

  @Test("The selected layer can be pinched from outside it")
  func pinchOutside() throws {
    let id = try addText("Hi")
    let fingers: [SIMD2<Double>] = [[200, 1600], [400, 1600]]
    model.beginMove(at: [300, 1600], tolerance: 0)
    model.move(
      try #require(StoryMovement(from: fingers, to: [[100, 1600], [500, 1600]])), threshold: 0)
    model.endMove()
    #expect(model.document[id]?.scale == 2)
  }

  @Test("Finger movement becomes a distance, a scale and an angle")
  func movement() throws {
    let turned = try #require(StoryMovement(from: [[0, 0], [100, 0]], to: [[50, 0], [50, 200]]))
    #expect(turned.anchor == [50, 0])
    #expect(turned.translation == [0, 100])
    #expect(turned.magnification == 2)
    #expect(abs(turned.rotation - .pi / 2) < 1e-9)
    #expect(StoryMovement(from: [], to: []) == nil)
    #expect(StoryMovement(from: [[0, 0]], to: []) == nil)
    let pinched = try #require(StoryMovement(from: [[5, 5], [5, 5]], to: [[0, 0], [90, 0]]))
    #expect(pinched.magnification == 1)
  }

  @Test("Ink is one undo step per stroke, and only in the draw tool")
  func drawing() {
    let samples = (0...20).map { BrushSample([Double($0) * 10 + 100, 300], time: Double($0) / 60) }
    model.beginStroke(samples, pixelsPerUnit: 1)
    #expect(model.activeStroke == nil)

    model.startDrawing()
    model.beginStroke(Array(samples.prefix(5)), pixelsPerUnit: 1)
    #expect(model.activeStroke != nil)
    #expect(model.document.layers.isEmpty)
    model.continueStroke(Array(samples.dropFirst(5)), pixelsPerUnit: 1)
    model.endStroke()
    #expect(model.activeStroke == nil)
    #expect(model.document.layers.count == 1)

    model.beginStroke(samples, pixelsPerUnit: 1)
    model.cancelStroke()
    model.endStroke()
    model.undo()
    #expect(model.document.layers.isEmpty)
  }

  @Test("The first photo also colors the page, and undo takes both back")
  func addingAPhoto() async throws {
    let data = try Self.photo()
    let before = model.document
    await model.addPhoto { data }
    #expect(model.document.layers.count == 1)
    #expect(model.document.background != before.background)
    #expect(model.selectedLayer != nil)
    model.undo()
    #expect(model.document == before)
  }

  @Test("A photo that can't be read says so and adds nothing")
  func brokenPhoto() async {
    await model.addPhoto { Data("not a photo".utf8) }
    #expect(model.problem == .photoUnreadable)
    model.problem = nil
    await model.addPhoto { throw CancellationError() }
    #expect(model.problem == .photoUnreadable)
    #expect(!model.isLoadingPhoto)
    #expect(model.document.layers.isEmpty)
  }

  @Test("A full story refuses more and says so")
  func fullStory() throws {
    for index in 0..<StoryDocument.maximumLayers { _ = try addText("Layer \(index)") }
    model.startText()
    #expect(model.mode == .arrange)
    #expect(model.problem == .storyFull)
  }

  @Test("Everything a gesture does is possible without one")
  func nudging() throws {
    let id = try addText("Hello")
    model.nudge(id, by: [0, 60])
    model.nudge(id, scale: 1.5)
    model.nudge(id, rotation: 0.5)
    let layer = try #require(model.document[id])
    #expect(layer.center == [540, 1020])
    #expect(layer.scale == 1.5)
    #expect(layer.rotation == 0.5)
    model.deleteLayer(id)
    #expect(model.selection == nil)
    #expect(!model.hasContent)
  }

  @Test("The finished story is a full size picture, and an empty one isn't finished")
  func finishing() async throws {
    let nothing = await model.finish()
    #expect(nothing == nil)
    _ = try addText("Hello")
    let image = try #require(await model.finish())
    #expect(image.pixelSize == [1080, 1920])
    #expect(!model.isFinishing)
    let tooSmall = await model.finish(maximumBytes: 10)
    #expect(tooSmall == nil)
    #expect(model.problem == .cannotFinish)
  }

  @Test("Letters on a highlight stay readable", arguments: StorySwatch.all)
  func readableInk(swatch: StorySwatch) {
    func luminance(_ color: StoryColor) -> Double {
      let parts = [color.components.x, color.components.y, color.components.z].map { part -> Double in
        let value = Double(part)
        return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
      }
      return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
    }
    let paper = luminance(swatch.color)
    let ink = luminance(swatch.color.readableInk)
    let contrast = (max(paper, ink) + 0.05) / (min(paper, ink) + 0.05)
    // Large type needs 3 to 1.
    #expect(contrast >= 3)
  }
}
