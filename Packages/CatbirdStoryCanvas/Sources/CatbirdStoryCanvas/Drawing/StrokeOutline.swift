import CoreGraphics
import simd

/// Turns a center line and a width that changes along it into a filled shape.
struct StrokeOutline {
  private struct Sample {
    let position: SIMD2<Double>
    let radius: Double
  }

  private let cap: Brush.Cap
  private let shape = CGMutablePath()

  /// `factors` are widths at even distances. An empty list is a constant width.
  static func path(_ line: StrokePath, width: Double, factors: [Double], cap: Brush.Cap) -> CGPath {
    guard factors.count > 1 else {
      let style: CGLineCap =
        switch cap {
        case .butt: .butt
        case .round: .round
        case .square: .square
        }
      return line.cgPath.copy(strokingWithWidth: width, lineCap: style, lineJoin: .round, miterLimit: 4)
    }
    let outline = StrokeOutline(cap: cap)
    outline.draw(samples(line.flattened(), radius: width / 2, factors: factors))
    // Hand out a copy that nothing can add to.
    return outline.shape.copy() ?? outline.shape
  }

  private init(cap: Brush.Cap) {
    self.cap = cap
  }

  /// Includes every width sample as well as every bend. A straight segment can
  /// still have a width that visibly swells.
  private static func samples(_ source: [SIMD2<Double>], radius: Double, factors: [Double]) -> [Sample] {
    var points: [SIMD2<Double>] = []
    for point in source where points.last.map({ simd_distance_squared($0, point) > 1e-16 }) ?? true {
      points.append(point)
    }
    guard points.count > 1 else { return points.map { Sample(position: $0, radius: radius * factors[0]) } }
    let distances = StrokePath.lengths(points)
    let total = distances[distances.count - 1]
    let steps = Double(factors.count - 1)
    let stops = (distances + factors.indices.map { Double($0) * total / steps }).sorted()
    var edge = 1
    var previous = -1.0
    var result: [Sample] = []
    result.reserveCapacity(stops.count)
    for distance in stops where distance - previous > 1e-8 {
      previous = distance
      while edge + 1 < points.count && distances[edge] < distance { edge += 1 }
      let part = (distance - distances[edge - 1]) / (distances[edge] - distances[edge - 1])
      let position = points[edge - 1] + (points[edge] - points[edge - 1]) * min(1, part)
      let place = min(steps, distance / total * steps)
      let index = min(factors.count - 2, Int(place))
      let factor = factors[index] + (factors[index + 1] - factors[index]) * (place - Double(index))
      result.append(Sample(position: position, radius: radius * factor))
    }
    return result
  }

  private func draw(_ samples: [Sample]) {
    guard samples.count > 1 else {
      if let only = samples.first { addDisc(only) }
      return
    }
    var previous: SIMD2<Double>?
    for index in 1..<samples.count {
      let start = samples[index - 1]
      let end = samples[index]
      let delta = end.position - start.position
      guard simd_length_squared(delta) > 1e-16 else { continue }
      let direction = simd_normalize(delta)
      if let previous, abs(simd_cross(previous, direction).z) > 1e-9 { addDisc(start) }
      previous = direction
      let normal = SIMD2(-direction.y, direction.x)
      addPolygon([
        start.position + normal * start.radius, start.position - normal * start.radius,
        end.position - normal * end.radius, end.position + normal * end.radius
      ])
    }
    if cap == .round {
      addDisc(samples[0])
      addDisc(samples[samples.count - 1])
    }
  }

  /// The pieces overlap inside one nonzero fill. They need the same winding,
  /// or a line that crosses itself would have a hole at the crossing.
  private func addPolygon(_ corners: [SIMD2<Double>]) {
    var area = 0.0
    for index in corners.indices {
      area += simd_cross(corners[index], corners[(index + 1) % corners.count]).z
    }
    shape.addLines(between: (area < 0 ? corners.reversed() : corners).map(\.cgPoint))
    shape.closeSubpath()
  }

  private func addDisc(_ sample: Sample) {
    guard sample.radius > 0 else { return }
    shape.move(to: (sample.position + [sample.radius, 0]).cgPoint)
    shape.addArc(
      center: sample.position.cgPoint, radius: sample.radius, startAngle: 0, endAngle: 2 * .pi, clockwise: false)
    shape.closeSubpath()
  }
}
