import Foundation
import simd

/// A line to show while a layer is aligned with something.
public struct SnapGuide: Equatable, Sendable {
  public enum Axis: Equatable, Sendable {
    /// A line that runs up and down at an x position.
    case vertical
    /// A line that runs across at a y position.
    case horizontal
  }

  public let axis: Axis
  public let position: Double
  public let span: ClosedRange<Double>
}

/// Pulls a moving layer onto nearby lines and holds it there until the finger
/// clearly moves away. Keep one engine per drag.
public struct SnapEngine: Sendable {
  public struct Result: Equatable, Sendable {
    /// The movement to apply instead of the finger's own.
    public let translation: SIMD2<Double>
    public let guides: [SnapGuide]
    /// True on the event where the layer first reaches a line, for a haptic.
    public let didSnap: Bool
  }

  private struct Hold: Equatable, Sendable {
    let line: Double
    /// Distance from the start of the moving rectangle to its edge or center.
    let offset: Double
    let target: CanvasRect
  }

  /// A held line lets go at this multiple of the threshold.
  private static let release = 1.5

  private var held: (horizontal: Hold?, vertical: Hold?) = (nil, nil)

  public init() {}

  /// - Parameters:
  ///   - moving: The layer's bounds when the drag began.
  ///   - translation: How far the finger has moved since then.
  ///   - targets: Bounds of other layers. The canvas and its margins are always included.
  ///   - threshold: How near a line has to be, in canvas units.
  public mutating func snap(
    _ moving: CanvasRect, translation: SIMD2<Double>, targets: [CanvasRect] = [], threshold: Double
  ) -> Result {
    guard threshold > 0, translation.isFinite else {
      held = (nil, nil)
      return Result(translation: translation, guides: [], didSnap: false)
    }
    let canvas = CanvasRect(origin: .zero, size: StoryDocument.canvasSize)
    let inner = CanvasRect(center: canvas.center, size: canvas.size - 2 * StoryDocument.margin)
    let all = [canvas, inner] + targets
    let previous = held
    let across = Self.hold(previous.horizontal, 0, moving: moving, by: translation, all, threshold)
    let down = Self.hold(previous.vertical, 1, moving: moving, by: translation, all, threshold)
    held = (across, down)

    var result = translation
    if let across { result.x = across.line - moving.minX - across.offset }
    if let down { result.y = down.line - moving.minY - down.offset }
    let placed = CanvasRect(origin: moving.origin + result, size: moving.size)
    var guides: [SnapGuide] = []
    if let across {
      let span = min(across.target.minY, placed.minY)...max(across.target.maxY, placed.maxY)
      guides.append(SnapGuide(axis: .vertical, position: across.line, span: span))
    }
    if let down {
      let span = min(down.target.minX, placed.minX)...max(down.target.maxX, placed.maxX)
      guides.append(SnapGuide(axis: .horizontal, position: down.line, span: span))
    }
    let isNew = (across != nil && across != previous.horizontal) || (down != nil && down != previous.vertical)
    return Result(translation: result, guides: guides, didSnap: isNew)
  }

  // swiftlint:disable:next function_parameter_count
  private static func hold(
    _ current: Hold?, _ axis: Int, moving: CanvasRect, by translation: SIMD2<Double>,
    _ targets: [CanvasRect], _ threshold: Double
  ) -> Hold? {
    let start = moving.origin[axis] + translation[axis]
    if let current, abs(start + current.offset - current.line) <= threshold * release { return current }
    let extent = moving.size[axis]
    var nearest = threshold
    var best: Hold?
    for target in targets {
      let low = target.origin[axis]
      for line in [low + target.size[axis] / 2, low, low + target.size[axis]] {
        for offset in [extent / 2, 0, extent] {
          let distance = abs(start + offset - line)
          if distance < nearest || (best == nil && distance == nearest) {
            nearest = distance
            best = Hold(line: line, offset: offset, target: target)
          }
        }
      }
    }
    return best
  }
}

/// Holds a turning layer at upright and quarter turns.
public struct RotationSnap: Sendable {
  private static let reach = 4.0 * .pi / 180
  private var isHeld = false

  public init() {}

  /// Returns the angle to use and whether the layer just reached a quarter turn.
  public mutating func snap(_ angle: Double) -> (angle: Double, didSnap: Bool) {
    guard angle.isFinite else { return (angle, false) }
    let quarter = (angle / (.pi / 2)).rounded() * (.pi / 2)
    let wasHeld = isHeld
    isHeld = abs(angle - quarter) <= (wasHeld ? Self.reach * 1.5 : Self.reach)
    return (isHeld ? quarter : angle, isHeld && !wasHeld)
  }
}
