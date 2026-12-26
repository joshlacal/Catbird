import CatbirdBrand
import Foundation
import SwiftUI
import Testing
#if os(iOS)
import CoreText
import UIKit
#endif
@testable import Catbird

@Suite("Brand token parity and WCAG contrast")
@MainActor
struct BrandTokenParityTests {
  private struct AppearanceMode: Sendable {
    let name: String
    let colorScheme: ColorScheme
    let darkThemeMode: ThemeManager.DarkThemeMode
  }

  private static let modes: [AppearanceMode] = [
    AppearanceMode(name: "light", colorScheme: .light, darkThemeMode: .dim),
    AppearanceMode(name: "dim", colorScheme: .dark, darkThemeMode: .dim),
    AppearanceMode(name: "trueBlack", colorScheme: .dark, darkThemeMode: .black)
  ]

  // MARK: - Brand.color Surface Parity

  @Test("Dim surfaces and text match Brand.color.dim exactly")
  func dimSurfacesMatchBrand() {
    let dim = Brand.color.dim
    let resolved = CatbirdThemeColors.resolve(
      colorScheme: .dark,
      darkThemeMode: .dim,
      accent: .catbird,
      isHighContrast: false
    )

    #expect(resolved.isDim)
    #expect(!resolved.isTrueBlack)
    #expect(resolved.surfaceSRGB(.canvas).hexString == dim.background.uppercased())
    #expect(resolved.surfaceSRGB(.grouped).hexString == dim.background.uppercased())
    #expect(resolved.surfaceSRGB(.card).hexString == dim.surface.uppercased())
    #expect(resolved.surfaceSRGB(.elevated).hexString == dim.surfaceContainer.uppercased())
    #expect(resolved.textSRGB(.primary).hexString == dim.onSurface.uppercased())
    #expect(resolved.textSRGB(.secondary).hexString == dim.onSurfaceVariant.uppercased())

    #if os(iOS)
    let manager = ThemeManager(fontManager: FontManager())
    manager.darkThemeMode = .dim
    let darkTraits = UITraitCollection(userInterfaceStyle: .dark)
    #expect(Self.resolvedHex(.dynamicBackground(manager, currentScheme: .dark), traits: darkTraits) == dim.background.uppercased())
    #expect(Self.resolvedHex(.dynamicGroupedBackground(manager, currentScheme: .dark), traits: darkTraits) == dim.background.uppercased())
    #expect(Self.resolvedHex(.elevatedBackground(manager, elevation: .low, currentScheme: .dark), traits: darkTraits) == dim.surface.uppercased())
    #expect(Self.resolvedHex(.dynamicGroupedRowBackground(manager, currentScheme: .dark), traits: darkTraits) == dim.surface.uppercased())
    #expect(Self.resolvedHex(.dynamicSecondaryBackground(manager, currentScheme: .dark), traits: darkTraits) == dim.surfaceContainer.uppercased())
    #expect(Self.resolvedHex(.dynamicTertiaryBackground(manager, currentScheme: .dark), traits: darkTraits) == dim.surfaceContainerHigh.uppercased())
    #expect(Self.resolvedHex(manager.dimBackgroundColor, traits: darkTraits) == dim.background.uppercased())
    #endif
  }

  @Test("True Black surfaces and text match Brand.color.trueBlack exactly")
  func trueBlackSurfacesMatchBrand() {
    let black = Brand.color.trueBlack
    let resolved = CatbirdThemeColors.resolve(
      colorScheme: .dark,
      darkThemeMode: .black,
      accent: .catbird,
      isHighContrast: false
    )

    #expect(resolved.isTrueBlack)
    #expect(!resolved.isDim)
    #expect(resolved.surfaceSRGB(.canvas).hexString == black.background.uppercased())
    #expect(resolved.surfaceSRGB(.grouped).hexString == black.background.uppercased())
    #expect(resolved.surfaceSRGB(.card).hexString == black.surface.uppercased())
    #expect(resolved.surfaceSRGB(.elevated).hexString == black.surfaceContainer.uppercased())
    #expect(resolved.textSRGB(.primary).hexString == black.onSurface.uppercased())
    #expect(resolved.textSRGB(.secondary).hexString == black.onSurfaceVariant.uppercased())
    #expect(resolved.shadowColor() == .clear)

    #if os(iOS)
    let manager = ThemeManager(fontManager: FontManager())
    manager.darkThemeMode = .black
    let darkTraits = UITraitCollection(userInterfaceStyle: .dark)
    #expect(Self.resolvedHex(.dynamicBackground(manager, currentScheme: .dark), traits: darkTraits) == black.background.uppercased())
    #expect(Self.resolvedHex(.dynamicGroupedBackground(manager, currentScheme: .dark), traits: darkTraits) == black.background.uppercased())
    #expect(Self.resolvedHex(.elevatedBackground(manager, elevation: .low, currentScheme: .dark), traits: darkTraits) == black.surface.uppercased())
    #expect(Self.resolvedHex(.dynamicGroupedRowBackground(manager, currentScheme: .dark), traits: darkTraits) == black.surface.uppercased())
    #expect(Self.resolvedHex(.dynamicSecondaryBackground(manager, currentScheme: .dark), traits: darkTraits) == black.surfaceContainer.uppercased())
    #expect(Self.resolvedHex(.dynamicTertiaryBackground(manager, currentScheme: .dark), traits: darkTraits) == black.surfaceContainerHigh.uppercased())
    #endif
  }

  @Test("Semantic colors match Brand.color.semantic")
  func semanticColorsMatchBrand() {
    let semantic = Brand.color.semantic
    for mode in Self.modes {
      let theme = CatbirdThemeColors.resolve(
        colorScheme: mode.colorScheme,
        darkThemeMode: mode.darkThemeMode,
        accent: .catbird
      )
      #expect(theme.semanticSRGB(.success).hexString == semantic.success.uppercased())
      #expect(theme.semanticSRGB(.warning).hexString == semantic.warning.uppercased())
      #expect(theme.semanticSRGB(.danger).hexString == semantic.danger.uppercased())
      #expect(theme.semanticSRGB(.encryptionShield).hexString == semantic.encryptionShield.uppercased())
    }
  }

  // MARK: - Dark-Mode Accent Resolution

  @Test("Dark mode resolves accentDark from Brand.color for all 7 palettes")
  func darkModeResolvesAccentDark() {
    let manager = ThemeManager(fontManager: FontManager())
    for accent in AccentColorOption.allCases {
      manager.currentAccentColor = accent
      let expectedDarkHex = accent.brandPalette.accentDark.uppercased()
      let resolvedDim = CatbirdThemeColors.resolve(
        themeManager: manager,
        colorScheme: .dark
      )
      #expect(
        resolvedDim.accentChromeSRGB.hexString == expectedDarkHex,
        "\(accent.rawValue): dark chrome must match Brand.color.accentDark (\(expectedDarkHex)), got \(resolvedDim.accentChromeSRGB.hexString)"
      )
      #expect(
        accent.chromeSRGB(for: .dark).hexString == expectedDarkHex,
        "\(accent.rawValue): AccentColorOption.chromeSRGB(for: .dark) must resolve accentDark"
      )
      #if os(iOS)
      let darkTraits = UITraitCollection(userInterfaceStyle: .dark)
      let dynamicDark = accent.dynamicUIColor.resolvedColor(with: darkTraits)
      #expect(
        Self.hexString(from: dynamicDark) == expectedDarkHex,
        "\(accent.rawValue): dynamicUIColor in dark traits must resolve \(expectedDarkHex)"
      )
      #endif
    }
  }

  // MARK: - Full 7 Palettes × 3 Modes WCAG AA Contrast Matrix

  @Test("All 7 accent palettes × 3 modes pass WCAG AA contrast invariants (normal & High Contrast)")
  func allPalettesAndModesMeetWCAG() {
    for mode in Self.modes {
      for accent in AccentColorOption.allCases {
        assertWCAGInvariants(accent: accent, mode: mode, isHighContrast: false)
        assertWCAGInvariants(accent: accent, mode: mode, isHighContrast: true)
      }
    }
  }

  private func assertWCAGInvariants(
    accent: AccentColorOption,
    mode: AppearanceMode,
    isHighContrast: Bool
  ) {
    let theme = CatbirdThemeColors.resolve(
      colorScheme: mode.colorScheme,
      darkThemeMode: mode.darkThemeMode,
      accent: accent,
      isHighContrast: isHighContrast
    )
    let canvas = theme.surfaceSRGB(.canvas)
    let card = theme.surfaceSRGB(.card)
    let contrastTag = isHighContrast ? "hc" : "std"
    let label = "\(accent.rawValue)/\(mode.name)/\(contrastTag)"
    let onAccentMinimum = isHighContrast ? 4.5 : 3.0

    assertContrast(theme.accentTextSRGB, on: canvas, minimum: 4.5, context: "\(label) accentText/canvas")
    assertContrast(theme.accentTextSRGB, on: card, minimum: 4.5, context: "\(label) accentText/card")
    assertContrast(theme.accentChromeSRGB, on: canvas, minimum: 3.0, context: "\(label) accentChrome/canvas")
    assertContrast(theme.accentChromeSRGB, on: card, minimum: 3.0, context: "\(label) accentChrome/card")
    assertContrast(
      theme.onAccentSRGB,
      on: theme.accentChromeSRGB,
      minimum: onAccentMinimum,
      context: "\(label) onAccent/accentChrome"
    )

    let stops = BrandGradient.srgbStops(
      for: accent,
      scheme: mode.colorScheme,
      isHighContrast: isHighContrast
    )
    assertContrast(
      theme.onAccentSRGB,
      on: stops.start,
      minimum: onAccentMinimum,
      context: "\(label) onAccent/gradientStart"
    )
    assertContrast(
      theme.onAccentSRGB,
      on: stops.end,
      minimum: onAccentMinimum,
      context: "\(label) onAccent/gradientEnd"
    )

    assertContrast(theme.textSRGB(.primary), on: canvas, minimum: 4.5, context: "\(label) primaryText/canvas")
    assertContrast(theme.textSRGB(.primary), on: card, minimum: 4.5, context: "\(label) primaryText/card")
    assertContrast(theme.textSRGB(.secondary), on: canvas, minimum: 4.5, context: "\(label) secondaryText/canvas")
    assertContrast(theme.textSRGB(.secondary), on: card, minimum: 4.5, context: "\(label) secondaryText/card")
  }

  private func assertContrast(
    _ foreground: CatbirdSRGBColor,
    on background: CatbirdSRGBColor,
    minimum: Double,
    context: String
  ) {
    let ratio = Self.wcagContrastRatio(foreground, background)
    #expect(
      ratio >= minimum,
      "\(context): \(foreground.hexString) on \(background.hexString) = \(String(format: "%.2f", ratio)):1 (< \(minimum))"
    )
  }

  // MARK: - Independent WCAG 2.1 Calculator

  private static func wcagRelativeLuminance(_ color: CatbirdSRGBColor) -> Double {
    func channel(_ value: Double) -> Double {
      value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * channel(color.red) + 0.7152 * channel(color.green) + 0.0722 * channel(color.blue)
  }

  private static func wcagContrastRatio(_ first: CatbirdSRGBColor, _ second: CatbirdSRGBColor) -> Double {
    let lighter = max(wcagRelativeLuminance(first), wcagRelativeLuminance(second))
    let darker = min(wcagRelativeLuminance(first), wcagRelativeLuminance(second))
    return (lighter + 0.05) / (darker + 0.05)
  }
}

// MARK: - White-on-Blue onAccent & Widened Inline Navigation Title Non-Regression

extension BrandTokenParityTests {
  @Test("Catbird blue resolves pure white onAccent across Light, Dim, True Black, and High Contrast")
  func catbirdBlueOnAccentIsPureWhite() {
    let rawCatbirdBlue = CatbirdSRGBColor(hex: "#5192FF")!
    #expect(
      CatbirdSRGBColor.onAccent(for: rawCatbirdBlue) == .pureWhite,
      "Catbird blue #5192FF must resolve pure white (#FFFFFF) onAccent, never dark ink"
    )

    for mode in Self.modes {
      let normal = CatbirdThemeColors.resolve(
        colorScheme: mode.colorScheme,
        darkThemeMode: mode.darkThemeMode,
        accent: .catbird,
        isHighContrast: false
      )
      #expect(
        normal.onAccentSRGB == .pureWhite,
        "catbird/\(mode.name) normal onAccent must be #FFFFFF, got \(normal.onAccentSRGB.hexString)"
      )

      let highContrast = CatbirdThemeColors.resolve(
        colorScheme: mode.colorScheme,
        darkThemeMode: mode.darkThemeMode,
        accent: .catbird,
        isHighContrast: true
      )
      #expect(
        highContrast.onAccentSRGB == .pureWhite,
        "catbird/\(mode.name) High Contrast onAccent must stay #FFFFFF, got \(highContrast.onAccentSRGB.hexString)"
      )
      #expect(
        highContrast.accentChromeSRGB.hexString == "#005EFF",
        "catbird/\(mode.name) High Contrast solid fill must deepen to #005EFF, got \(highContrast.accentChromeSRGB.hexString)"
      )
    }

    // White-ink saturated palettes keep #FFFFFF; bright pastels (< 3.0:1 vs white) keep #0B0D12.
    let whiteHexes = ["#5192FF", "#5856D6", "#3154A5", "#7490C9", "#9B72CF", "#D66091"]
    for hex in whiteHexes {
      let color = CatbirdSRGBColor(hex: hex)!
      #expect(
        CatbirdSRGBColor.onAccent(for: color) == .pureWhite,
        "\(hex) clears >= 3.0:1 with white and must resolve #FFFFFF"
      )
    }

    let darkInkPastelHexes = ["#FF955E", "#FFB68C", "#C5A8E5", "#E89AB6", "#30B0AE", "#6FD0CE", "#9A98EA"]
    for hex in darkInkPastelHexes {
      let color = CatbirdSRGBColor(hex: hex)!
      #expect(
        CatbirdSRGBColor.onAccent(for: color) == .darkInk,
        "Bright pastel \(hex) (< 3.0:1 vs white) must retain #0B0D12 dark ink"
      )
    }
  }

  #if os(iOS)
  @Test("Inline navigation title font carries widened wdth=120 variation")
  func inlineNavigationTitleUsesWidenedFont() {
    NavigationFontConfig.invalidateCache()
    let fontManager = FontManager()
    let titleFont = NavigationFontConfig.createTitleFont(fontManager: fontManager)
    let wdthAxisID: Int = 0x7764_7468
    let variations =
      (titleFont.fontDescriptor.object(forKey: kCTFontVariationAttribute as UIFontDescriptor.AttributeName)
        as? [AnyHashable: Any])
      ?? (CTFontCopyVariation(titleFont as CTFont) as? [AnyHashable: Any])
      ?? [:]
    let widthValue =
      (variations[wdthAxisID] as? NSNumber)?.doubleValue
      ?? (variations[NSNumber(value: wdthAxisID)] as? NSNumber)?.doubleValue
      ?? 0
    #expect(
      widthValue >= 120.0,
      "NavigationFontConfig.createTitleFont must carry widened wdth=120 (> 100), got \(widthValue)"
    )
  }
  #endif

  #if os(iOS)
    @Test(
      "Controls that name no color are drawn in Catbird blue",
      arguments: [UIUserInterfaceStyle.light, .dark], [UIAccessibilityContrast.normal, .high])
    func defaultTintIsCatbirdBlue(style: UIUserInterfaceStyle, contrast: UIAccessibilityContrast) throws {
      let traits = UITraitCollection {
        $0.userInterfaceStyle = style
        $0.accessibilityContrast = contrast
      }
      let theme = CatbirdThemeColors.resolve(
        colorScheme: style == .dark ? .dark : .light,
        darkThemeMode: .dim,
        accent: .catbird,
        isHighContrast: contrast == .high
      )
      // The default tint is mostly seen on text and symbols. The deeper accent that more contrast
      // brings is for fills under white, and would be harder to read on a dark page.
      let blue = (contrast == .high ? theme.accentTextSRGB : theme.accentChromeSRGB).hexString

      let asset = try #require(UIColor(named: "AccentColor"))
      #expect(Self.hexString(from: asset.resolvedColor(with: traits)) == blue, "The accent color of the app")
      #expect(Self.hexString(from: UIView().tintColor.resolvedColor(with: traits)) == blue, "The tint of a new view")
    }

  private static func resolvedHex(_ color: Color, traits: UITraitCollection) -> String {
    let resolved = UIColor(color).resolvedColor(with: traits)
    return hexString(from: resolved)
  }

  private static func hexString(from uiColor: UIColor) -> String {
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var alpha: CGFloat = 0
    uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
    let redByte = Int((Double(red) * 255.0).rounded())
    let greenByte = Int((Double(green) * 255.0).rounded())
    let blueByte = Int((Double(blue) * 255.0).rounded())
    return String(format: "#%02X%02X%02X", redByte, greenByte, blueByte)
  }
  #endif
}
