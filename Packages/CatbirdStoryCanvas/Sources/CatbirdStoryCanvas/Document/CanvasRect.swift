import CoreGraphics
import simd

/// A rectangle in canvas units. The origin is the top left corner and y grows downward.
public struct CanvasRect: Equatable, Hashable, Sendable {
  public var origin: SIMD2<Double>
  public var size: SIMD2<Double>

  public init(origin: SIMD2<Double>, size: SIMD2<Double>) {
    self.origin = origin
    self.size = size
  }

  public init(center: SIMD2<Double>, size: SIMD2<Double>) {
    self.init(origin: center - size * 0.5, size: size)
  }

  init(_ rect: CGRect) {
    self.init(origin: [rect.minX, rect.minY], size: [rect.width, rect.height])
  }

  public var center: SIMD2<Double> { origin + size * 0.5 }
  public var minX: Double { origin.x }
  public var minY: Double { origin.y }
  public var maxX: Double { origin.x + size.x }
  public var maxY: Double { origin.y + size.y }

  public func union(_ other: CanvasRect) -> CanvasRect {
    let low = simd_min(origin, other.origin)
    let high = simd_max(origin + size, other.origin + other.size)
    return CanvasRect(origin: low, size: high - low)
  }

  public func contains(_ point: SIMD2<Double>, tolerance: Double = 0) -> Bool {
    let distance = simd_abs(point - center) - size * 0.5
    return distance.x <= tolerance && distance.y <= tolerance
  }

  /// The upright bounds after turning the rectangle around its center.
  public func rotatedBounds(by angle: Double) -> CanvasRect {
    let cosine = abs(cos(angle))
    let sine = abs(sin(angle))
    let extent = SIMD2(size.x * cosine + size.y * sine, size.x * sine + size.y * cosine)
    return CanvasRect(center: center, size: extent)
  }
}

extension SIMD2 where Scalar == Double {
  func rotated(by angle: Double) -> SIMD2<Double> {
    let cosine = cos(angle)
    let sine = sin(angle)
    return [x * cosine - y * sine, x * sine + y * cosine]
  }

  var cgPoint: CGPoint { CGPoint(x: x, y: y) }

  var isFinite: Bool { x.isFinite && y.isFinite }
}
