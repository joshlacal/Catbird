#if os(iOS)
import SwiftUI
import UIKit

// MARK: - App UIFont

/// UIKit fonts resolved from the app's font settings the same way `appFont` resolves SwiftUI fonts:
/// size scale, font design, monospaced digits, and Dynamic Type capped at the user's limit.
enum AppUIFont {
  private struct CacheKey: Hashable {
    let baseSizeBits: UInt64
    let weightBits: UInt64
    let packedFlags: UInt64
    let customTextStyle: String?
  }

  private static let cacheLimit = 512
  @MainActor private static var fontCache: [CacheKey: UIFont] = Dictionary(minimumCapacity: 64)
  @MainActor private static var maxPointSizeCache: [UInt16: CGFloat] = Dictionary(minimumCapacity: 32)

  @MainActor
  static func clearCache() {
    fontCache.removeAll(keepingCapacity: true)
    maxPointSizeCache.removeAll(keepingCapacity: true)
  }

    /// Apply in the owning view’s trait environment. UIKit can replace title
    /// attributes on a state change, so preserve its disabled and highlighted colors.
    @MainActor
    static func applySubheadline(
      to button: UIButton, using fonts: FontManager, weight: UIFont.Weight, boldText: Bool? = nil
    ) {
      let titleFont = font(
        fonts, size: Typography.Size.subheadline, weight: weight, textStyle: .subheadline, boldText: boldText)
      let kerning = fonts.letterSpacingValue
      button.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
        var styled = attributes
        styled.font = titleFont
        styled.kern = kerning
        return styled
      }
    }

    /// Bold Text draws every weight one step heavier, by the steps `AppFontModifier` takes.
    private static func adjustFontWeight(_ weight: UIFont.Weight, boldText: Bool) -> UIFont.Weight {
      guard boldText else { return weight }
      return switch weight {
      case .ultraLight: .light
      case .thin: .regular
      case .light: .medium
      case .semibold: .bold
      case .bold: .heavy
      case .heavy, .black: .black
      default: .semibold
      }
    }

    /// `weight` is the weight without Bold Text, which draws it one step heavier. `fontManager` says
    /// whether Bold Text is on unless `boldText` does: a view that also reads it from its traits passes
    /// whether either is on, and one whose `weight` already includes the step passes false.
    @MainActor
    static func font(
      _ fontManager: FontManager, size: CGFloat, weight: UIFont.Weight,
      textStyle: UIFont.TextStyle, monospacedDigits: Bool = false, boldText: Bool? = nil
    ) -> UIFont {
      let snapshot = fontManager.activeTypographySnapshot
      let weight = adjustFontWeight(weight, boldText: boldText ?? snapshot.effectiveBoldText)
    let baseSize = size * snapshot.sizeScale

    let appCategory = UIApplication.shared.preferredContentSizeCategory
    let currentTrait = UITraitCollection.current
    let traitCategory = currentTrait.preferredContentSizeCategory

    let activeCategory: UIContentSizeCategory
    let explicitTraitCategory: UIContentSizeCategory?
    #if DEBUG
    if let overridden = FontManager.overrideContentSizeCategory {
      activeCategory = overridden
      explicitTraitCategory = overridden
    } else if traitCategory != .unspecified && traitCategory != appCategory {
      activeCategory = traitCategory
      explicitTraitCategory = traitCategory
    } else {
      activeCategory = appCategory
      explicitTraitCategory = nil
    }
    #else
    if traitCategory != .unspecified && traitCategory != appCategory {
      activeCategory = traitCategory
      explicitTraitCategory = traitCategory
    } else {
      activeCategory = appCategory
      explicitTraitCategory = nil
    }
    #endif

    let isLegibilityBold =
      currentTrait.legibilityWeight == .bold || UIAccessibility.isBoldTextEnabled
    let (styleCode, customStyleRaw) = textStyleCode(for: textStyle)
    let categoryCode = contentSizeCategoryCode(activeCategory)

    var packed: UInt64 = UInt64(snapshot.designOrdinal)
    if monospacedDigits { packed |= (1 << 3) }
    if snapshot.dynamicTypeEnabled { packed |= (1 << 4) }
    if explicitTraitCategory != nil { packed |= (1 << 5) }
    if isLegibilityBold { packed |= (1 << 6) }
    packed |= UInt64(styleCode) << 8
    packed |= UInt64(snapshot.dynamicTypeLimitOrdinal) << 16
    packed |= UInt64(categoryCode) << 24

    let key = CacheKey(
      baseSizeBits: Double(baseSize).bitPattern,
      weightBits: Double(weight.rawValue).bitPattern,
      packedFlags: packed,
      customTextStyle: customStyleRaw
    )

    if let cached = fontCache[key] {
      return cached
    }

    var descriptor = UIFont.systemFont(ofSize: baseSize, weight: weight).fontDescriptor
    if let designed = descriptor.withDesign(systemDesign(snapshot.design)) {
      descriptor = designed
    }
    if monospacedDigits {
      descriptor = descriptor.addingAttributes([
        .featureSettings: [[
          UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
          UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector,
        ]]
      ])
    }
    let unscaledFont = UIFont(descriptor: descriptor, size: baseSize)
    let resolved: UIFont
    if !snapshot.dynamicTypeEnabled {
      resolved = unscaledFont
    } else {
      let metrics = UIFontMetrics(forTextStyle: textStyle)
      let traitOverride = explicitTraitCategory.map {
        UITraitCollection(preferredContentSizeCategory: $0)
      }
      if let limit = snapshot.dynamicTypeLimit {
        let maximum = maximumPointSize(
          for: textStyle,
          styleCode: styleCode,
          limit: limit,
          limitOrdinal: snapshot.dynamicTypeLimitOrdinal
        )
        if let traitOverride {
          resolved = metrics.scaledFont(
            for: unscaledFont,
            maximumPointSize: maximum,
            compatibleWith: traitOverride
          )
        } else {
          resolved = metrics.scaledFont(for: unscaledFont, maximumPointSize: maximum)
        }
      } else if let traitOverride {
        resolved = metrics.scaledFont(for: unscaledFont, compatibleWith: traitOverride)
      } else {
        resolved = metrics.scaledFont(for: unscaledFont)
      }
    }

    if fontCache.count >= cacheLimit {
      fontCache.removeAll(keepingCapacity: true)
    }
    fontCache[key] = resolved
    return resolved
  }

  @MainActor
  private static func maximumPointSize(
    for textStyle: UIFont.TextStyle,
    styleCode: UInt8,
    limit: CrossPlatformContentSizeCategory,
    limitOrdinal: UInt8
  ) -> CGFloat {
    if styleCode != 0 {
      let maxKey = (UInt16(styleCode) << 8) | UInt16(limitOrdinal)
      if let cached = maxPointSizeCache[maxKey] {
        return cached
      }
      let value = UIFont.preferredFont(
        forTextStyle: textStyle,
        compatibleWith: UITraitCollection(preferredContentSizeCategory: limit.uiContentSizeCategory)
      ).pointSize
      maxPointSizeCache[maxKey] = value
      return value
    }
    return UIFont.preferredFont(
      forTextStyle: textStyle,
      compatibleWith: UITraitCollection(preferredContentSizeCategory: limit.uiContentSizeCategory)
    ).pointSize
  }

  static func systemDesign(_ design: Font.Design) -> UIFontDescriptor.SystemDesign {
    switch design {
    case .serif: .serif
    case .rounded: .rounded
    case .monospaced: .monospaced
    default: .default
    }
  }

    /// System environment font for `textStyle` at `contentSize`, mirroring SwiftUI's default
    /// environment font so UIKit native rows match hosted SwiftUI chrome metrics.
    static func systemEnvironmentFont(
      forTextStyle style: UIFont.TextStyle = .body,
      contentSize: UIContentSizeCategory
    ) -> UIFont {
      UIFont.preferredFont(
        forTextStyle: style,
        compatibleWith: UITraitCollection(preferredContentSizeCategory: contentSize)
      )
    }

  private static func textStyleCode(for style: UIFont.TextStyle) -> (UInt8, String?) {
    switch style {
    case .body: return (1, nil)
    case .headline: return (2, nil)
    case .subheadline: return (3, nil)
    case .footnote: return (4, nil)
    case .caption1: return (5, nil)
    case .caption2: return (6, nil)
    case .callout: return (7, nil)
    case .title1: return (8, nil)
    case .title2: return (9, nil)
    case .title3: return (10, nil)
    case .largeTitle: return (11, nil)
    case .extraLargeTitle: return (12, nil)
    case .extraLargeTitle2: return (13, nil)
    default: return (0, style.rawValue)
    }
  }

  private static func contentSizeCategoryCode(_ category: UIContentSizeCategory) -> UInt8 {
    switch category {
    case .extraSmall: return 1
    case .small: return 2
    case .medium: return 3
    case .large: return 4
    case .extraLarge: return 5
    case .extraExtraLarge: return 6
    case .extraExtraExtraLarge: return 7
    case .accessibilityMedium: return 8
    case .accessibilityLarge: return 9
    case .accessibilityExtraLarge: return 10
    case .accessibilityExtraExtraLarge: return 11
    case .accessibilityExtraExtraExtraLarge: return 12
    default: return 0
    }
  }
}

// MARK: - App Line Height

/// Where UIKit draws text that has a constant line height, so it lands where SwiftUI's `Text`
/// draws it under `View.lineHeight(.multiple(factor:))` (`AppLineHeightModifier`).
///
/// Both renderers put consecutive baselines `lineHeight` apart and make `n` lines `n × lineHeight`
/// tall (SwiftUI rounds the total up to a whole pixel, as it does every text height). They differ
/// in where the first baseline sits: SwiftUI puts it one point size below the top of the text,
/// whatever the font's ascent and the line height; TextKit (`UILabel`, `boundingRect`,
/// `UITextView`) puts it one descent above the bottom of the first line. `glyphOffset` is how far
/// UIKit's text moves down to draw where SwiftUI does. Ink outside the lines (accents above the
/// first, descenders below the last) is drawn in both: `UILabel` draws past its bounds.
///
/// The text is assumed to have no line spacing, as "Tight" adds none.
struct AppLineHeightPlacement: Equatable, Sendable {
  /// The distance between two baselines.
  let lineHeight: CGFloat
  let glyphOffset: CGFloat

  static func resolve(font: UIFont, factor: CGFloat) -> AppLineHeightPlacement {
    placement(lineHeight: factor * font.pointSize, font: font)
  }

  /// `font.descender` is negative: TextKit's first baseline is `lineHeight + descender` down.
  private static func placement(lineHeight: CGFloat, font: UIFont) -> AppLineHeightPlacement {
    AppLineHeightPlacement(lineHeight: lineHeight, glyphOffset: font.pointSize - (lineHeight + font.descender))
  }

  /// The height of `lines` lines with no line spacing.
  func height(lines: Int) -> CGFloat {
    CGFloat(lines) * lineHeight
  }

  /// Gives every line of `paragraph` this line height.
  func apply(to paragraph: NSMutableParagraphStyle) {
    paragraph.minimumLineHeight = lineHeight
    paragraph.maximumLineHeight = lineHeight
  }

  /// The frame of a `UILabel` that draws the lines a SwiftUI `Text` at `textFrame` draws: lower by
  /// `glyphOffset`, and higher by half of what `textFrame` adds to its whole lines. `Text` draws
  /// from the top of a frame rounded up to whole pixels, where `UILabel` centers its text.
  func labelFrame(textFrame: CGRect) -> CGRect {
    let lines = (textFrame.height / lineHeight + 0.001).rounded(.down)
    let excess = max(0, textFrame.height - lines * lineHeight)
    return textFrame.offsetBy(dx: 0, dy: glyphOffset - excess / 2)
  }
}

extension AppLineHeightPlacement {
  /// The placement `text` was built with: the constant line height of its first paragraph and
  /// the font it starts with. Nil when its lines take their fonts' own heights.
  init?(of text: NSAttributedString?) {
    guard let text, text.length > 0,
      let paragraph = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle,
      paragraph.maximumLineHeight > 0, paragraph.minimumLineHeight == paragraph.maximumLineHeight,
      let font = text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
    else { return nil }
    self = Self.placement(lineHeight: paragraph.maximumLineHeight, font: font)
  }
}
#endif
