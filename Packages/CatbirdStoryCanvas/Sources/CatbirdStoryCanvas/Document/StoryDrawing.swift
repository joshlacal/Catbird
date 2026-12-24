import Foundation

/// Finished strokes that move together as one layer.
public struct StoryDrawing: Equatable, Sendable {
  public private(set) var strokes: [BrushStroke]
  /// The bounds of all ink, including line width.
  public private(set) var bounds: CanvasRect

  public init(_ stroke: BrushStroke) {
    strokes = [stroke]
    bounds = stroke.inkBounds
  }

  mutating func append(_ stroke: BrushStroke) {
    strokes.append(stroke)
    bounds = bounds.union(stroke.inkBounds)
  }
}
