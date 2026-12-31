#if canImport(SwiftUI)
  import SwiftUI

  // MARK: - Spacing (4pt Grid)

  /// 4pt widget spacing scale mirroring `Space` in the main app.
  public enum SharedWidgetSpacing: Sendable {
    public static let hairline: CGFloat = 2
    // swiftlint:disable identifier_name - -- reason: Standard 4pt spacing scale tokens (xs/sm/md/lg/xl) (#707)
    public static let xs: CGFloat = 4
    public static let sm: CGFloat = 8
    public static let md: CGFloat = 12
    public static let lg: CGFloat = 16
    public static let xl: CGFloat = 20
    // swiftlint:enable identifier_name
    public static let xxl: CGFloat = 24
  }

  // MARK: - Corner Radius (Continuous)

  /// Continuous corner radius scale mirroring `Radius` in the main app.
  public enum SharedWidgetRadius: CGFloat, CaseIterable, Sendable {
    // swiftlint:disable identifier_name - -- reason: Standard corner radius scale tokens (xs/sm/md/lg) (#707)
    case xs = 4
    case sm = 8
    case md = 12
    case lg = 16
    // swiftlint:enable identifier_name

    public var value: CGFloat { rawValue }

    public var shape: RoundedRectangle {
      RoundedRectangle(cornerRadius: rawValue, style: .continuous)
    }

    public static var capsule: Capsule {
      Capsule(style: .continuous)
    }
  }

  extension View {
    /// Clips the view to a continuous rounded rectangle from `SharedWidgetRadius`.
    public func widgetClip(_ radius: SharedWidgetRadius) -> some View {
      clipShape(radius.shape)
    }
  }

  // MARK: - Clamped Dynamic Type Typography

  /// Applies a Dynamic Type scaled system font clamped to `maxSize` for compact widget frames.
  public struct ClampedScaledFontModifier: ViewModifier {
    @ScaledMetric private var scaledSize: CGFloat
    private let maxSize: CGFloat
    private let weight: Font.Weight
    private let design: Font.Design
    private let usesLowercaseSmallCaps: Bool

    public init(
      baseSize: CGFloat,
      maxSize: CGFloat,
      relativeTo textStyle: Font.TextStyle,
      weight: Font.Weight = .regular,
      design: Font.Design = .default,
      usesLowercaseSmallCaps: Bool = false
    ) {
      self._scaledSize = ScaledMetric(wrappedValue: baseSize, relativeTo: textStyle)
      self.maxSize = maxSize
      self.weight = weight
      self.design = design
      self.usesLowercaseSmallCaps = usesLowercaseSmallCaps
    }

    public func body(content: Content) -> some View {
      let resolved = Font.system(size: min(scaledSize, maxSize), weight: weight, design: design)
      content.font(usesLowercaseSmallCaps ? resolved.lowercaseSmallCaps() : resolved)
    }
  }
#endif
