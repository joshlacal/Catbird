//
//  CatbirdHue.swift
//  Catbird
//
//  The supporting palette: colors that say what kind of thing something is, such
//  as a notification type, a topic or a Settings category. They are taken from the
//  Gray Catbird and the places it lives, and share one lightness so no kind shouts
//  over another.
//
//  A hue never marks something to tap and never reports status. The accent does
//  the first and the semantic colors do the second.
//

import SwiftUI
#if os(iOS)
  import UIKit
#endif

enum CatbirdHue: Int, CaseIterable, Sendable, Hashable {
  /// Open sky.
  case sky
  /// The bird's own gray-blue plumage.
  case slate
  /// The perch.
  case bark
  /// The patch under the tail: the one warm color on a gray bird.
  case cinnamon
  case goldenrod
  /// The leaves beside the perch.
  case laurel
  case pond
  case thistle
  case mulberry
  case rosehip
}

/// One hue in one appearance.
struct CatbirdHueColors: Sendable, Equatable {
  /// A solid tile. It is the same in every appearance, with white symbols on it.
  let fillSRGB: CatbirdSRGBColor
  /// Symbols, and small text that sits directly on a screen or a card.
  let inkSRGB: CatbirdSRGBColor
  let fill: Color
  let ink: Color
  /// A soft tint behind an `ink` symbol. Translucent, so it sits on any surface.
  let wash: Color

  fileprivate init(fill: CatbirdSRGBColor, ink: CatbirdSRGBColor, isDark: Bool) {
    fillSRGB = fill
    inkSRGB = ink
    self.fill = fill.swiftUIColor
    self.ink = ink.swiftUIColor
    wash = (isDark ? ink : fill).swiftUIColor.opacity(Self.washOpacity(isDark: isDark))
  }

  /// How much of the tint shows through in `wash`.
  static func washOpacity(isDark: Bool) -> Double { isDark ? 0.18 : 0.14 }
}

extension CatbirdHue {
  /// Symbols on `CatbirdHueColors.fill`. White in every appearance and with every accent.
  static let onFill = CatbirdSRGBColor.pureWhite.swiftUIColor

  /// Cinnamon behind an unread count: a shade deeper than its fill, so small white digits read on it.
  static let newCountSRGB = CatbirdSRGBColor(hex: "#C05518") ?? .pureBlack

  func colors(isDark: Bool, isHighContrast: Bool) -> CatbirdHueColors {
    Self.table[rawValue][(isDark ? 2 : 0) + (isHighContrast ? 1 : 0)]
  }

  private struct Swatch {
    let fill, ink, inkHighContrast, darkInk, darkInkHighContrast: CatbirdSRGBColor

    init(_ fill: String, _ ink: String, _ inkHighContrast: String, _ darkInk: String, _ darkInkHighContrast: String) {
      func color(_ hex: String) -> CatbirdSRGBColor { CatbirdSRGBColor(hex: hex) ?? .pureBlack }
      self.fill = color(fill)
      self.ink = color(ink)
      self.inkHighContrast = color(inkHighContrast)
      self.darkInk = color(darkInk)
      self.darkInkHighContrast = color(darkInkHighContrast)
    }
  }

  private var swatch: Swatch {
    switch self {
    case .sky: Swatch("#3C85F7", "#2264C9", "#0047A7", "#81B1FC", "#AFCFFF")
    case .slate: Swatch("#7988A3", "#5B687F", "#414D63", "#A4B1C7", "#C3CEE0")
    case .bark: Swatch("#A38168", "#816149", "#65462F", "#CCA98F", "#E5C8B2")
    case .cinnamon: Swatch("#DA6522", "#AA4B12", "#833400", "#F4996D", "#FFBFA1")
    case .goldenrod: Swatch("#C98406", "#8E5C09", "#6B4404", "#E3A44F", "#F8C484")
    case .laurel: Swatch("#279A69", "#277551", "#025838", "#70C096", "#9CDBB8")
    case .pond: Swatch("#0295A8", "#007281", "#03545F", "#67BCCA", "#96D8E3")
    case .thistle: Swatch("#9174EC", "#7055BF", "#5638A0", "#B4A5F6", "#D0C7FF")
    case .mulberry: Swatch("#D957A9", "#AA3F83", "#8A1E66", "#EE94C7", "#FFB9DF")
    case .rosehip: Swatch("#EE4E60", "#C02F44", "#9C012B", "#FA9397", "#FEBDBD")
    }
  }

  /// By hue, then light, light with more contrast, dark, dark with more contrast.
  private static let table: [[CatbirdHueColors]] = allCases.map { hue in
    let swatch = hue.swatch
    return [
      CatbirdHueColors(fill: swatch.fill, ink: swatch.ink, isDark: false),
      CatbirdHueColors(fill: swatch.fill, ink: swatch.inkHighContrast, isDark: false),
      CatbirdHueColors(fill: swatch.fill, ink: swatch.darkInk, isDark: true),
      CatbirdHueColors(fill: swatch.fill, ink: swatch.darkInkHighContrast, isDark: true)
    ]
  }
}

extension CatbirdThemeColors {
  func hue(_ hue: CatbirdHue) -> CatbirdHueColors {
    hue.colors(isDark: isDark, isHighContrast: isHighContrast)
  }

  /// "New for you": an unread notification or an unread chat. The bird's cinnamon patch, used
  /// small and for nothing else.
  var newMark: Color {
    let cinnamon = hue(.cinnamon)
    return isDark ? cinnamon.ink : cinnamon.fill
  }

  /// `newMark` with a number in it, such as a tab's unread badge. The digits are `CatbirdHue.onFill`.
  var newCount: Color { CatbirdHue.newCountSRGB.swiftUIColor }
}

#if os(iOS)
  extension CatbirdHue {
    /// `CatbirdHueColors` for UIKit rows. They follow dark mode and Increase Contrast by themselves.
    var uiInk: UIColor { Self.uiTable[rawValue].ink }
    var uiWash: UIColor { Self.uiTable[rawValue].wash }
    /// `CatbirdThemeColors.newCount` for UIKit badges.
    static let uiNewCount = UIColor(newCountSRGB.swiftUIColor)

    private static let uiTable: [(ink: UIColor, wash: UIColor)] = allCases.map { hue in
      (ink: hue.dynamicColor(\.ink), wash: hue.dynamicColor(\.wash))
    }

    private func dynamicColor(_ role: KeyPath<CatbirdHueColors, Color>) -> UIColor {
      let resolved = [false, true].map { isDark in
        [false, true].map { UIColor(colors(isDark: isDark, isHighContrast: $0)[keyPath: role]) }
      }
      return UIColor { traits in
        resolved[traits.userInterfaceStyle == .dark ? 1 : 0][traits.accessibilityContrast == .high ? 1 : 0]
      }
    }
  }
#endif

/// A round mark that names the kind of thing beside it: a symbol in a hue's ink on its wash.
/// Decorative, so the row's own text has to say the same thing.
struct CatbirdKindMark: View {
  let systemImage: String
  let hue: CatbirdHue
  var size: CGFloat = AvatarSize.md

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    let colors = theme.hue(hue)
    Image(systemName: systemImage)
      .appFont(fixedSize: size * Self.symbolScale, weight: .semibold)
      .foregroundStyle(colors.ink)
      .frame(width: size, height: size)
      .background(colors.wash, in: Circle())
      .accessibilityHidden(true)
  }

  /// The symbol's point size as a share of the circle.
  static let symbolScale: CGFloat = 0.46
}

/// The dot on something new for you.
struct CatbirdNewDot: View {
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Circle()
      .fill(theme.newMark)
      .frame(width: Space.sm, height: Space.sm)
      .accessibilityHidden(true)
  }
}

/// How many things wait behind a row or button: a circle for one digit, a capsule for more.
struct CatbirdNewCount: View {
  let count: Int
  /// False once everything behind the count has been seen, which makes it an ordinary number.
  var isNew = true

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Text(count, format: .number)
      .appFont(AppTextRole.caption2.weight(.bold).monospacedDigits())
      .lineLimit(1)
      .foregroundStyle(isNew ? CatbirdHue.onFill : theme.onAccent)
      .padding(.horizontal, Space.xs)
      .frame(minWidth: Space.xl, minHeight: Space.xl)
      .background(isNew ? theme.newCount : theme.accentChrome, in: Capsule())
  }
}

#if DEBUG
  /// Every hue, and the marks for new things, for the gallery and the preview below.
  struct CatbirdHueSampler: View {
    var body: some View {
      VStack(alignment: .leading, spacing: Space.lg) {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: AvatarSize.xl))], spacing: Space.md) {
          ForEach(CatbirdHue.allCases, id: \.self) { hue in
            VStack(spacing: Space.xs) {
              CatbirdKindMark(systemImage: "bird.fill", hue: hue)
              Text(verbatim: String(describing: hue))
                .appFont(AppTextRole.caption)
                .lineLimit(1)
            }
          }
        }
        HStack(spacing: Space.md) {
          CatbirdNewDot()
          CatbirdNewCount(count: 3)
          CatbirdNewCount(count: 128)
          CatbirdNewCount(count: 3, isNew: false)
        }
      }
    }
  }

  #Preview("Hues") {
    CatbirdHueSampler()
      .padding(Space.screenMargin)
  }
#endif
