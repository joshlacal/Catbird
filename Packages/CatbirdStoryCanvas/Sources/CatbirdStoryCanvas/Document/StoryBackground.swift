import simd

/// What fills the canvas behind every layer. A background is always opaque,
/// so a story never shows whatever happens to be behind it.
public enum StoryBackground: Equatable, Sendable {
  case solid(StoryColor)
  case gradient(StoryGradient)

  /// A gradient from the average color at the top of a photo to the average
  /// at the bottom. It fills the space around a photo that isn't 9:16.
  public static func matching(_ photo: StoryPhoto) -> StoryBackground? {
    guard let edges = ImageDecoder.edgeColors(of: photo.data) else { return nil }
    return .gradient(StoryGradient(from: edges.top, to: edges.bottom))
  }
}

public struct StoryGradient: Equatable, Sendable {
  public enum Shape: Equatable, Sendable {
    /// Runs between two points.
    case linear(start: SIMD2<Double>, end: SIMD2<Double>)
    /// Grows from a center. The radius is a fraction of the canvas width.
    case radial(center: SIMD2<Double>, radius: Double)
    /// Turns once around a center, clockwise from the right.
    case angular(center: SIMD2<Double>)
  }

  public struct Stop: Equatable, Sendable {
    public let color: StoryColor
    public let position: Double

    public init(color: StoryColor, position: Double) {
      self.color = color
      self.position = position.isNaN ? 0 : min(1, max(0, position))
    }
  }

  /// The shader reads a fixed number of stops.
  public static let maximumStops = 8

  /// Points are fractions of the canvas, from [0, 0] at the top left to [1, 1].
  public let shape: Shape
  public let stops: [Stop]

  /// Sorts the stops by position and keeps the first ``maximumStops``.
  public init(shape: Shape, stops: [Stop]) {
    self.shape = shape
    self.stops = Array(stops.sorted { $0.position < $1.position }.prefix(Self.maximumStops))
  }

  public init(from top: StoryColor, to bottom: StoryColor) {
    self.init(
      shape: .linear(start: [0.5, 0], end: [0.5, 1]),
      stops: [Stop(color: top, position: 0), Stop(color: bottom, position: 1)])
  }
}
