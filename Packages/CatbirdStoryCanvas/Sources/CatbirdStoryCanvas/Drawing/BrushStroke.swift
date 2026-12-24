// The outline is an immutable copy, so sharing it between threads is safe.
@preconcurrency import CoreGraphics
import Foundation
import simd

public enum BrushError: Error, Equatable {
  /// A point, time or pressure isn't usable, or time runs backward.
  case invalidSample
  /// The stroke has more points than one stroke may hold.
  case tooLong
}

/// A finished line of ink. The live preview and the export draw the same
/// outline, so what someone sees while drawing is what others get.
public struct BrushStroke: Identifiable, Equatable, Sendable {
  public static let maximumSamples = 16_384

  public let id: UUID
  public let brush: Brush
  let path: StrokePath
  /// Width at even distances along the path, as fractions of the brush width.
  let widths: [Double]
  let outline: CGPath
  let inkBounds: CanvasRect

  /// - Parameter pixelsPerUnit: How many screen pixels one canvas unit covers.
  ///   It keeps smoothing and speed the same to the hand at every view size.
  public init(_ samples: [BrushSample], brush: Brush, pixelsPerUnit: Double = 1) throws {
    guard pixelsPerUnit.isFinite, pixelsPerUnit > 0, !samples.isEmpty else { throw BrushError.invalidSample }
    guard samples.count <= Self.maximumSamples else { throw BrushError.tooLong }
    let pixel = min(1024, max(0.0001, 1 / pixelsPerUnit))
    var kept = try Self.validated(samples, pixel: pixel)
    let isDot = kept.count == 1
    if isDot {
      let start = kept[0]
      let nudge = SIMD2(min(0.02 * pixel, brush.width / 500), 0)
      kept.append(BrushSample(start.point + nudge, time: start.time, pressure: start.pressure))
    }
    let strength = brush.smoothing
    let smooth = Self.smoothed(kept.map(\.point), strength: strength, pixel: pixel)
    let tolerance = pixel * (0.14 + 1.6 * strength * strength)
    path = StrokePath(fitting: smooth, tolerance: tolerance, smoothing: strength)
    widths = isDot ? [] : Self.widths(kept, brush: brush, pixelsPerUnit: pixelsPerUnit)
    outline = StrokeOutline.path(path, width: brush.width, factors: widths, cap: isDot ? .round : brush.cap)
    inkBounds = CanvasRect(outline.boundingBoxOfPath)
    id = UUID()
    self.brush = brush
  }

  /// A stroke never changes, so its id stands for its content.
  public static func == (lhs: BrushStroke, rhs: BrushStroke) -> Bool { lhs.id == rhs.id }

  func contains(_ point: SIMD2<Double>, tolerance: Double) -> Bool {
    if outline.contains(point.cgPoint) { return true }
    let line = path.flattened()
    return zip(line, line.dropFirst()).contains { start, end in
      let span = end - start
      let along = simd_dot(point - start, span) / max(1e-12, simd_length_squared(span))
      return simd_distance(point, start + span * min(1, max(0, along))) <= tolerance
    }
  }

  private static func validated(_ samples: [BrushSample], pixel: Double) throws -> [BrushSample] {
    var kept: [BrushSample] = []
    for sample in samples {
      guard abs(sample.point.x) < 1e6, abs(sample.point.y) < 1e6, sample.time.isFinite,
        sample.pressure?.isFinite != false
      else { throw BrushError.invalidSample }
      if let last = kept.last {
        guard last.time <= sample.time else { throw BrushError.invalidSample }
        if simd_distance(sample.point, last.point) < pixel * 0.16 { continue }
      }
      kept.append(sample)
    }
    return kept
  }

  private static func smoothed(_ input: [SIMD2<Double>], strength: Double, pixel: Double) -> [SIMD2<Double>] {
    guard strength > 0, input.count > 2 else { return input }
    var result = input
    for _ in 0..<2 {
      let previous = result
      for index in 1..<(input.count - 1) {
        let average = (previous[index - 1] + previous[index + 1]) * 0.5
        let delta = average - previous[index]
        // Limit the move, so a sharp corner in sparse input stays sharp.
        let limit = pixel * strength * 1.75 / max(1e-10, simd_length(delta))
        result[index] += delta * min(strength * 0.52, limit)
      }
    }
    return result
  }

  /// Samples the width by distance traveled, not by event. Otherwise a slow
  /// start, which sends many events, would take over the whole line.
  private static func widths(_ samples: [BrushSample], brush: Brush, pixelsPerUnit: Double) -> [Double] {
    guard brush.response != .uniform else { return [] }
    let values = signals(samples, brush: brush, pixelsPerUnit: pixelsPerUnit)
    let lengths = StrokePath.lengths(samples.map(\.point))
    let total = lengths[lengths.count - 1]
    let count = min(4096, max(32, samples.count, Int(min(4096, ceil(total * pixelsPerUnit / 3)))))
    var edge = 1
    return (0..<count).map { index in
      let position = Double(index) / Double(count - 1)
      let distance = position * total
      while edge < samples.count - 1 && lengths[edge] < distance { edge += 1 }
      let part = (distance - lengths[edge - 1]) / max(1e-10, lengths[edge] - lengths[edge - 1])
      let value = values[edge - 1] + (values[edge] - values[edge - 1]) * part
      let start = brush.taperIn > 0 ? position / brush.taperIn : 1
      let end = brush.taperOut > 0 ? (1 - position) / brush.taperOut : 1
      return min(1, max(0, value)) * min(1, start, end)
    }
  }

  private static func signals(_ samples: [BrushSample], brush: Brush, pixelsPerUnit: Double) -> [Double] {
    let last = samples.count - 1
    let nib = SIMD2(cos(Brush.nibAngle), sin(Brush.nibAngle))
    var values = samples.indices.map { index in
      let before = samples[max(0, index - 1)]
      let after = samples[min(last, index + 1)]
      let delta = after.point - before.point
      let signal: Double
      if brush.response == .nib {
        signal = abs(delta.x * nib.y - delta.y * nib.x) / max(1e-12, simd_length(delta))
      } else if let pressure = samples[index].pressure {
        signal = min(1, max(0, pressure))
      } else {
        let speed = simd_length(delta) * pixelsPerUnit / max(1 / 240.0, after.time - before.time)
        signal = 1 / (1 + pow(speed / 550, 1.5))
      }
      return brush.minimum + (1 - brush.minimum) * pow(min(1, signal), Brush.gamma)
    }
    let raw = values
    for index in 1..<max(1, last) {
      let average = (raw[index - 1] + raw[index + 1]) / 2
      values[index] += (average - raw[index]) * (brush.smoothing / 2)
    }
    return values
  }
}
