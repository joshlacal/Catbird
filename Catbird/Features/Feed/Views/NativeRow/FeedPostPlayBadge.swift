#if os(iOS)
  import UIKit

  /// The play glyph over a playable link's thumbnail: the UIKit twin of `thumbnailPlayBadge` in
  /// `ExternalEmbedView`, with the same surfaces as `catbirdGlass`. It is a picture; the card under it
  /// takes the tap and speaks for it.
  @MainActor
  final class FeedPostPlayBadge: UIButton {
    private struct Appearance: Equatable {
      let surface: FeedPostMuteButton.Surface
      let font: UIFont
      let colors: NativeFeedRowCardColors
    }

    private var applied: Appearance?
    // periphery:ignore - held only to keep the backdrop observation alive.
    private var transparencyObserver: CatbirdUIKitBackdropObserver?

    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      isAccessibilityElement = false
      transparencyObserver = CatbirdUIKitBackdropObserver { [weak self] in
        guard let self, let applied = self.applied else { return }
        self.apply(font: applied.font, colors: applied.colors)
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func frame(inThumbnail bounds: CGRect) -> CGRect {
      let side = FeedRowMetrics.externalPlayBadgeSide
      return CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
    }

    /// Redraws only when something it shows has changed, so a reused row costs nothing here.
    func apply(font: UIFont, colors: NativeFeedRowCardColors) {
      let next = Appearance(
        surface: FeedPostMuteButton.surface(
          isTrueBlack: colors.usesOpaqueMediaControls,
          reduceTransparency: UIAccessibility.isReduceTransparencyEnabled),
        font: font,
        colors: colors)
      guard next != applied else { return }
      applied = next

      var configuration = Self.configuration(for: next.surface, colors: colors)
      configuration.image = NativeRowSymbolCache.image(systemName: "play.fill", font: font)
      // Glass buttons draw symbols at the large scale unless told otherwise.
      configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(font: font, scale: .medium)
      configuration.baseForegroundColor = colors.text
      configuration.contentInsets = .zero
      configuration.cornerStyle = .capsule
      self.configuration = configuration
    }

    private static func configuration(
      for surface: FeedPostMuteButton.Surface,
      colors: NativeFeedRowCardColors
    ) -> UIButton.Configuration {
      if surface == .glass, #available(iOS 26.0, *) {
        return .glass()
      }
      var configuration = UIButton.Configuration.plain()
      if surface == .opaque {
        configuration.background.backgroundColor = colors.elevatedSurface
      } else {
        configuration.background.visualEffect = CatbirdUIKitBackdrop.blurEffect(style: .systemMaterial)
      }
      configuration.background.strokeColor = colors.prominentBorder
      configuration.background.strokeWidth = colors.cardBorderWidth
      return configuration
    }
  }
#endif
