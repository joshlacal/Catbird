import CoreGraphics
import simd

/// The center line of a stroke: points joined by straight lines or cubic curves.
struct StrokePath: Equatable, Sendable {
  struct Knot: Equatable, Sendable {
    let anchor: SIMD2<Double>
    var handleIn: SIMD2<Double>?
    var handleOut: SIMD2<Double>?
  }

  let knots: [Knot]

  /// Keeps the few points that matter within `tolerance` and draws a smooth
  /// line through them. Every point that's left out is within `tolerance` of
  /// the straight line between its neighbors, so the curve may leave that line
  /// only about as far. That rounds a real curve fully and keeps the sides of
  /// a sharp corner straight.
  init(fitting points: [SIMD2<Double>], tolerance: Double, smoothing: Double) {
    let kept = Self.simplified(points, tolerance: tolerance).map { points[$0] }
    knots = kept.indices.map { index in
      let anchor = kept[index]
      guard smoothing > 0, index > 0, index < kept.count - 1 else { return Knot(anchor: anchor) }
      let before = anchor - kept[index - 1]
      let after = kept[index + 1] - anchor
      let lengths = SIMD2(simd_length(before), simd_length(after))
      guard lengths.min() > 1e-10 else { return Knot(anchor: anchor) }
      let forward = before / lengths.x + after / lengths.y
      // The line turns straight back here, so there is no direction to round.
      guard simd_length_squared(forward) > 1e-10 else { return Knot(anchor: anchor) }
      let direction = simd_normalize(forward)
      func reach(_ side: SIMD2<Double>, _ length: Double) -> Double {
        let sideways = abs(simd_cross(direction, side / length).z)
        return min(length * smoothing / 3, 2 * tolerance / max(1e-12, sideways))
      }
      return Knot(
        anchor: anchor,
        handleIn: anchor - direction * reach(before, lengths.x),
        handleOut: anchor + direction * reach(after, lengths.y))
    }
  }

  var cgPath: CGPath {
    let path = CGMutablePath()
    path.move(to: knots[0].anchor.cgPoint)
    for (start, end) in zip(knots, knots.dropFirst()) {
      if start.handleOut == nil && end.handleIn == nil {
        path.addLine(to: end.anchor.cgPoint)
      } else {
        path.addCurve(
          to: end.anchor.cgPoint,
          control1: (start.handleOut ?? start.anchor).cgPoint,
          control2: (end.handleIn ?? end.anchor).cgPoint)
      }
    }
    return path
  }

  /// The curve as short straight segments, no further from it than `tolerance`.
  func flattened(tolerance: Double = 0.12) -> [SIMD2<Double>] {
    var result = [knots[0].anchor]
    for (start, end) in zip(knots, knots.dropFirst()) {
      if start.handleOut == nil && end.handleIn == nil {
        result.append(end.anchor)
      } else {
        let curve = Cubic(
          start: start.anchor, first: start.handleOut ?? start.anchor,
          second: end.handleIn ?? end.anchor, end: end.anchor)
        curve.flatten(tolerance: tolerance, depth: 0, into: &result)
      }
    }
    return result
  }

  /// Distance from the start to each point.
  static func lengths(_ points: [SIMD2<Double>]) -> [Double] {
    var total = 0.0
    var result = [0.0]
    result.reserveCapacity(points.count)
    for (start, end) in zip(points, points.dropFirst()) {
      total += simd_distance(start, end)
      result.append(total)
    }
    return result
  }

  /// Ramer, Douglas and Peucker's line simplification, without recursion.
  private static func simplified(_ points: [SIMD2<Double>], tolerance: Double) -> [Int] {
    guard points.count > 2 else { return Array(points.indices) }
    var selected: Set = [0, points.count - 1]
    var stack = [(first: 0, last: points.count - 1)]
    while let (first, last) = stack.popLast() {
      guard last > first + 1 else { continue }
      let start = points[first]
      let span = points[last] - start
      let length = max(1e-16, simd_length_squared(span))
      var farthest = tolerance * tolerance
      var split: Int?
      for index in (first + 1)..<last {
        let along = min(1, max(0, simd_dot(points[index] - start, span) / length))
        let distance = simd_distance_squared(points[index], start + along * span)
        if distance > farthest {
          farthest = distance
          split = index
        }
      }
      if let split {
        selected.insert(split)
        stack.append((first, split))
        stack.append((split, last))
      }
    }
    return selected.sorted()
  }
}

private struct Cubic {
  let start: SIMD2<Double>
  let first: SIMD2<Double>
  let second: SIMD2<Double>
  let end: SIMD2<Double>

  /// How far the control points are from the straight line between the ends.
  private var flatness: Double {
    let span = end - start
    let length = simd_length(span)
    guard length > 1e-6 else { return max(simd_distance(first, start), simd_distance(second, start)) }
    let normal = SIMD2(-span.y, span.x) / length
    return max(abs(simd_dot(first - start, normal)), abs(simd_dot(second - start, normal)))
  }

  func flatten(tolerance: Double, depth: Int, into result: inout [SIMD2<Double>]) {
    if flatness <= tolerance || depth >= 10 {
      result.append(end)
      return
    }
    let left = (start + first) * 0.5
    let middle = (first + second) * 0.5
    let right = (second + end) * 0.5
    let leftInner = (left + middle) * 0.5
    let rightInner = (middle + right) * 0.5
    let split = (leftInner + rightInner) * 0.5
    Cubic(start: start, first: left, second: leftInner, end: split)
      .flatten(tolerance: tolerance, depth: depth + 1, into: &result)
    Cubic(start: split, first: rightInner, second: right, end: end)
      .flatten(tolerance: tolerance, depth: depth + 1, into: &result)
  }
}
