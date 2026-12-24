import simd

/// One touch or pencil event. Positions are in canvas units, time is in
/// seconds. Pressure runs from 0 to 1, or is nil when the device has none.
public struct BrushSample: Equatable, Sendable {
  public let point: SIMD2<Double>
  public let time: Double
  public let pressure: Double?

  public init(_ point: SIMD2<Double>, time: Double, pressure: Double? = nil) {
    self.point = point
    self.time = time
    self.pressure = pressure
  }
}

/// How a pen turns movement into ink.
public struct Brush: Equatable, Hashable, Sendable {
  public enum Preset: CaseIterable, Hashable, Sendable {
    /// Swells with pressure, or with slow movement when there is no pressure.
    case ink
    /// A thin line of constant width.
    case fineliner
    /// A wide, see-through line.
    case marker
    /// A flat nib held at an angle.
    case lettering
  }

  enum Response: Hashable, Sendable {
    case pressure, uniform, nib
  }

  enum Cap: Hashable, Sendable {
    case butt, round, square
  }

  public static let widths = 2.0...240.0

  public let preset: Preset
  public let color: StoryColor
  public let width: Double
  let response: Response
  let minimum: Double
  let smoothing: Double
  let taperIn: Double
  let taperOut: Double
  let cap: Cap

  static let gamma = 1.1
  static let nibAngle = 36.0 * .pi / 180

  /// `width` defaults to the preset's own. The marker keeps the hue it's
  /// given and sets its own transparency.
  public init(_ preset: Preset, color: StoryColor, width: Double? = nil) {
    let standard: Double
    var ink = color.withAlpha(1)
    switch preset {
    case .ink:
      standard = 18
      (response, minimum, smoothing) = (.pressure, 0.18, 0.68)
      (taperIn, taperOut, cap) = (0.04, 0.12, .round)
    case .fineliner:
      standard = 6
      (response, minimum, smoothing) = (.uniform, 1, 0.5)
      (taperIn, taperOut, cap) = (0, 0, .round)
    case .marker:
      standard = 46
      ink = color.withAlpha(0.5)
      (response, minimum, smoothing) = (.uniform, 1, 0.68)
      (taperIn, taperOut, cap) = (0, 0, .square)
    case .lettering:
      standard = 32
      (response, minimum, smoothing) = (.nib, 0.1, 0.86)
      (taperIn, taperOut, cap) = (0, 0, .butt)
    }
    self.preset = preset
    self.color = ink
    let requested = width ?? standard
    self.width = requested.isNaN ? standard : min(Self.widths.upperBound, max(Self.widths.lowerBound, requested))
  }
}
