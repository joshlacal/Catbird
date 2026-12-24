import Foundation
import simd

/// One photo, text block or drawing, with its place on the canvas.
public struct StoryLayer: Identifiable, Equatable, Sendable {
  public enum Content: Equatable, Sendable {
    case photo(StoryPhoto)
    case text(StoryText)
    case drawing(StoryDrawing)
  }

  public static let scales = 0.1...8.0

  public let id: UUID
  public private(set) var content: Content
  /// The size at a scale of 1.
  public private(set) var baseSize: SIMD2<Double>
  public var center: SIMD2<Double>
  public private(set) var scale = 1.0
  /// Radians, clockwise.
  public private(set) var rotation = 0.0
  public private(set) var opacity = 1.0
  /// Rounds the corners of a photo. Text and drawings ignore it.
  public private(set) var cornerRadius = 0.0

  /// Places a photo in the middle of the canvas. By default all of it shows.
  /// Pass true for `filling` to cover the canvas and cut off the longer side.
  public init(photo: StoryPhoto, filling: Bool = false) {
    id = UUID()
    content = .photo(photo)
    let ratio = StoryDocument.canvasSize / photo.pixelSize
    baseSize = photo.pixelSize * min(ratio.x, ratio.y)
    center = StoryDocument.canvasSize * 0.5
    if filling { setScale(max(ratio.x, ratio.y) / min(ratio.x, ratio.y)) }
  }

  public init(text: StoryText, center: SIMD2<Double> = StoryDocument.canvasSize * 0.5) {
    id = UUID()
    content = .text(text)
    baseSize = TextRasterizer.layout(text).size
    self.center = center
  }

  public init(drawing: StoryDrawing) {
    id = UUID()
    content = .drawing(drawing)
    baseSize = drawing.bounds.size
    center = drawing.bounds.center
  }

  /// Changes the words or their style and keeps the layer's place.
  /// Does nothing on a layer that isn't text.
  public mutating func setText(_ text: StoryText) {
    guard case .text = content else { return }
    content = .text(text)
    baseSize = TextRasterizer.layout(text).size
  }

  public mutating func setScale(_ value: Double) {
    guard value.isFinite else { return }
    scale = min(Self.scales.upperBound, max(Self.scales.lowerBound, value))
  }

  public mutating func setRotation(_ radians: Double) {
    guard radians.isFinite else { return }
    rotation = remainder(radians, 2 * .pi)
  }

  public mutating func setOpacity(_ value: Double) {
    guard value.isFinite else { return }
    opacity = min(1, max(0, value))
  }

  public mutating func setCornerRadius(_ value: Double) {
    guard value.isFinite else { return }
    cornerRadius = max(0, value)
  }

  /// The upright rectangle around the layer as it appears on the canvas.
  public var bounds: CanvasRect {
    CanvasRect(center: center, size: baseSize * scale).rotatedBounds(by: rotation)
  }

  /// Moves, pinches and turns the layer around the point between the fingers,
  /// so the part of the picture under them stays under them.
  public func transformed(
    translation: SIMD2<Double> = .zero,
    magnification: Double = 1,
    rotation angle: Double = 0,
    around anchor: SIMD2<Double>
  ) -> StoryLayer {
    guard translation.isFinite, anchor.isFinite, magnification.isFinite, magnification > 0, angle.isFinite
    else { return self }
    var result = self
    result.setScale(scale * magnification)
    result.setRotation(rotation + angle)
    // Use the scale that was allowed, or the layer drifts at the limits.
    let arm = (center - anchor).rotated(by: angle) * (result.scale / scale)
    result.center = anchor + translation + arm
    return result
  }

  /// True when a touch at `point` lands on something visible.
  public func contains(_ point: SIMD2<Double>, tolerance: Double) -> Bool {
    let local = (point - center).rotated(by: -rotation) / scale
    let reach = tolerance / scale
    guard CanvasRect(center: .zero, size: baseSize).contains(local, tolerance: reach) else { return false }
    guard case .drawing(let drawing) = content else { return true }
    let position = local + drawing.bounds.center
    return drawing.strokes.contains { $0.contains(position, tolerance: reach) }
  }

  mutating func append(_ stroke: BrushStroke) -> Bool {
    guard case .drawing(var drawing) = content, scale == 1, rotation == 0, opacity == 1,
      center == drawing.bounds.center
    else { return false }
    drawing.append(stroke)
    content = .drawing(drawing)
    baseSize = drawing.bounds.size
    center = drawing.bounds.center
    return true
  }
}
