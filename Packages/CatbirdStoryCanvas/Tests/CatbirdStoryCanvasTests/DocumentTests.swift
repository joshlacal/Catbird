import Foundation
import Testing
import simd

@testable import CatbirdStoryCanvas

@Suite("Story document")
struct DocumentTests {
  private func isNear(_ lhs: SIMD2<Double>, _ rhs: SIMD2<Double>) -> Bool {
    simd_distance(lhs, rhs) < 1e-6
  }

  @Test("A photo fits the canvas, and filling covers it")
  func photoPlacement() throws {
    let photo = try #require(StoryPhoto(data: Fixture.photo(width: 400, height: 300)))
    let fitted = StoryLayer(photo: photo)
    #expect(isNear(fitted.bounds.size, [1080, 810]))
    #expect(isNear(fitted.center, [540, 960]))
    let filling = StoryLayer(photo: photo, filling: true)
    #expect(isNear(filling.bounds.size, [2560, 1920]))
  }

  @Test("A photo taken sideways has its upright size")
  func orientation() throws {
    let photo = try #require(StoryPhoto(data: Fixture.photo(width: 400, height: 300, orientation: 6)))
    #expect(photo.pixelSize == [300, 400])
  }

  @Test("Data that isn't a picture is refused")
  func invalidPhoto() {
    #expect(StoryPhoto(data: Data("not a picture".utf8)) == nil)
    #expect(StoryPhoto(data: Data()) == nil)
  }

  @Test("A pinch keeps the point between the fingers in place")
  func gestureAnchor() {
    let layer = StoryLayer(text: StoryText("Hello"), center: [500, 900])
    let anchor = SIMD2(560.0, 940.0)
    let grown = layer.transformed(magnification: 2, rotation: .pi / 2, around: anchor)
    // The arm from the anchor to the center turns with the layer and doubles.
    #expect(isNear(grown.center, [560 + 80, 940 - 120]))
    #expect(grown.scale == 2)
    #expect(abs(grown.rotation - .pi / 2) < 1e-9)
    let moved = layer.transformed(translation: [30, -40], around: anchor)
    #expect(isNear(moved.center, [530, 860]))
  }

  @Test("A layer doesn't drift when a pinch goes past the scale limit")
  func gestureLimit() {
    let layer = StoryLayer(text: StoryText("Hello"), center: [500, 900])
    let huge = layer.transformed(magnification: 100, around: [600, 900])
    #expect(huge.scale == StoryLayer.scales.upperBound)
    #expect(isNear(huge.center, [600 - 100 * 8, 900]))
    let odd = layer.transformed(magnification: .nan, around: [600, 900])
    #expect(odd == layer)
  }

  @Test("A touch finds the frontmost layer in its own rotation")
  func hitTest() throws {
    let photo = try #require(StoryPhoto(data: Fixture.photo(width: 400, height: 100)))
    var layer = StoryLayer(photo: photo)
    layer.setRotation(.pi / 2)
    var document = StoryDocument()
    document.add(layer)
    let text = StoryLayer(text: StoryText("Hi"))
    document.add(text)
    #expect(document.layer(at: [540, 960])?.id == text.id)
    #expect(document.layer(at: [540, 1400])?.id == layer.id)
    #expect(document.layer(at: [900, 960]) == nil)
    document.bringToFront(layer.id)
    #expect(document.layer(at: [540, 960])?.id == layer.id)
  }

  @Test("Strokes collect in one drawing until it's moved")
  func drawingLayers() throws {
    let brush = Brush(.fineliner, color: .white)
    var document = StoryDocument()
    document.add(try Fixture.stroke(from: [100, 100], to: [300, 100], brush: brush))
    document.add(try Fixture.stroke(from: [100, 500], to: [300, 500], brush: brush))
    #expect(document.layers.count == 1)
    let drawing = try #require(document.layers.first)
    #expect(isNear(drawing.center, [200, 300]))
    // The empty middle of a drawing doesn't take a touch.
    #expect(document.layer(at: [200, 300], tolerance: 10) == nil)
    #expect(document.layer(at: [200, 108], tolerance: 10)?.id == drawing.id)

    document.update(drawing.transformed(translation: [0, 50], around: .zero))
    document.add(try Fixture.stroke(from: [100, 900], to: [300, 900], brush: brush))
    #expect(document.layers.count == 2)
  }

  @Test("A full document refuses more layers")
  func layerLimit() {
    var document = StoryDocument()
    for _ in 0..<StoryDocument.maximumLayers {
      let wasAdded = document.add(StoryLayer(text: StoryText("A")))
      #expect(wasAdded)
    }
    #expect(!document.canAddLayer)
    let extra = document.add(StoryLayer(text: StoryText("A")))
    #expect(!extra)
    #expect(document.layers.count == StoryDocument.maximumLayers)
  }

  @Test("Undo and redo step through edits, and a new edit clears redo")
  func history() {
    var history = StoryHistory()
    let empty = history.document
    var document = empty
    document.add(StoryLayer(text: StoryText("One")))
    history.commit(document)
    history.commit(document)
    #expect(history.canUndo)
    let undone = history.undo()
    #expect(undone)
    #expect(history.document == empty)
    #expect(!history.canUndo)
    let redone = history.redo()
    #expect(redone)
    #expect(history.document == document)
    history.undo()
    var other = empty
    other.background = .solid(.white)
    history.commit(other)
    #expect(!history.canRedo)
  }

  @Test("Text is limited, measured and wrapped inside the margins")
  func textLayout() {
    let long = StoryText(String(repeating: "a", count: 2000))
    #expect(long.string.count == StoryText.maximumLength)
    #expect(StoryText(" \n ").isBlank)

    let short = TextRasterizer.layout(StoryText("Hi"))
    let wrapped = TextRasterizer.layout(StoryText("The quick brown fox jumps over the lazy dog"))
    #expect(short.lineCount == 1)
    #expect(wrapped.lineCount > 1)
    #expect(wrapped.size.y > short.size.y)
    #expect(wrapped.size.x <= StoryDocument.canvasSize.x)

    var layer = StoryLayer(text: StoryText("Hi"), center: [300, 400])
    let before = layer.baseSize
    layer.setText(StoryText("Hi", fontSize: 176))
    #expect(layer.baseSize.x > before.x * 1.5)
    #expect(layer.center == [300, 400])
  }
}

@Suite("Snapping")
struct SnapTests {
  private let moving = CanvasRect(origin: [100, 100], size: [200, 100])

  @Test("A layer snaps to the middle of the canvas and holds until pulled away")
  func centerAndRelease() {
    var engine = SnapEngine()
    let first = engine.snap(moving, translation: [335, 400], threshold: 12)
    #expect(first.translation == [340, 400])
    #expect(first.didSnap)
    #expect(first.guides.map(\.axis) == [.vertical])
    #expect(first.guides.first?.position == 540)

    // Farther than the threshold, but still held.
    let held = engine.snap(moving, translation: [356, 400], threshold: 12)
    #expect(held.translation.x == 340)
    #expect(!held.didSnap)

    let released = engine.snap(moving, translation: [359, 400], threshold: 12)
    #expect(released.translation.x == 359)
    #expect(released.guides.isEmpty)
  }

  @Test("Each axis snaps on its own, to another layer's edge too")
  func otherLayers() {
    var engine = SnapEngine()
    let other = CanvasRect(origin: [600, 700], size: [100, 100])
    let result = engine.snap(moving, translation: [295, 603], targets: [other], threshold: 8)
    // The right edge meets the other layer's left edge, and the tops line up.
    #expect(result.translation == [300, 600])
    #expect(result.guides.count == 2)
  }

  @Test("Turning holds at quarter turns")
  func rotation() {
    var snap = RotationSnap()
    let free = snap.snap(0.3)
    #expect(free.angle == 0.3)
    let reached = snap.snap(.pi / 2 - 0.05)
    #expect(reached.angle == .pi / 2)
    #expect(reached.didSnap)
    let held = snap.snap(.pi / 2 - 0.09)
    #expect(held.angle == .pi / 2)
    #expect(!held.didSnap)
    let released = snap.snap(.pi / 2 - 0.2)
    #expect(released.angle == .pi / 2 - 0.2)
  }
}
