import CoreGraphics
import simd

enum DrawingRasterizer {
  /// Each stroke is one fill, so a see-through marker doesn't darken where
  /// it crosses itself.
  static func bitmap(_ drawing: StoryDrawing, scale: Double) -> Bitmap? {
    let bounds = drawing.bounds
    let pixels = simd_max((bounds.size * scale).rounded(.up), .one)
    return Bitmap(width: Int(pixels.x), height: Int(pixels.y)) { context in
      context.translateBy(x: 0, y: pixels.y)
      context.scaleBy(x: pixels.x / bounds.size.x, y: -pixels.y / bounds.size.y)
      context.translateBy(x: -bounds.minX, y: -bounds.minY)
      for stroke in drawing.strokes {
        context.setFillColor(stroke.brush.color.cgColor)
        context.addPath(stroke.outline)
        context.fillPath()
      }
    }
  }
}
