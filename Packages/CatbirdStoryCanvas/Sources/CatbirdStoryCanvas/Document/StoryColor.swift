import CoreGraphics
import simd

/// An sRGB color with components from 0 to 1.
public struct StoryColor: Equatable, Hashable, Sendable {
  public let components: SIMD4<Float>

  /// Components outside 0 to 1 are clamped. A component that isn't a number becomes 0.
  public init(red: Float, green: Float, blue: Float, alpha: Float = 1) {
    var values = SIMD4(red, green, blue, alpha)
    for index in 0..<4 {
      values[index] = values[index].isNaN ? 0 : min(1, max(0, values[index]))
    }
    components = values
  }

  public static let white = StoryColor(red: 1, green: 1, blue: 1)
  public static let black = StoryColor(red: 0, green: 0, blue: 0)

  public func withAlpha(_ alpha: Float) -> StoryColor {
    StoryColor(red: components.x, green: components.y, blue: components.z, alpha: alpha)
  }

  /// For drawing swatches in the color that the canvas will use.
  public var cgColor: CGColor {
    CGColor(
      srgbRed: CGFloat(components.x), green: CGFloat(components.y),
      blue: CGFloat(components.z), alpha: CGFloat(components.w))
  }
}
