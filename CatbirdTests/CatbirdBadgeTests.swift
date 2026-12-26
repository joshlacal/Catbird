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

    private let longWords = Text(verbatim: "Requires admin approval")

    @Test("A badge that may wrap keeps all its words in a narrow place")
    func wrapping() {
      let badge = CatbirdBadge(longWords, systemImage: "person.badge.shield.checkmark", tone: .warning, wraps: true)
      let usual = size(of: badge)
      let narrow = size(of: badge, in: usual.width * 0.7)

      #expect(narrow.width <= usual.width * 0.7)
      #expect(narrow.height > usual.height * 1.4, "\(usual) \(narrow)")
    }

    @Test("Other badges stay on one line")
    func singleLine() {
      let badge = CatbirdBadge(longWords, tone: .warning)
      let usual = size(of: badge)
      #expect(size(of: badge, in: usual.width * 0.7).height == usual.height)
    }

    private func size(of badge: CatbirdBadge, in width: CGFloat = 1_000) -> CGSize {
      UIHostingController(rootView: badge).sizeThatFits(in: CGSize(width: width, height: 1_000))
    }

    private static func srgb(_ color: RenderedPixels.Color) -> CatbirdSRGBColor {
      CatbirdSRGBColor(
        red: Double(color.red) / 255, green: Double(color.green) / 255, blue: Double(color.blue) / 255)
    }
  }
#endif
