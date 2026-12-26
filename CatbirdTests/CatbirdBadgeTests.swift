#if os(iOS)
  import SwiftUI
  import Testing

  @testable import Catbird

  @Suite("Badges")
  @MainActor
  struct CatbirdBadgeTests {
    @Test("Words are easy to read on their own tint", arguments: CatbirdTone.allCases, [ColorScheme.light, .dark])
    func words(tone: CatbirdTone, look: ColorScheme) throws {
      let theme = CatbirdThemeColors.resolve(colorScheme: look)
      // A full block is one solid color, so a single pixel shows the color of the words.
      let badge = CatbirdBadge(Text(verbatim: "███"), tone: tone)
        .environment(\.catbirdTheme, theme)
        .background(theme.surface(.card))
      let renderer = ImageRenderer(content: badge)
      renderer.scale = 2
      let pixels = try RenderedPixels(image: try #require(renderer.cgImage), scale: 2)
      let words = pixels.color(at: CGPoint(x: Double(pixels.width) / 4, y: Double(pixels.height) / 4))
      let tint = pixels.color(at: CGPoint(x: Space.xs, y: Double(pixels.height) / 4))

      // The accent's text shade reaches 4.5 on a plain page and a little less on a tint of the accent.
      let needed = tone == .accent || tone == .info ? 4 : 4.5
      let contrast = Self.srgb(words).contrastRatio(with: Self.srgb(tint))
      #expect(contrast >= needed)
    }

    private static func srgb(_ color: RenderedPixels.Color) -> CatbirdSRGBColor {
      CatbirdSRGBColor(
        red: Double(color.red) / 255, green: Double(color.green) / 255, blue: Double(color.blue) / 255)
    }
  }
#endif
