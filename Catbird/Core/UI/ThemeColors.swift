import CatbirdBrand
import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif
import os

// MARK: - sRGB Token Math (WCAG 2.1)

/// Exact sRGB color representation matching `docs/brand/contrast-audit.md` and `Brand.color` hex tokens.
struct CatbirdSRGBColor: Sendable, Equatable, Hashable {
  let red: Double
  let green: Double
  let blue: Double

  init(red: Double, green: Double, blue: Double) {
    self.red = min(max(red, 0), 1)
    self.green = min(max(green, 0), 1)
    self.blue = min(max(blue, 0), 1)
  }

  init?(hex: String) {
    let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    guard trimmed.count == 6, let value = UInt32(trimmed, radix: 16) else { return nil }
    self.red = Double((value >> 16) & 0xFF) / 255.0
    self.green = Double((value >> 8) & 0xFF) / 255.0
    self.blue = Double(value & 0xFF) / 255.0
  }

  var hexString: String {
    let redByte = Int((red * 255.0).rounded())
    let greenByte = Int((green * 255.0).rounded())
    let blueByte = Int((blue * 255.0).rounded())
    return String(format: "#%02X%02X%02X", redByte, greenByte, blueByte)
  }

  var swiftUIColor: Color {
    Color(.sRGB, red: red, green: green, blue: blue, opacity: 1.0)
  }

  /// WCAG 2.1 relative luminance in sRGB.
  var relativeLuminance: Double {
    func linearize(_ channel: Double) -> Double {
      channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linearize(red) + 0.7152 * linearize(green) + 0.0722 * linearize(blue)
  }

  /// WCAG 2.1 contrast ratio against `other` (1.0 ... 21.0).
  func contrastRatio(with other: CatbirdSRGBColor) -> Double {
    let lighter = max(relativeLuminance, other.relativeLuminance)
    let darker = min(relativeLuminance, other.relativeLuminance)
    return (lighter + 0.05) / (darker + 0.05)
  }

  /// Darken along the exact same HSL hue/saturation until `contrastRatio(with: background) >= minimumRatio`.
  func darkenedToContrast(
    against background: CatbirdSRGBColor,
    minimumRatio: Double
  ) -> CatbirdSRGBColor {
    if contrastRatio(with: background) >= minimumRatio {
      return self
    }
    let hsl = toHSL()
    var low = 0.0
    var high = hsl.lightness
    for _ in 0..<40 {
      let mid = (low + high) * 0.5
      let candidate = Self.fromHSL(HSL(hue: hsl.hue, saturation: hsl.saturation, lightness: mid))
      if candidate.contrastRatio(with: background) >= minimumRatio {
        low = mid
      } else {
        high = mid
      }
    }
    return Self.fromHSL(HSL(hue: hsl.hue, saturation: hsl.saturation, lightness: low))
  }

  /// Accessible foreground (`#FFFFFF` vs `#0B0D12`) on `background`.
  /// Prefers `#FFFFFF` whenever white clears WCAG 2.1 AA UI/Large-Text (>= 3.0:1, SC 1.4.11) —
  /// matching Apple's `systemBlue` convention so Catbird blue (`#5192FF`) and medium-saturated
  /// accents render crisp white foregrounds while bright pastels (< 3.0:1) keep `#0B0D12` ink.
  static func onAccent(for background: CatbirdSRGBColor) -> CatbirdSRGBColor {
    let whiteRatio = pureWhite.contrastRatio(with: background)
    let inkRatio = darkInk.contrastRatio(with: background)
    if whiteRatio >= 3.0 || whiteRatio >= inkRatio {
      return pureWhite
    }
    return darkInk
  }

  /// Linear sRGB blend toward `other` by `fraction` in `[0, 1]`.
  func blended(with other: CatbirdSRGBColor, by fraction: Double) -> CatbirdSRGBColor {
    let amount = min(max(fraction, 0), 1)
    let inv = 1.0 - amount
    return CatbirdSRGBColor(
      red: red * inv + other.red * amount,
      green: green * inv + other.green * amount,
      blue: blue * inv + other.blue * amount
    )
  }

  /// Deepen along the same HSL hue while preserving saturation (for white-ink gradient stops).
  func darkened(byLightnessDelta delta: Double) -> CatbirdSRGBColor {
    let hsl = toHSL()
    let nextLightness = max(0.15, hsl.lightness - abs(delta))
    let nextSaturation = min(1.0, hsl.saturation * 1.05)
    return Self.fromHSL(HSL(hue: hsl.hue, saturation: nextSaturation, lightness: nextLightness))
  }

  private struct HSL {
    let hue: Double
    let saturation: Double
    let lightness: Double
  }

  private func toHSL() -> HSL {
    let maxChannel = max(red, green, blue)
    let minChannel = min(red, green, blue)
    let delta = maxChannel - minChannel
    let lightness = (maxChannel + minChannel) * 0.5
    guard delta > 1e-9 else { return HSL(hue: 0, saturation: 0, lightness: lightness) }
    let saturation = lightness > 0.5
      ? delta / (2.0 - maxChannel - minChannel)
      : delta / (maxChannel + minChannel)
    let hue: Double
    if maxChannel == red {
      hue = ((green - blue) / delta + (green < blue ? 6.0 : 0.0)) / 6.0
    } else if maxChannel == green {
      hue = ((blue - red) / delta + 2.0) / 6.0
    } else {
      hue = ((red - green) / delta + 4.0) / 6.0
    }
    return HSL(hue: hue, saturation: saturation, lightness: lightness)
  }

  private static func fromHSL(_ hsl: HSL) -> CatbirdSRGBColor {
    guard hsl.saturation > 1e-9 else {
      return CatbirdSRGBColor(red: hsl.lightness, green: hsl.lightness, blue: hsl.lightness)
    }
    let upper = hsl.lightness < 0.5
      ? hsl.lightness * (1.0 + hsl.saturation)
      : hsl.lightness + hsl.saturation - hsl.lightness * hsl.saturation
    let lower = 2.0 * hsl.lightness - upper
    func hueToChannel(_ rawTurn: Double) -> Double {
      var turn = rawTurn
      if turn < 0 { turn += 1 }
      if turn > 1 { turn -= 1 }
      if turn < 1.0 / 6.0 { return lower + (upper - lower) * 6.0 * turn }
      if turn < 0.5 { return upper }
      if turn < 2.0 / 3.0 { return lower + (upper - lower) * (2.0 / 3.0 - turn) * 6.0 }
      return lower
    }
    return CatbirdSRGBColor(
      red: hueToChannel(hsl.hue + 1.0 / 3.0),
      green: hueToChannel(hsl.hue),
      blue: hueToChannel(hsl.hue - 1.0 / 3.0)
    )
  }

  // MARK: - Canonical Token Constants (Brand.color + Color.pkl 0.2.0 Parity)

  static let pureWhite = CatbirdSRGBColor(red: 1.0, green: 1.0, blue: 1.0)
  static let darkInk = CatbirdSRGBColor(hex: "#0B0D12")!

  static let catbirdFallbackAccent = CatbirdSRGBColor(hex: "#5192FF")!
  static let catbirdFallbackTextAccent = CatbirdSRGBColor(hex: "#005EFF")!

  // Light surfaces & text (`Color.pkl` 0.2.0 parity)
  static let lightCanvas = CatbirdSRGBColor(hex: "#FFFFFF")!
  static let lightCard = CatbirdSRGBColor(hex: "#F2F2F7")!
  static let lightElevated = CatbirdSRGBColor(hex: "#FFFFFF")!
  static let lightGrouped = CatbirdSRGBColor(hex: "#F2F2F7")!
  static let lightOnSurface = CatbirdSRGBColor(hex: "#111318")!
  static let lightOnSurfaceVariant = CatbirdSRGBColor(hex: "#5C5F66")!
  static let lightOnSurfaceVariantHighContrast = CatbirdSRGBColor(hex: "#3C3E44")!
  static let lightTertiaryText = CatbirdSRGBColor(hex: "#767980")!
  static let lightDisabledText = CatbirdSRGBColor(hex: "#9B9EA6")!
  static let lightBorderSubtle = CatbirdSRGBColor(hex: "#D1D1D6")!
  static let lightBorderProminent = CatbirdSRGBColor(hex: "#76767B")!

  // Dim surfaces & text (`Brand.color.dim`)
  static let dimBackground = CatbirdSRGBColor(hex: Brand.color.dim.background) ?? CatbirdSRGBColor(hex: "#111318")!
  static let dimSurface = CatbirdSRGBColor(hex: Brand.color.dim.surface) ?? CatbirdSRGBColor(hex: "#1D1F26")!
  static let dimSurfaceContainer = CatbirdSRGBColor(hex: Brand.color.dim.surfaceContainer) ?? CatbirdSRGBColor(hex: "#23252D")!
  static let dimSurfaceContainerHigh = CatbirdSRGBColor(hex: Brand.color.dim.surfaceContainerHigh) ?? CatbirdSRGBColor(hex: "#2A2D36")!
  static let dimOnSurface = CatbirdSRGBColor(hex: Brand.color.dim.onSurface) ?? CatbirdSRGBColor(hex: "#E6E6EC")!
  static let dimOnSurfaceVariant = CatbirdSRGBColor(hex: Brand.color.dim.onSurfaceVariant) ?? CatbirdSRGBColor(hex: "#A8A8B0")!
  static let dimOnSurfaceVariantHighContrast = CatbirdSRGBColor(hex: "#C8C8D0")!
  static let dimTertiaryText = CatbirdSRGBColor(hex: "#7E808A")!
  static let dimDisabledText = CatbirdSRGBColor(hex: "#5A5C66")!
  static let dimBorderSubtle = CatbirdSRGBColor(hex: "#323540")!
  static let dimBorderProminent = CatbirdSRGBColor(hex: "#6E7280")!

  // True Black surfaces & text (`Brand.color.trueBlack`)
  static let trueBlackBackground = CatbirdSRGBColor(hex: Brand.color.trueBlack.background) ?? CatbirdSRGBColor(hex: "#000000")!
  static let trueBlackSurface = CatbirdSRGBColor(hex: Brand.color.trueBlack.surface) ?? CatbirdSRGBColor(hex: "#0A0A0A")!
  static let trueBlackSurfaceContainer = CatbirdSRGBColor(hex: Brand.color.trueBlack.surfaceContainer) ?? CatbirdSRGBColor(hex: "#121212")!
  static let trueBlackSurfaceContainerHigh = CatbirdSRGBColor(hex: Brand.color.trueBlack.surfaceContainerHigh) ?? CatbirdSRGBColor(hex: "#1A1A1A")!
  static let trueBlackOnSurface = CatbirdSRGBColor(hex: Brand.color.trueBlack.onSurface) ?? CatbirdSRGBColor(hex: "#F5F5F7")!
  static let trueBlackOnSurfaceVariant = CatbirdSRGBColor(hex: Brand.color.trueBlack.onSurfaceVariant) ?? CatbirdSRGBColor(hex: "#8E8E93")!
  static let trueBlackOnSurfaceVariantHighContrast = CatbirdSRGBColor(hex: "#B8B8BE")!
  static let trueBlackTertiaryText = CatbirdSRGBColor(hex: "#68686E")!
  static let trueBlackDisabledText = CatbirdSRGBColor(hex: "#48484D")!
  static let trueBlackBorderSubtle = CatbirdSRGBColor(hex: "#262629")!
  static let trueBlackBorderProminent = CatbirdSRGBColor(hex: "#636366")!

  // Semantic colors (`Brand.color.semantic`)
  static let semanticSuccess = CatbirdSRGBColor(hex: Brand.color.semantic.success) ?? CatbirdSRGBColor(hex: "#34C759")!
  static let semanticWarning = CatbirdSRGBColor(hex: Brand.color.semantic.warning) ?? CatbirdSRGBColor(hex: "#FF9F0A")!
  static let semanticDanger = CatbirdSRGBColor(hex: Brand.color.semantic.danger) ?? CatbirdSRGBColor(hex: "#FF3B30")!
  static let semanticEncryptionShield = CatbirdSRGBColor(hex: Brand.color.semantic.encryptionShield) ?? CatbirdSRGBColor(hex: "#34C759")!

  static let pureBlack = CatbirdSRGBColor(red: 0.0, green: 0.0, blue: 0.0)

  // Pre-resolved SwiftUI Colors for shared semantic & surface constants
  static let semanticSuccessColor = semanticSuccess.swiftUIColor
  static let semanticWarningColor = semanticWarning.swiftUIColor
  static let semanticDangerColor = semanticDanger.swiftUIColor
  static let semanticEncryptionShieldColor = semanticEncryptionShield.swiftUIColor

  static let dimBackgroundColor = dimBackground.swiftUIColor
  static let dimSurfaceColor = dimSurface.swiftUIColor
  static let dimSurfaceContainerColor = dimSurfaceContainer.swiftUIColor
  static let dimSurfaceContainerHighColor = dimSurfaceContainerHigh.swiftUIColor

  static let trueBlackBackgroundColor = trueBlackBackground.swiftUIColor
  static let trueBlackSurfaceColor = trueBlackSurface.swiftUIColor
  static let trueBlackSurfaceContainerColor = trueBlackSurfaceContainer.swiftUIColor
  static let trueBlackSurfaceContainerHighColor = trueBlackSurfaceContainerHigh.swiftUIColor
}

// MARK: - Precomputed 56-State Theme & Accent Tables

enum CatbirdThemePaletteTable {
  struct AccentEntry: Sendable {
    let rawLightColor: Color
    let rawDarkColor: Color
    let rawTextColor: Color
    let rawTextDarkColor: Color

    let chromeLightSRGB: CatbirdSRGBColor
    let chromeLightHighContrastSRGB: CatbirdSRGBColor
    let chromeDarkSRGB: CatbirdSRGBColor
    let chromeDarkHighContrastSRGB: CatbirdSRGBColor

    let textLightSRGB: CatbirdSRGBColor
    let textDarkSRGB: CatbirdSRGBColor

    let onAccentLightSRGB: CatbirdSRGBColor
    let onAccentLightHighContrastSRGB: CatbirdSRGBColor
    let onAccentDarkSRGB: CatbirdSRGBColor
    let onAccentDarkHighContrastSRGB: CatbirdSRGBColor

    let chromeLightColor: Color
    let chromeLightHighContrastColor: Color
    let chromeDarkColor: Color
    let chromeDarkHighContrastColor: Color

    let textLightColor: Color
    let textDarkColor: Color

    let onAccentLightColor: Color
    let onAccentLightHighContrastColor: Color
    let onAccentDarkColor: Color
    let onAccentDarkHighContrastColor: Color

    let isSolidLight: Bool
    let isSolidDark: Bool

    let gradLightStopsSRGB: (start: CatbirdSRGBColor, end: CatbirdSRGBColor)
    let gradLightHCStopsSRGB: (start: CatbirdSRGBColor, end: CatbirdSRGBColor)
    let gradDarkStopsSRGB: (start: CatbirdSRGBColor, end: CatbirdSRGBColor)
    let gradDarkHCStopsSRGB: (start: CatbirdSRGBColor, end: CatbirdSRGBColor)

    let gradLightColors: (start: Color, end: Color)
    let gradLightHCColors: (start: Color, end: Color)
    let gradDarkColors: (start: Color, end: Color)
    let gradDarkHCColors: (start: Color, end: Color)

    let gradLightLinear: LinearGradient
    let gradLightHCLinear: LinearGradient
    let gradDarkLinear: LinearGradient
    let gradDarkHCLinear: LinearGradient

    #if os(iOS)
    let uiLightColor: UIColor
    let uiDarkColor: UIColor
    let dynamicUIColor: UIColor
    #endif
  }

  struct ThemeEntry: Sendable {
    let accentChromeSRGB: CatbirdSRGBColor
    let accentTextSRGB: CatbirdSRGBColor
    let onAccentSRGB: CatbirdSRGBColor

    let accentChrome: Color
    let accentText: Color
    let onAccent: Color

    let surfaceCanvasSRGB: CatbirdSRGBColor
    let surfaceCardSRGB: CatbirdSRGBColor
    let surfaceElevatedSRGB: CatbirdSRGBColor
    let surfaceGroupedSRGB: CatbirdSRGBColor

    let surfaceCanvas: Color
    let surfaceCard: Color
    let surfaceElevated: Color
    let surfaceGrouped: Color

    let textPrimarySRGB: CatbirdSRGBColor
    let textSecondarySRGB: CatbirdSRGBColor
    let textTertiarySRGB: CatbirdSRGBColor
    let textDisabledSRGB: CatbirdSRGBColor

    let textPrimary: Color
    let textSecondary: Color
    let textTertiary: Color
    let textDisabled: Color

    let borderSubtleSRGB: CatbirdSRGBColor
    let borderProminentSRGB: CatbirdSRGBColor

    let borderSubtle: Color
    let borderProminent: Color

    let shadowColor: Color
    let linearGradient: LinearGradient
  }

  static func index(
    accent: AccentColorOption,
    colorScheme: ColorScheme,
    darkThemeMode: ThemeManager.DarkThemeMode,
    isHighContrast: Bool
  ) -> Int {
    let schemeBit = (colorScheme == .dark) ? 1 : 0
    let darkBit = (darkThemeMode == .black) ? 1 : 0
    let contrastBit = isHighContrast ? 1 : 0
    return (accent.ordinal << 3) | (schemeBit << 2) | (darkBit << 1) | contrastBit
  }

  private static let accessibleLightTextHexBridge: [AccentColorOption: String] = [
    .lavender: "#8553C5",
    .sunrise: "#C14200",
    .aurora: "#217877",
    .dusk: "#C4326F",
  ]

  private static func computeTextAccentSRGB(
    option: AccentColorOption,
    palette: catbird_Color.Palette,
    scheme: ColorScheme
  ) -> CatbirdSRGBColor {
    let hex = scheme == .dark ? palette.accentTextDark : palette.accentText
    let raw = CatbirdSRGBColor(hex: hex) ?? CatbirdSRGBColor.catbirdFallbackTextAccent
    if scheme == .dark {
      return raw
    }
    if raw.contrastRatio(with: CatbirdSRGBColor.lightCard) >= 4.5 {
      return raw
    }
    if let bridgedHex = accessibleLightTextHexBridge[option],
       let bridged = CatbirdSRGBColor(hex: bridgedHex),
       bridged.contrastRatio(with: CatbirdSRGBColor.lightCard) >= 4.5 {
      return bridged
    }
    return raw.darkenedToContrast(against: CatbirdSRGBColor.lightCard, minimumRatio: 4.55)
  }

  private static func computeChromeSRGB(
    palette: catbird_Color.Palette,
    textLightSRGB: CatbirdSRGBColor,
    scheme: ColorScheme,
    isHighContrast: Bool
  ) -> CatbirdSRGBColor {
    let hex = scheme == .dark ? palette.accentDark : palette.accentLight
    let raw = CatbirdSRGBColor(hex: hex) ?? CatbirdSRGBColor.catbirdFallbackAccent
    let base: CatbirdSRGBColor =
      scheme == .dark
      ? raw
      : raw.darkenedToContrast(against: CatbirdSRGBColor.lightCard, minimumRatio: 3.05)

    guard isHighContrast else { return base }
    guard CatbirdSRGBColor.onAccent(for: base) == .pureWhite else { return base }
    if base.contrastRatio(with: .pureWhite) >= 4.5 {
      return base
    }
    if textLightSRGB.contrastRatio(with: .pureWhite) >= 4.5 {
      if scheme == .light || textLightSRGB.contrastRatio(with: .dimSurface) >= 3.0 {
        return textLightSRGB
      }
    }
    return base.darkenedToContrast(against: .pureWhite, minimumRatio: 4.55)
  }

  private static func computeGradientStops(
    palette: catbird_Color.Palette,
    start: CatbirdSRGBColor,
    deepLightText: CatbirdSRGBColor,
    isHighContrast: Bool
  ) -> (start: CatbirdSRGBColor, end: CatbirdSRGBColor) {
    let partner = CatbirdSRGBColor(hex: palette.gradientPartner) ?? start
    let ink = CatbirdSRGBColor.onAccent(for: start)
    let minRatio = isHighContrast ? 4.55 : 3.05

    if ink == .darkInk {
      return (start, start.blended(with: partner, by: 0.5))
    }

    let towardPartner = start.blended(with: partner, by: 0.25)
    if towardPartner.contrastRatio(with: .pureWhite) >= minRatio {
      return (start, towardPartner)
    }

    let candidate: CatbirdSRGBColor
    if deepLightText.contrastRatio(with: .pureWhite) > start.contrastRatio(with: .pureWhite) + 0.3 {
      candidate = start.blended(with: deepLightText, by: 0.45)
    } else {
      candidate = start.darkened(byLightnessDelta: 0.08)
    }
    let safeEnd =
      candidate.contrastRatio(with: .pureWhite) >= minRatio
      ? candidate
      : candidate.darkenedToContrast(against: .pureWhite, minimumRatio: minRatio)
    return (start, safeEnd)
  }

  static let accents: [AccentEntry] = AccentColorOption.allCases.map { option in
    let p = option.brandPalette
    let fallbackColor = CatbirdSRGBColor.catbirdFallbackAccent.swiftUIColor
    let rawLightColor = CatbirdSRGBColor(hex: p.accentLight)?.swiftUIColor ?? fallbackColor
    let rawDarkColor = CatbirdSRGBColor(hex: p.accentDark)?.swiftUIColor ?? fallbackColor
    let rawTextColor = CatbirdSRGBColor(hex: p.accentText)?.swiftUIColor ?? fallbackColor
    let rawTextDarkColor = CatbirdSRGBColor(hex: p.accentTextDark)?.swiftUIColor ?? fallbackColor

    let textLightSRGB = computeTextAccentSRGB(option: option, palette: p, scheme: .light)
    let textDarkSRGB = computeTextAccentSRGB(option: option, palette: p, scheme: .dark)

    let chromeLightSRGB = computeChromeSRGB(
      palette: p, textLightSRGB: textLightSRGB, scheme: .light, isHighContrast: false
    )
    let chromeLightHCSRGB = computeChromeSRGB(
      palette: p, textLightSRGB: textLightSRGB, scheme: .light, isHighContrast: true
    )
    let chromeDarkSRGB = computeChromeSRGB(
      palette: p, textLightSRGB: textLightSRGB, scheme: .dark, isHighContrast: false
    )
    let chromeDarkHCSRGB = computeChromeSRGB(
      palette: p, textLightSRGB: textLightSRGB, scheme: .dark, isHighContrast: true
    )

    let onLightSRGB = CatbirdSRGBColor.onAccent(for: chromeLightSRGB)
    let onLightHCSRGB = CatbirdSRGBColor.onAccent(for: chromeLightHCSRGB)
    let onDarkSRGB = CatbirdSRGBColor.onAccent(for: chromeDarkSRGB)
    let onDarkHCSRGB = CatbirdSRGBColor.onAccent(for: chromeDarkHCSRGB)

    let chromeLightColor = chromeLightSRGB.swiftUIColor
    let chromeLightHCColor = chromeLightHCSRGB.swiftUIColor
    let chromeDarkColor = chromeDarkSRGB.swiftUIColor
    let chromeDarkHCColor = chromeDarkHCSRGB.swiftUIColor

    let textLightColor = textLightSRGB.swiftUIColor
    let textDarkColor = textDarkSRGB.swiftUIColor

    let onLightColor = onLightSRGB.swiftUIColor
    let onLightHCColor = onLightHCSRGB.swiftUIColor
    let onDarkColor = onDarkSRGB.swiftUIColor
    let onDarkHCColor = onDarkHCSRGB.swiftUIColor

    let partnerUpper = p.gradientPartner.uppercased()
    let isSolidLight = p.accentLight.uppercased() == partnerUpper
    let isSolidDark = p.accentDark.uppercased() == partnerUpper

    let gradLightStops = computeGradientStops(
      palette: p, start: chromeLightSRGB, deepLightText: textLightSRGB, isHighContrast: false
    )
    let gradLightHCStops = computeGradientStops(
      palette: p, start: chromeLightHCSRGB, deepLightText: textLightSRGB, isHighContrast: true
    )
    let gradDarkStops = computeGradientStops(
      palette: p, start: chromeDarkSRGB, deepLightText: textLightSRGB, isHighContrast: false
    )
    let gradDarkHCStops = computeGradientStops(
      palette: p, start: chromeDarkHCSRGB, deepLightText: textLightSRGB, isHighContrast: true
    )

    let gradLightColors = (gradLightStops.start.swiftUIColor, gradLightStops.end.swiftUIColor)
    let gradLightHCColors = (gradLightHCStops.start.swiftUIColor, gradLightHCStops.end.swiftUIColor)
    let gradDarkColors = (gradDarkStops.start.swiftUIColor, gradDarkStops.end.swiftUIColor)
    let gradDarkHCColors = (gradDarkHCStops.start.swiftUIColor, gradDarkHCStops.end.swiftUIColor)

    let gradLightLinear = LinearGradient(
      colors: [gradLightColors.0, gradLightColors.1],
      startPoint: .topLeading,
      endPoint: .bottomTrailing
    )
    let gradLightHCLinear = LinearGradient(
      colors: [gradLightHCColors.0, gradLightHCColors.1],
      startPoint: .topLeading,
      endPoint: .bottomTrailing
    )
    let gradDarkLinear = LinearGradient(
      colors: [gradDarkColors.0, gradDarkColors.1],
      startPoint: .topLeading,
      endPoint: .bottomTrailing
    )
    let gradDarkHCLinear = LinearGradient(
      colors: [gradDarkHCColors.0, gradDarkHCColors.1],
      startPoint: .topLeading,
      endPoint: .bottomTrailing
    )

    #if os(iOS)
    let uiLight = UIColor(chromeLightColor)
    let uiDark = UIColor(chromeDarkColor)
    let dynamicUI = UIColor { traits in
      traits.userInterfaceStyle == .dark ? uiDark : uiLight
    }
    return AccentEntry(
      rawLightColor: rawLightColor,
      rawDarkColor: rawDarkColor,
      rawTextColor: rawTextColor,
      rawTextDarkColor: rawTextDarkColor,
      chromeLightSRGB: chromeLightSRGB,
      chromeLightHighContrastSRGB: chromeLightHCSRGB,
      chromeDarkSRGB: chromeDarkSRGB,
      chromeDarkHighContrastSRGB: chromeDarkHCSRGB,
      textLightSRGB: textLightSRGB,
      textDarkSRGB: textDarkSRGB,
      onAccentLightSRGB: onLightSRGB,
      onAccentLightHighContrastSRGB: onLightHCSRGB,
      onAccentDarkSRGB: onDarkSRGB,
      onAccentDarkHighContrastSRGB: onDarkHCSRGB,
      chromeLightColor: chromeLightColor,
      chromeLightHighContrastColor: chromeLightHCColor,
      chromeDarkColor: chromeDarkColor,
      chromeDarkHighContrastColor: chromeDarkHCColor,
      textLightColor: textLightColor,
      textDarkColor: textDarkColor,
      onAccentLightColor: onLightColor,
      onAccentLightHighContrastColor: onLightHCColor,
      onAccentDarkColor: onDarkColor,
      onAccentDarkHighContrastColor: onDarkHCColor,
      isSolidLight: isSolidLight,
      isSolidDark: isSolidDark,
      gradLightStopsSRGB: gradLightStops,
      gradLightHCStopsSRGB: gradLightHCStops,
      gradDarkStopsSRGB: gradDarkStops,
      gradDarkHCStopsSRGB: gradDarkHCStops,
      gradLightColors: gradLightColors,
      gradLightHCColors: gradLightHCColors,
      gradDarkColors: gradDarkColors,
      gradDarkHCColors: gradDarkHCColors,
      gradLightLinear: gradLightLinear,
      gradLightHCLinear: gradLightHCLinear,
      gradDarkLinear: gradDarkLinear,
      gradDarkHCLinear: gradDarkHCLinear,
      uiLightColor: uiLight,
      uiDarkColor: uiDark,
      dynamicUIColor: dynamicUI
    )
    #else
    return AccentEntry(
      rawLightColor: rawLightColor,
      rawDarkColor: rawDarkColor,
      rawTextColor: rawTextColor,
      rawTextDarkColor: rawTextDarkColor,
      chromeLightSRGB: chromeLightSRGB,
      chromeLightHighContrastSRGB: chromeLightHCSRGB,
      chromeDarkSRGB: chromeDarkSRGB,
      chromeDarkHighContrastSRGB: chromeDarkHCSRGB,
      textLightSRGB: textLightSRGB,
      textDarkSRGB: textDarkSRGB,
      onAccentLightSRGB: onLightSRGB,
      onAccentLightHighContrastSRGB: onLightHCSRGB,
      onAccentDarkSRGB: onDarkSRGB,
      onAccentDarkHighContrastSRGB: onDarkHCSRGB,
      chromeLightColor: chromeLightColor,
      chromeLightHighContrastColor: chromeLightHCColor,
      chromeDarkColor: chromeDarkColor,
      chromeDarkHighContrastColor: chromeDarkHCColor,
      textLightColor: textLightColor,
      textDarkColor: textDarkColor,
      onAccentLightColor: onLightColor,
      onAccentLightHighContrastColor: onLightHCColor,
      onAccentDarkColor: onDarkColor,
      onAccentDarkHighContrastColor: onDarkHCColor,
      isSolidLight: isSolidLight,
      isSolidDark: isSolidDark,
      gradLightStopsSRGB: gradLightStops,
      gradLightHCStopsSRGB: gradLightHCStops,
      gradDarkStopsSRGB: gradDarkStops,
      gradDarkHCStopsSRGB: gradDarkHCStops,
      gradLightColors: gradLightColors,
      gradLightHCColors: gradLightHCColors,
      gradDarkColors: gradDarkColors,
      gradDarkHCColors: gradDarkHCColors,
      gradLightLinear: gradLightLinear,
      gradLightHCLinear: gradLightHCLinear,
      gradDarkLinear: gradDarkLinear,
      gradDarkHCLinear: gradDarkHCLinear
    )
    #endif
  }

  static let palettes: [ThemeEntry] = {
    let lightShadow = CatbirdSRGBColor.pureBlack.swiftUIColor.opacity(0.14)
    let dimShadow = CatbirdSRGBColor.pureBlack.swiftUIColor.opacity(0.45)

    var entries: [ThemeEntry] = []
    entries.reserveCapacity(accents.count * 8)

    for accent in accents {
      for schemeBit in 0...1 {
        let isDark = (schemeBit == 1)
        for darkBit in 0...1 {
          let isTrueBlack = isDark && (darkBit == 1)
          for contrastBit in 0...1 {
            let isHC = (contrastBit == 1)

            let accentChromeSRGB: CatbirdSRGBColor
            let accentChromeColor: Color
            let accentTextSRGB: CatbirdSRGBColor
            let accentTextColor: Color
            let onAccentSRGB: CatbirdSRGBColor
            let onAccentColor: Color
            let linearGradient: LinearGradient

            if isDark {
              accentChromeSRGB = isHC ? accent.chromeDarkHighContrastSRGB : accent.chromeDarkSRGB
              accentChromeColor = isHC ? accent.chromeDarkHighContrastColor : accent.chromeDarkColor
              accentTextSRGB = accent.textDarkSRGB
              accentTextColor = accent.textDarkColor
              onAccentSRGB = isHC ? accent.onAccentDarkHighContrastSRGB : accent.onAccentDarkSRGB
              onAccentColor = isHC ? accent.onAccentDarkHighContrastColor : accent.onAccentDarkColor
              linearGradient = isHC ? accent.gradDarkHCLinear : accent.gradDarkLinear
            } else {
              accentChromeSRGB = isHC ? accent.chromeLightHighContrastSRGB : accent.chromeLightSRGB
              accentChromeColor = isHC ? accent.chromeLightHighContrastColor : accent.chromeLightColor
              accentTextSRGB = accent.textLightSRGB
              accentTextColor = accent.textLightColor
              onAccentSRGB = isHC ? accent.onAccentLightHighContrastSRGB : accent.onAccentLightSRGB
              onAccentColor = isHC ? accent.onAccentLightHighContrastColor : accent.onAccentLightColor
              linearGradient = isHC ? accent.gradLightHCLinear : accent.gradLightLinear
            }

            let canvasSRGB: CatbirdSRGBColor
            let cardSRGB: CatbirdSRGBColor
            let elevatedSRGB: CatbirdSRGBColor
            let groupedSRGB: CatbirdSRGBColor
            if isTrueBlack {
              canvasSRGB = .trueBlackBackground
              cardSRGB = .trueBlackSurface
              elevatedSRGB = .trueBlackSurfaceContainer
              groupedSRGB = .trueBlackBackground
            } else if isDark {
              canvasSRGB = .dimBackground
              cardSRGB = .dimSurface
              elevatedSRGB = .dimSurfaceContainer
              groupedSRGB = .dimBackground
            } else {
              canvasSRGB = .lightCanvas
              cardSRGB = .lightCard
              elevatedSRGB = .lightElevated
              groupedSRGB = .lightGrouped
            }

            let textPrimarySRGB: CatbirdSRGBColor
            let textSecondarySRGB: CatbirdSRGBColor
            let textTertiarySRGB: CatbirdSRGBColor
            let textDisabledSRGB: CatbirdSRGBColor
            if isTrueBlack {
              textPrimarySRGB = isHC ? .pureWhite : .trueBlackOnSurface
              textSecondarySRGB = isHC ? .trueBlackOnSurfaceVariantHighContrast : .trueBlackOnSurfaceVariant
              textTertiarySRGB = isHC ? .trueBlackOnSurfaceVariant : .trueBlackTertiaryText
              textDisabledSRGB = isHC ? .trueBlackTertiaryText : .trueBlackDisabledText
            } else if isDark {
              textPrimarySRGB = isHC ? .pureWhite : .dimOnSurface
              textSecondarySRGB = isHC ? .dimOnSurfaceVariantHighContrast : .dimOnSurfaceVariant
              textTertiarySRGB = isHC ? .dimOnSurfaceVariant : .dimTertiaryText
              textDisabledSRGB = isHC ? .dimTertiaryText : .dimDisabledText
            } else {
              textPrimarySRGB = isHC ? .pureBlack : .lightOnSurface
              textSecondarySRGB = isHC ? .lightOnSurfaceVariantHighContrast : .lightOnSurfaceVariant
              textTertiarySRGB = isHC ? .lightOnSurfaceVariant : .lightTertiaryText
              textDisabledSRGB = isHC ? .lightTertiaryText : .lightDisabledText
            }

            let borderSubtleSRGB: CatbirdSRGBColor
            let borderProminentSRGB: CatbirdSRGBColor
            if isTrueBlack {
              borderProminentSRGB = .trueBlackBorderProminent
              borderSubtleSRGB = isHC ? .trueBlackBorderProminent : .trueBlackBorderSubtle
            } else if isDark {
              borderProminentSRGB = .dimBorderProminent
              borderSubtleSRGB = isHC ? .dimBorderProminent : .dimBorderSubtle
            } else {
              borderProminentSRGB = .lightBorderProminent
              borderSubtleSRGB = isHC ? .lightBorderProminent : .lightBorderSubtle
            }

            let shadowColor: Color = isTrueBlack ? .clear : (isDark ? dimShadow : lightShadow)

            entries.append(
              ThemeEntry(
                accentChromeSRGB: accentChromeSRGB,
                accentTextSRGB: accentTextSRGB,
                onAccentSRGB: onAccentSRGB,
                accentChrome: accentChromeColor,
                accentText: accentTextColor,
                onAccent: onAccentColor,
                surfaceCanvasSRGB: canvasSRGB,
                surfaceCardSRGB: cardSRGB,
                surfaceElevatedSRGB: elevatedSRGB,
                surfaceGroupedSRGB: groupedSRGB,
                surfaceCanvas: canvasSRGB.swiftUIColor,
                surfaceCard: cardSRGB.swiftUIColor,
                surfaceElevated: elevatedSRGB.swiftUIColor,
                surfaceGrouped: groupedSRGB.swiftUIColor,
                textPrimarySRGB: textPrimarySRGB,
                textSecondarySRGB: textSecondarySRGB,
                textTertiarySRGB: textTertiarySRGB,
                textDisabledSRGB: textDisabledSRGB,
                textPrimary: textPrimarySRGB.swiftUIColor,
                textSecondary: textSecondarySRGB.swiftUIColor,
                textTertiary: textTertiarySRGB.swiftUIColor,
                textDisabled: textDisabledSRGB.swiftUIColor,
                borderSubtleSRGB: borderSubtleSRGB,
                borderProminentSRGB: borderProminentSRGB,
                borderSubtle: borderSubtleSRGB.swiftUIColor,
                borderProminent: borderProminentSRGB.swiftUIColor,
                shadowColor: shadowColor,
                linearGradient: linearGradient
              )
            )
          }
        }
      }
    }
    return entries
  }()
}

// MARK: - Unified CatbirdTheme Contract

enum CatbirdSurface: CaseIterable, Sendable, Hashable {
  case canvas
  case card
  case elevated
  case grouped
}

enum CatbirdTextRoleColor: CaseIterable, Sendable, Hashable {
  case primary
  case secondary
  case tertiary
  case disabled
}

enum CatbirdBorderRole: CaseIterable, Sendable, Hashable {
  case subtle
  case prominent
}

enum CatbirdSemanticTone: CaseIterable, Sendable, Hashable {
  case info
  case accent
  case success
  case warning
  case danger
  case neutral
  case encryptionShield
}

/// Snapshot of resolved semantic colors for the active appearance, dark-mode style,
/// accent palette, and contrast setting. Injected via `@Environment(\.catbirdTheme)`.
struct CatbirdThemeColors: Sendable, Equatable {
  let colorScheme: ColorScheme
  let darkThemeMode: ThemeManager.DarkThemeMode
  let accentOption: AccentColorOption
  let isHighContrast: Bool
  let paletteIndex: Int

  init(
    colorScheme: ColorScheme,
    darkThemeMode: ThemeManager.DarkThemeMode,
    accentOption: AccentColorOption,
    isHighContrast: Bool
  ) {
    self.colorScheme = colorScheme
    self.darkThemeMode = darkThemeMode
    self.accentOption = accentOption
    self.isHighContrast = isHighContrast
    self.paletteIndex = CatbirdThemePaletteTable.index(
      accent: accentOption,
      colorScheme: colorScheme,
      darkThemeMode: darkThemeMode,
      isHighContrast: isHighContrast
    )
  }

  static func == (lhs: CatbirdThemeColors, rhs: CatbirdThemeColors) -> Bool {
    lhs.paletteIndex == rhs.paletteIndex
  }

  private var entry: CatbirdThemePaletteTable.ThemeEntry {
    CatbirdThemePaletteTable.palettes[paletteIndex]
  }

  var isDark: Bool { colorScheme == .dark }
  var isTrueBlack: Bool { colorScheme == .dark && darkThemeMode == .black }
  var isDim: Bool { colorScheme == .dark && darkThemeMode == .dim }

  // MARK: - Accent Tokens

  var accentChromeSRGB: CatbirdSRGBColor { entry.accentChromeSRGB }
  var accentTextSRGB: CatbirdSRGBColor { entry.accentTextSRGB }
  var onAccentSRGB: CatbirdSRGBColor { entry.onAccentSRGB }

  var accentChrome: Color { entry.accentChrome }
  var accentText: Color { entry.accentText }
  var onAccent: Color { entry.onAccent }

  var brandLinearGradient: LinearGradient { entry.linearGradient }

  // MARK: - Surface Tokens

  func surfaceSRGB(_ surface: CatbirdSurface) -> CatbirdSRGBColor {
    let e = entry
    switch surface {
    case .canvas: return e.surfaceCanvasSRGB
    case .card: return e.surfaceCardSRGB
    case .elevated: return e.surfaceElevatedSRGB
    case .grouped: return e.surfaceGroupedSRGB
    }
  }

  func surface(_ surface: CatbirdSurface) -> Color {
    let e = entry
    switch surface {
    case .canvas: return e.surfaceCanvas
    case .card: return e.surfaceCard
    case .elevated: return e.surfaceElevated
    case .grouped: return e.surfaceGrouped
    }
  }

  // MARK: - Text Tokens

  func textSRGB(_ role: CatbirdTextRoleColor) -> CatbirdSRGBColor {
    let e = entry
    switch role {
    case .primary: return e.textPrimarySRGB
    case .secondary: return e.textSecondarySRGB
    case .tertiary: return e.textTertiarySRGB
    case .disabled: return e.textDisabledSRGB
    }
  }

  func text(_ role: CatbirdTextRoleColor) -> Color {
    let e = entry
    switch role {
    case .primary: return e.textPrimary
    case .secondary: return e.textSecondary
    case .tertiary: return e.textTertiary
    case .disabled: return e.textDisabled
    }
  }

  // MARK: - Border Tokens

  func borderSRGB(_ role: CatbirdBorderRole) -> CatbirdSRGBColor {
    let e = entry
    switch role {
    case .subtle: return e.borderSubtleSRGB
    case .prominent: return e.borderProminentSRGB
    }
  }

  func border(_ role: CatbirdBorderRole) -> Color {
    let e = entry
    switch role {
    case .subtle: return e.borderSubtle
    case .prominent: return e.borderProminent
    }
  }

  // MARK: - Semantic Tokens

  func semanticSRGB(_ tone: CatbirdSemanticTone) -> CatbirdSRGBColor {
    switch tone {
    case .info, .accent:
      return entry.accentChromeSRGB
    case .success:
      return .semanticSuccess
    case .warning:
      return .semanticWarning
    case .danger:
      return .semanticDanger
    case .neutral:
      return entry.textSecondarySRGB
    case .encryptionShield:
      return .semanticEncryptionShield
    }
  }

  func semantic(_ tone: CatbirdSemanticTone) -> Color {
    switch tone {
    case .info, .accent:
      return entry.accentChrome
    case .success:
      return CatbirdSRGBColor.semanticSuccessColor
    case .warning:
      return CatbirdSRGBColor.semanticWarningColor
    case .danger:
      return CatbirdSRGBColor.semanticDangerColor
    case .neutral:
      return entry.textSecondary
    case .encryptionShield:
      return CatbirdSRGBColor.semanticEncryptionShieldColor
    }
  }

  // MARK: - Shadow Token

  /// Theme-aware elevation shadow color (clear on OLED True Black where drop shadows disappear).
  func shadowColor() -> Color {
    entry.shadowColor
  }

  /// Subtle top-to-bottom dark scrim over profile banners for navigation chrome legibility.
  var bannerScrimGradient: LinearGradient {
    LinearGradient(
      colors: [
        Color.black.opacity(0.32),
        Color.black.opacity(0.12),
        Color.clear
      ],
      startPoint: .top,
      endPoint: .bottom
    )
  }

  /// Quiet accent wash shown when a profile banner is missing or still loading.
  var bannerFallbackTint: Color {
    accentChrome.opacity(0.25)
  }

  /// High-contrast foreground color on `semantic(.danger)` surfaces (e.g. LIVE badge).
  var onDanger: Color {
    Color.white
  }

  /// Translucent dark scrim behind compact media corner badges (e.g. ALT, GIF).
  var mediaOverlayScrim: Color {
    Color.black.opacity(isHighContrast ? 0.82 : 0.65)
  }

  /// High-contrast foreground color drawn over `mediaOverlayScrim`.
  var onMediaOverlay: Color {
    Color.white
  }

  // MARK: - Resolvers

  static func resolve(
    themeManager: ThemeManager?,
    colorScheme: ColorScheme,
    contrast: ColorSchemeContrast = .standard
  ) -> CatbirdThemeColors {
    let effectiveScheme = themeManager?.effectiveColorScheme(for: colorScheme) ?? colorScheme
    let darkMode = themeManager?.darkThemeMode ?? .dim
    let accent = themeManager?.currentAccentColor ?? .catbird
    return CatbirdThemeColors(
      colorScheme: effectiveScheme,
      darkThemeMode: darkMode,
      accentOption: accent,
      isHighContrast: contrast == .increased
    )
  }

  static func resolve(
    colorScheme: ColorScheme,
    darkThemeMode: ThemeManager.DarkThemeMode = .dim,
    accent: AccentColorOption = .catbird,
    isHighContrast: Bool = false
  ) -> CatbirdThemeColors {
    CatbirdThemeColors(
      colorScheme: colorScheme,
      darkThemeMode: darkThemeMode,
      accentOption: accent,
      isHighContrast: isHighContrast
    )
  }
  /// Shared default theme backing `EnvironmentValues.catbirdTheme` when no explicit theme is injected.
  static let environmentDefault = CatbirdThemeColors.resolve(
    colorScheme: .light,
    darkThemeMode: .dim,
    accent: .catbird,
    isHighContrast: false
  )
}

extension EnvironmentValues {
  @Entry var catbirdTheme: CatbirdThemeColors = .environmentDefault
}

// MARK: - Theme Color System (Legacy Bridges Backed by Brand.color)

/// Text style variations for different hierarchy levels
enum TextStyle {
    case primary
    case secondary
    case tertiary
    case disabled
}

/// Color elevation levels for creating depth hierarchy
enum ColorElevation: Int {
    case base = 0
    case low = 1
    case medium = 2
    case high = 3
    case modal = 4
    case popover = 5
}

// MARK: - Color Extensions

extension Color {
    
    // MARK: - Dynamic Background Colors
    
    /// Primary background color that adapts to theme (`Brand.color.dim.background` / `Brand.color.trueBlack.background`).
    static func dynamicBackground(_ themeManager: ThemeManager, currentScheme: ColorScheme) -> Color {
        let colorScheme = themeManager.effectiveColorScheme(for: currentScheme)
        
        switch (colorScheme, themeManager.darkThemeMode) {
        case (.dark, .black):
            return CatbirdSRGBColor.trueBlackBackgroundColor
        case (.dark, .dim):
            return CatbirdSRGBColor.dimBackgroundColor
        default:
            return systemBackground
        }
    }
    
    /// Secondary background color that adapts to theme (`Brand.color.dim.surfaceContainer` / `Brand.color.trueBlack.surfaceContainer`).
    static func dynamicSecondaryBackground(_ themeManager: ThemeManager, currentScheme: ColorScheme) -> Color {
        let colorScheme = themeManager.effectiveColorScheme(for: currentScheme)
        
        switch (colorScheme, themeManager.darkThemeMode) {
        case (.dark, .black):
            return CatbirdSRGBColor.trueBlackSurfaceContainerColor
        case (.dark, .dim):
            return CatbirdSRGBColor.dimSurfaceContainerColor
        default:
            return secondarySystemBackground
        }
    }
    
    /// Tertiary background color that adapts to theme (`Brand.color.dim.surfaceContainerHigh` / `Brand.color.trueBlack.surfaceContainerHigh`).
    static func dynamicTertiaryBackground(_ themeManager: ThemeManager, currentScheme: ColorScheme) -> Color {
        let colorScheme = themeManager.effectiveColorScheme(for: currentScheme)
        
        switch (colorScheme, themeManager.darkThemeMode) {
        case (.dark, .black):
            return CatbirdSRGBColor.trueBlackSurfaceContainerHighColor
        case (.dark, .dim):
            return CatbirdSRGBColor.dimSurfaceContainerHighColor
        default:
            return tertiarySystemBackground
        }
    }
    
    /// Grouped background color for list backgrounds
    static func dynamicGroupedBackground(_ themeManager: ThemeManager, currentScheme: ColorScheme) -> Color {
        let colorScheme = themeManager.effectiveColorScheme(for: currentScheme)
        
        switch (colorScheme, themeManager.darkThemeMode) {
        case (.dark, .black):
            return CatbirdSRGBColor.trueBlackBackgroundColor
        case (.dark, .dim):
            return CatbirdSRGBColor.dimBackgroundColor
        default:
            return systemGroupedBackground
        }
    }
    
    /// Row background for a grouped list (a `Form`) drawn over `dynamicGroupedBackground`: the
    /// system's grouped row color in light mode, and a raised card above the Dim or Black background.
    static func dynamicGroupedRowBackground(_ themeManager: ThemeManager, currentScheme: ColorScheme) -> Color {
        guard themeManager.effectiveColorScheme(for: currentScheme) == .dark else {
            return secondarySystemGroupedBackground
        }
        return elevatedBackground(themeManager, elevation: .low, currentScheme: currentScheme)
    }
    
    // MARK: - Elevated Backgrounds (with hierarchy)
    
    /// Elevated background with proper hierarchy for depth (`Brand.color.dim` / `Brand.color.trueBlack`).
    static func elevatedBackground(_ themeManager: ThemeManager, elevation: ColorElevation = .low, currentScheme: ColorScheme) -> Color {
        let colorScheme = themeManager.effectiveColorScheme(for: currentScheme)
        guard colorScheme == .dark else {
            return lightElevatedBackground(elevation)
        }
        return darkElevatedBackground(elevation, isTrueBlack: themeManager.darkThemeMode == .black)
    }

    private static func lightElevatedBackground(_ elevation: ColorElevation) -> Color {
        switch elevation {
        case .base:
            return systemBackground
        case .low, .medium:
            return secondarySystemBackground
        case .high, .modal, .popover:
            return tertiarySystemBackground
        }
    }

    private static func darkElevatedBackground(_ elevation: ColorElevation, isTrueBlack: Bool) -> Color {
        switch (isTrueBlack, elevation) {
        case (true, .base): return CatbirdSRGBColor.trueBlackBackgroundColor
        case (true, .low): return CatbirdSRGBColor.trueBlackSurfaceColor
        case (true, .medium): return CatbirdSRGBColor.trueBlackSurfaceContainerColor
        case (true, .high), (true, .modal), (true, .popover): return CatbirdSRGBColor.trueBlackSurfaceContainerHighColor
        case (false, .base): return CatbirdSRGBColor.dimBackgroundColor
        case (false, .low): return CatbirdSRGBColor.dimSurfaceColor
        case (false, .medium): return CatbirdSRGBColor.dimSurfaceContainerColor
        case (false, .high), (false, .modal), (false, .popover): return CatbirdSRGBColor.dimSurfaceContainerHighColor
        }
    }
    
    // MARK: - Text Colors
    
    /// Dynamic text color with proper contrast for readability
    static func dynamicText(_ themeManager: ThemeManager, style: TextStyle = .primary, currentScheme: ColorScheme, increaseContrast: Bool = false) -> Color {
        let theme = CatbirdThemeColors.resolve(
            themeManager: themeManager,
            colorScheme: currentScheme,
            contrast: increaseContrast ? .increased : .standard
        )
        let role: CatbirdTextRoleColor = {
            switch style {
            case .primary: return .primary
            case .secondary: return .secondary
            case .tertiary: return .tertiary
            case .disabled: return .disabled
            }
        }()
        return theme.text(role)
    }
    
    // MARK: - Separator Colors
    
    /// Dynamic separator color
    static func dynamicSeparator(_ themeManager: ThemeManager, currentScheme: ColorScheme, increaseContrast: Bool = false) -> Color {
        let theme = CatbirdThemeColors.resolve(
            themeManager: themeManager,
            colorScheme: currentScheme,
            contrast: increaseContrast ? .increased : .standard
        )
        return theme.border(increaseContrast ? .prominent : .subtle)
    }
    
    // MARK: - Border Colors
    
    /// Dynamic border color for cards and containers
    static func dynamicBorder(_ themeManager: ThemeManager, isProminent: Bool = false, currentScheme: ColorScheme, increaseContrast: Bool = false) -> Color {
        let theme = CatbirdThemeColors.resolve(
            themeManager: themeManager,
            colorScheme: currentScheme,
            contrast: increaseContrast ? .increased : .standard
        )
        return theme.border(isProminent || increaseContrast ? .prominent : .subtle)
    }
    
    // MARK: - Special Purpose Colors
    
    /// Glass overlay color for blur effects
    static func glassOverlay(_ themeManager: ThemeManager, intensity: GlassIntensity = .medium, currentScheme: ColorScheme) -> Color {
        let colorScheme = themeManager.effectiveColorScheme(for: currentScheme)
        
        if colorScheme == .dark && themeManager.darkThemeMode == .black {
            // No glass effect in true black mode
            return Color.clear
        }
        
        switch intensity {
        case .subtle:
            return Color.white.opacity(0.05)
        case .medium:
            return Color.white.opacity(0.08)
        case .strong:
            return Color.white.opacity(0.12)
        }
    }
    
    /// Shadow color that adapts to theme
    static func dynamicShadow(_ themeManager: ThemeManager, currentScheme: ColorScheme) -> Color {
        CatbirdThemeColors.resolve(themeManager: themeManager, colorScheme: currentScheme).shadowColor()
    }
    
    // MARK: - Cross-Platform System Colors

    static let systemBackground = Color(platformColor: PlatformColor.platformSystemBackground)
    static let secondarySystemBackground = Color(platformColor: PlatformColor.platformSecondarySystemBackground)
    static let tertiarySystemBackground = Color(platformColor: PlatformColor.platformTertiarySystemBackground)
    static let systemGroupedBackground = Color(platformColor: PlatformColor.platformSystemGroupedBackground)
    static let secondarySystemGroupedBackground = Color(platformColor: PlatformColor.platformSecondarySystemGroupedBackground)
    static let label = Color(platformColor: PlatformColor.platformLabel)
    static let secondaryLabel = Color(platformColor: PlatformColor.platformSecondaryLabel)
    static let tertiaryLabel = Color(platformColor: PlatformColor.platformTertiaryLabel)
    static let quaternaryLabel = Color(platformColor: PlatformColor.platformQuaternaryLabel)
    static let quaternarySystemFill = Color(platformColor: PlatformColor.platformQuaternarySystemFill)
    static let systemBlue = Color(platformColor: PlatformColor.platformSystemBlue)
    static let systemRed = Color(platformColor: PlatformColor.platformSystemRed)
    static let systemGreen = Color(platformColor: PlatformColor.platformSystemGreen)
    static let systemOrange = Color(platformColor: PlatformColor.platformSystemOrange)
    static let systemYellow = Color(platformColor: PlatformColor.platformSystemYellow)
    static let systemPink = Color(platformColor: PlatformColor.platformSystemPink)
    static let systemPurple = Color(platformColor: PlatformColor.platformSystemPurple)
    static let systemTeal = Color(platformColor: PlatformColor.platformSystemTeal)
    static let systemIndigo = Color(platformColor: PlatformColor.platformSystemIndigo)
    static let systemBrown = Color(platformColor: PlatformColor.platformSystemBrown)
    static let systemGray = Color(platformColor: PlatformColor.platformSystemGray)
    static let systemGray2 = Color(platformColor: PlatformColor.platformSystemGray2)
    static let systemGray4 = Color(platformColor: PlatformColor.platformSystemGray4)
  // periphery:ignore - EnhancedTextEditor uses Color.systemGray6 on macOS; the Periphery scan builds for iOS.
    static let systemGray6 = Color(platformColor: PlatformColor.platformSystemGray6)
    static let separator = Color(platformColor: PlatformColor.platformSeparator)
    static let opaqueSeparator = Color(platformColor: PlatformColor.platformOpaqueSeparator)
}

// MARK: - Theme Color Cache

/// Performance optimization: Cache calculated colors with lock-based thread safety
/// Uses OSAllocatedUnfairLock for minimal blocking (nanoseconds) - much faster than DispatchQueue.sync
class ThemeColorCache {
    static let shared = ThemeColorCache()

    private var cache: [String: Color] = [:]
    private let lock = OSAllocatedUnfairLock()

    func color(for key: String, generator: () -> Color) -> Color {
        let cached: Color? = lock.withLock { cache[key] }
        if let cached = cached {
            return cached
        }

        let color = generator()
        lock.withLock { cache[key] = color }
        return color
    }

    func invalidate() {
        lock.withLock { cache.removeAll() }
    }

    /// Selectively invalidate cache entries for a specific theme
    func invalidateTheme(_ theme: String) {
        lock.withLock {
            cache = cache.filter { !$0.key.hasPrefix(theme) && !$0.key.hasPrefix("dynamic") }
        }
    }
}

// MARK: - Accessibility Color Extensions

extension Color {
    /// Adaptive background color that respects contrast settings
    static func adaptiveBackground(appState: AppState?, defaultColor: Color) -> Color {
        let increaseContrast = appState?.appSettings.effectiveIncreaseContrast ?? false
        return increaseContrast ? defaultColor.opacity(0.95) : defaultColor
    }
    
    /// Adaptive foreground color that respects contrast settings
    static func adaptiveForeground(appState: AppState?, defaultColor: Color) -> Color {
        let increaseContrast = appState?.appSettings.effectiveIncreaseContrast ?? false
        return increaseContrast ? .primary : defaultColor
    }
    
    /// Adaptive border color that respects contrast settings
    static func adaptiveBorder(appState: AppState?) -> Color {
        let increaseContrast = appState?.appSettings.effectiveIncreaseContrast ?? false
        return increaseContrast ? .primary.opacity(0.3) : .gray.opacity(0.2)
    }
    
    /// Adaptive text color that respects contrast settings
    static func adaptiveText(appState: AppState?, themeManager: ThemeManager, style: TextStyle = .primary, currentScheme: ColorScheme) -> Color {
        let increaseContrast = appState?.appSettings.effectiveIncreaseContrast ?? false
        return dynamicText(themeManager, style: style, currentScheme: currentScheme, increaseContrast: increaseContrast)
    }

    /// Adaptive text color variant that accepts AppSettings directly
    static func adaptiveText(appSettings: AppSettings?, themeManager: ThemeManager, style: TextStyle = .primary, currentScheme: ColorScheme) -> Color {
        let increaseContrast = appSettings?.effectiveIncreaseContrast ?? false
        return dynamicText(themeManager, style: style, currentScheme: currentScheme, increaseContrast: increaseContrast)
    }
    
    /// Adaptive border color that respects theme and contrast settings
    static func adaptiveBorder(appState: AppState?, themeManager: ThemeManager, isProminent: Bool = false, currentScheme: ColorScheme) -> Color {
        let increaseContrast = appState?.appSettings.effectiveIncreaseContrast ?? false
        return dynamicBorder(themeManager, isProminent: isProminent, currentScheme: currentScheme, increaseContrast: increaseContrast)
    }
    
    /// Adaptive separator color that respects contrast settings
    static func adaptiveSeparator(appState: AppState?, themeManager: ThemeManager, currentScheme: ColorScheme) -> Color {
        let increaseContrast = appState?.appSettings.effectiveIncreaseContrast ?? false
        return dynamicSeparator(themeManager, currentScheme: currentScheme, increaseContrast: increaseContrast)
    }
}

// MARK: - UIColor / NSColor Extensions

#if os(iOS)
extension UIColor {
    
    /// Convert our theme system colors to UIColor for UIKit components
    static func themed(_ color: (ThemeManager) -> Color, with themeManager: ThemeManager) -> UIColor {
        return UIColor(color(themeManager))
    }
    
    /// Helper to create dynamic colors that respond to theme changes
    static func dynamicThemed(
        light: @escaping () -> UIColor,
        dark: @escaping (ThemeManager.DarkThemeMode) -> UIColor
    ) -> UIColor {
        return UIColor { traitCollection in
            if traitCollection.userInterfaceStyle == .dark {
                return dark(.dim)
            } else {
                return light()
            }
        }
    }
}
#elseif os(macOS)
extension NSColor {
    /// Convert our theme system colors to NSColor for macOS components
    static func themed(_ color: (ThemeManager) -> Color, with themeManager: ThemeManager) -> NSColor {
        return NSColor(color(themeManager))
    }
    
    /// Helper to create dynamic colors that respond to theme changes
    static func dynamicThemed(
        light: @escaping () -> NSColor,
        dark: @escaping (ThemeManager.DarkThemeMode) -> NSColor
    ) -> NSColor {
        return NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return dark(.dim)
            } else {
                return light()
            }
        }
    }
}
#endif
