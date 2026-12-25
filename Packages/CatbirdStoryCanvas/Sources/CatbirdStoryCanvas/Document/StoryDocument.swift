import Foundation
import simd

/// A story while someone is making it: a background and an ordered stack of
/// layers. It's a value, so undo keeps earlier copies and a render on another
/// thread can't see a half-finished edit.
///
/// A document isn't `Codable` on purpose. A story for a private audience must
/// not leave a readable draft on disk.
public struct StoryDocument: Equatable, Sendable {
  /// A 9:16 page. Every position and size in the package uses these units.
  public static let canvasSize = SIMD2<Double>(1080, 1920)
  /// Keeps text and snapping away from the edges.
  public static let margin = 72.0
  public static let maximumLayers = 50

  public var background: StoryBackground
  /// Back to front.
  public private(set) var layers: [StoryLayer] = []

  public init(background: StoryBackground = .solid(.black)) {
    self.background = background
  }

  public var canAddLayer: Bool { layers.count < Self.maximumLayers }

  public subscript(id: StoryLayer.ID) -> StoryLayer? {
    layers.first { $0.id == id }
  }

  /// Adds a layer in front. Returns false when the document is full.
  @discardableResult
  public mutating func add(_ layer: StoryLayer) -> Bool {
    guard canAddLayer, self[layer.id] == nil else { return false }
    layers.append(layer)
    return true
  }

  /// Adds ink to the drawing in front, or starts a new drawing when the front
  /// layer is something else or the drawing has been moved.
  @discardableResult
  public mutating func add(_ stroke: BrushStroke) -> Bool {
    if let last = layers.indices.last, layers[last].append(stroke) { return true }
    return add(StoryLayer(drawing: StoryDrawing(stroke)))
  }

  /// Replaces the layer with the same id. Returns false when it's gone.
  @discardableResult
  public mutating func update(_ layer: StoryLayer) -> Bool {
    guard let index = layers.firstIndex(where: { $0.id == layer.id }) else { return false }
    layers[index] = layer
    return true
  }

  public mutating func remove(_ id: StoryLayer.ID) {
    layers.removeAll { $0.id == id }
  }

  public mutating func bringToFront(_ id: StoryLayer.ID) {
    guard let index = layers.firstIndex(where: { $0.id == id }) else { return }
    layers.append(layers.remove(at: index))
  }

  /// The frontmost layer under a touch. `tolerance` widens small targets.
  public func layer(at point: SIMD2<Double>, tolerance: Double = 0) -> StoryLayer? {
    layers.last { $0.opacity > 0 && $0.contains(point, tolerance: tolerance) }
  }
}
