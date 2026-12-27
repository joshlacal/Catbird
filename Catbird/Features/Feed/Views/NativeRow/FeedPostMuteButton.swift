#if os(iOS)
  import UIKit

  /// The mute control on a native feed row's video: the UIKit twin of `MuteButton` in
  /// `ModernVideoPlayerView`, so both players show the same small dark Liquid Glass circle.
  ///
  /// Follows `CatbirdIconButton(size: .sm, style: .glass)`: glass on iOS 26, a blur before that, and
  /// an opaque circle under Reduce Transparency or in True Black. The frame is the visible circle;
  /// touches count anywhere in the 44pt square around it.
  @MainActor
  final class FeedPostMuteButton: UIButton {
    /// The surface behind the glyph.
    enum Surface: Equatable {
      case glass
      case blur
      case opaque
    }

    private struct Appearance: Equatable {
      let isMuted: Bool
      let surface: Surface
      let scale: CGFloat
      let colors: NativeFeedRowCardColors
    }

    /// Matches the `.sm` glyph of `CatbirdIconButton`.
    private static let glyphPointSize = CatbirdButtonSize.sm.iconGlyphSize
    private static let maximumScale: CGFloat = 1.5

    private var applied: Appearance?
    private var transparencyObserver: CatbirdUIKitBackdropObserver?

    private(set) var surface: Surface = .opaque

    override init(frame: CGRect) {
      super.init(frame: frame)
      // Media chrome stays dark whatever the app's appearance.
      overrideUserInterfaceStyle = .dark
      transparencyObserver = CatbirdUIKitBackdropObserver { [weak self] in
        self?.refresh()
      }
      registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (button: Self, _) in
        button.refresh()
        button.superview?.setNeedsLayout()
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Diameter of the visible circle, which grows with Dynamic Type as the SwiftUI button does.
    var diameter: CGFloat { (ControlHeight.sm * scale).rounded() }

    /// Bottom trailing corner of the video, centred in the same 44pt square and the same distance
    /// from the edges as the button in `ModernVideoPlayerView`.
    func frame(inVideo bounds: CGRect) -> CGRect {
      let diameter = diameter
      let hitSide = max(ControlHeight.minHitTarget, diameter)
      let inset = Space.lg + (hitSide - diameter) / 2
      return CGRect(
        x: max(bounds.minX, bounds.maxX - inset - diameter),
        y: max(bounds.minY, bounds.maxY - inset - diameter),
        width: diameter,
        height: diameter)
    }

    /// Redraws only when something it shows has changed, so a reused row costs nothing here.
    func apply(isMuted: Bool, colors: NativeFeedRowCardColors) {
      let next = Appearance(
        isMuted: isMuted,
        surface: Self.surface(
          isTrueBlack: colors.usesOpaqueMediaControls,
          reduceTransparency: UIAccessibility.isReduceTransparencyEnabled),
        scale: scale,
        colors: colors)
      guard next != applied else { return }
      applied = next
      surface = next.surface

      var configuration = Self.configuration(for: next.surface, colors: colors)
      configuration.image = NativeRowSymbolCache.image(
        systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
        pointSize: Self.glyphPointSize * next.scale,
        weight: .semibold)
      // Glass buttons draw symbols at the large scale unless told otherwise.
      configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
        pointSize: Self.glyphPointSize * next.scale, weight: .semibold, scale: .medium)
      configuration.baseForegroundColor = colors.mediaBadgeForeground
      configuration.contentInsets = .zero
      configuration.cornerStyle = .capsule
      self.configuration = configuration
    }

    static func surface(isTrueBlack: Bool, reduceTransparency: Bool) -> Surface {
      if isTrueBlack || reduceTransparency { return .opaque }
      #if compiler(>=6.2)
        if #available(iOS 26.0, *) { return .glass }
      #endif
      return .blur
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      let outset = max(0, (ControlHeight.minHitTarget - bounds.width) / 2)
      return bounds.insetBy(dx: -outset, dy: -outset).contains(point)
    }

    private var scale: CGFloat {
      let scaled = UIFontMetrics(forTextStyle: .body).scaledValue(for: 1, compatibleWith: traitCollection)
      return min(scaled, Self.maximumScale)
    }

    private func refresh() {
      guard let applied else { return }
      apply(isMuted: applied.isMuted, colors: applied.colors)
    }

    private static func configuration(
      for surface: Surface,
      colors: NativeFeedRowCardColors
    ) -> UIButton.Configuration {
      #if compiler(>=6.2)
        if surface == .glass, #available(iOS 26.0, *) {
          return .glass()
        }
      #endif
      var configuration = UIButton.Configuration.plain()
      if surface == .opaque {
        configuration.background.backgroundColor = colors.mediaControlSurface
      } else {
        configuration.background.visualEffect = CatbirdUIKitBackdrop.blurEffect(style: .systemMaterialDark)
      }
      configuration.background.strokeColor = colors.mediaControlBorder
      configuration.background.strokeWidth = colors.cardBorderWidth
      return configuration
    }
  }
#endif
