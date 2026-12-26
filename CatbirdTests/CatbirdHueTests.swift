import SwiftUI
import Testing

@testable import Catbird

#if os(iOS)
  import UIKit
#endif

/// The supporting palette has to stay readable in every appearance, and its cinnamon has to keep
/// meaning "new".
@Suite("Supporting palette")
struct CatbirdHueTests {
  struct Appearance: CustomTestStringConvertible, Sendable {
    let name: String
    let scheme: ColorScheme
    let darkMode: ThemeManager.DarkThemeMode
    let isHighContrast: Bool

    var testDescription: String { name + (isHighContrast ? " with more contrast" : "") }
    var theme: CatbirdThemeColors {
      CatbirdThemeColors.resolve(
        colorScheme: scheme, darkThemeMode: darkMode, accent: .catbird, isHighContrast: isHighContrast)
    }

    static let all: [Appearance] = [false, true].flatMap { isHighContrast in
      [
        Appearance(name: "Light", scheme: .light, darkMode: .dim, isHighContrast: isHighContrast),
        Appearance(name: "Dim", scheme: .dark, darkMode: .dim, isHighContrast: isHighContrast),
        Appearance(name: "True Black", scheme: .dark, darkMode: .black, isHighContrast: isHighContrast)
      ]
    }
  }

  @Test("A white symbol is clear on every solid tile", arguments: CatbirdHue.allCases)
  func whiteOnFill(hue: CatbirdHue) {
    let fill = hue.colors(isDark: false, isHighContrast: false).fillSRGB
    #expect(CatbirdSRGBColor.pureWhite.contrastRatio(with: fill) >= 3)
  }

  @Test("Ink is readable as small text on every surface", arguments: Appearance.all)
  func inkOnSurfaces(appearance: Appearance) {
    let theme = appearance.theme
    for hue in CatbirdHue.allCases {
      for surface in [CatbirdSurface.canvas, .card, .elevated, .grouped] {
        let ratio = theme.hue(hue).inkSRGB.contrastRatio(with: theme.surfaceSRGB(surface))
        #expect(ratio >= 4.5, "\(hue) on \(surface)")
      }
    }
  }

  @Test("A mark's symbol is clear on its own wash", arguments: Appearance.all)
  func inkOnWash(appearance: Appearance) {
    let theme = appearance.theme
    for hue in CatbirdHue.allCases {
      let colors = theme.hue(hue)
      let tint = theme.isDark ? colors.inkSRGB : colors.fillSRGB
      for surface in [CatbirdSurface.canvas, .card, .elevated, .grouped] {
        let wash = theme.surfaceSRGB(surface)
          .blended(with: tint, by: CatbirdHueColors.washOpacity(isDark: theme.isDark))
        #expect(colors.inkSRGB.contrastRatio(with: wash) >= 3, "\(hue) on \(surface)")
      }
    }
  }

  @Test("The mark for something new stands out on every surface", arguments: Appearance.all)
  func newMark(appearance: Appearance) {
    let theme = appearance.theme
    let cinnamon = theme.hue(.cinnamon)
    let mark = theme.isDark ? cinnamon.inkSRGB : cinnamon.fillSRGB
    #expect(theme.newMark == mark.swiftUIColor)
    for surface in [CatbirdSurface.canvas, .card, .elevated, .grouped] {
      #expect(mark.contrastRatio(with: theme.surfaceSRGB(surface)) >= 3, "on \(surface)")
    }
  }

  @Test("Cinnamon means new, so nothing else borrows it")
  func cinnamonIsReserved() {
    for type in NotificationType.allCases {
      #expect(type.hue != .cinnamon, "\(type)")
    }
    let settings = SettingsIconFamily.allCases.filter { $0.hue == .cinnamon }
    #expect(settings == [.notifications])
    let topics = [
      "culture", "entertainment", "pop-culture", "music", "politics", "news", "world", "health", "sports",
      "video-games", "gaming", "science", "tech", "weather", "business", "economy", "other", "something-else"
    ]
    for topic in topics {
      #expect(TrendingTopicCategoryStyle.hue(for: topic) != .cinnamon, "\(topic)")
    }
  }

  @Test("White digits read on an unread count, and the count stands out on every canvas", arguments: Appearance.all)
  func unreadCounts(appearance: Appearance) {
    #expect(CatbirdHue.newCountSRGB.contrastRatio(with: .pureWhite) >= 4.5)
    #expect(CatbirdHue.newCountSRGB.contrastRatio(with: appearance.theme.surfaceSRGB(.canvas)) >= 3)
  }

  #if os(iOS)
    @Test("UIKit rows use the same ink and wash as SwiftUI", arguments: Appearance.all)
    func uiKitMatches(appearance: Appearance) {
      let theme = appearance.theme
      let traits = UITraitCollection {
        $0.userInterfaceStyle = theme.isDark ? .dark : .light
        $0.accessibilityContrast = theme.isHighContrast ? .high : .normal
      }
      for hue in CatbirdHue.allCases {
        #expect(hue.uiInk.resolvedColor(with: traits) == UIColor(theme.hue(hue).ink).resolvedColor(with: traits))
        #expect(hue.uiWash.resolvedColor(with: traits) == UIColor(theme.hue(hue).wash).resolvedColor(with: traits))
      }
    }
  #endif
}
