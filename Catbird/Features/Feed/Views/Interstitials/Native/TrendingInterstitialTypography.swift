#if os(iOS)
import UIKit

// MARK: - Trending Interstitial Typography

/// Fonts and scaled metrics of the trending interstitial, resolved the way the SwiftUI
/// presentation resolves them (`appFont`, `scaledCustomFont`, `@ScaledMetric`), once per change
/// of font settings, bold text or content size category.
/// `@unchecked Sendable`: `UIFont` and `UIImage` are immutable and thread-safe.
struct TrendingInterstitialTypography: Equatable, @unchecked Sendable {
    /// "Trending on Bluesky" / "Trending Videos": `appFont(AppTextRole.sectionHeading)`.
  let sectionHeading: UIFont
  /// Topic title: `scaledCustomFont(size: 18, weight: .bold, width: 120, relativeTo: .title3)`.
  let topicTitle: UIFont
  /// Category name: `appFont(AppTextRole.caption)`.
  let categoryName: UIFont
  /// Topic description and the empty-videos message: `appFont(AppTextRole.subheadline)`.
  let subheadline: UIFont
  /// Post count: `appFont(AppTextRole.caption)`.
  let caption: UIFont
  /// "Open The Vids": `appFont(size: 15, weight: .medium, relativeTo: .subheadline)`.
  let videosButton: UIFont
  /// Video author: `appFont(size: 12, weight: .medium, relativeTo: .caption)`.
  let videoAuthor: UIFont
  /// Options ellipsis glyph: `appFont(AppTextRole.subheadline)`.
  let optionsGlyph: UIFont

    let roleLineSpacing: CGFloat
    /// Match the description's `appFont(.subheadline)` spacing at every size and line spacing setting.
    let topicDescriptionLineSpacing: CGFloat
    let sectionHeadingLineSpacing: CGFloat
    let topicTitleLineSpacing: CGFloat
  let videosButtonLineSpacing: CGFloat
  let videoAuthorLineSpacing: CGFloat
  let kerning: CGFloat
  /// The constant line height every label draws at "Tight" (`AppLineHeightModifier`), as a multiple
  /// of its font's point size; nil at Normal and Relaxed.
  let lineHeightFactor: CGFloat?

  /// `TrendingTopicCategoryMark(diameter: 28)`: `@ScaledMetric(relativeTo: .title3)`.
  let markDiameter: CGFloat
  let markIconPointSize: CGFloat
  /// `TrendingVideosSection.authorHeight` and `authorAvatarSize`.
  let videoAuthorHeight: CGFloat
  let videoAuthorAvatarSize: CGFloat
  /// The small `chevron.right` beside "Open The Vids" (`imageScale(.small)` in its font).
  let disclosureGlyph: UIImage?
  var disclosureGlyphSize: CGSize { disclosureGlyph?.size ?? .zero }
  /// `dynamicTypeSize.isAccessibilitySize`.
  let isAccessibilitySize: Bool
  /// Text frames round to device pixels at this scale.
  let displayScale: CGFloat

  /// Changes whenever any input above changes; part of every layout cache key.
  let generationKey: Int

  static func == (lhs: Self, rhs: Self) -> Bool { lhs.generationKey == rhs.generationKey }

  @MainActor
  static func resolved(fontManager: FontManager, traits: UITraitCollection) -> TrendingInterstitialTypography {
    let category = traits.preferredContentSizeCategory
    let boldText = traits.legibilityWeight == .bold || fontManager.effectiveBoldText
    // The settings themselves, not only the manager's identity and generation: a manager
    // allocated where a released one lived starts at the same generation, and must not be served
    // the released manager's fonts (for example after an account switch). The design is hashed as
    // its UIKit value; describing the SwiftUI `Font.Design` as a string goes through runtime
    // reflection.
    var hasher = Hasher()
    hasher.combine(ObjectIdentifier(fontManager))
    hasher.combine(fontManager.generation)
    hasher.combine(fontManager.sizeScale)
    hasher.combine(AppUIFont.systemDesign(fontManager.fontDesign).rawValue)
    hasher.combine(fontManager.dynamicTypeEnabled)
    hasher.combine(fontManager.dynamicTypeLimit?.uiContentSizeCategory.rawValue)
    hasher.combine(fontManager.lineSpacingMultiplier)
    hasher.combine(fontManager.letterSpacingValue)
    hasher.combine(boldText)
    hasher.combine(category.rawValue)
    hasher.combine(traits.displayScale)
    let key = hasher.finalize()
    if let cached = cache, cached.generationKey == key { return cached }

      func role(_ size: CGFloat, _ weight: UIFont.Weight, _ style: UIFont.TextStyle) -> UIFont {
        AppUIFont.font(fontManager, size: size, weight: weight, textStyle: style, boldText: boldText)
    }
      func wide(_ size: CGFloat, _ style: UIFont.TextStyle, weight: CGFloat = 700) -> UIFont {
        // `FontManager.resolvedFont` for width != 100: the size preference and the font design apply,
        // and Dynamic Type only while enabled, up to its limit.
      UIFont.variableSystemFont(
          size: size * fontManager.sizeScale, weightValue: weight, width: 120,
          scaledFor: fontManager.dynamicTypeEnabled ? style : nil,
          design: AppUIFont.systemDesign(fontManager.fontDesign),
          maxContentSizeCategory: fontManager.dynamicTypeLimit)
    }

    let metrics = { (style: UIFont.TextStyle, value: CGFloat) in
      UIFontMetrics(forTextStyle: style).scaledValue(for: value, compatibleWith: traits)
    }
    let diameter = metrics(.title3, 28)
    let authorLine = (fontManager.dynamicTypeEnabled ? metrics(.caption1, 18) : 18) * fontManager.sizeScale
    let authorLineSpacing = fontManager.getLineSpacing(for: Typography.Size.caption)
    let videosButton = role(Typography.Size.subheadline, .medium, .subheadline)
    let disclosure = UIImage(systemName: "chevron.forward",
      withConfiguration: UIImage.SymbolConfiguration(font: videosButton, scale: .small))

    let resolved = TrendingInterstitialTypography(
        // Bold Text draws a role one step heavier; the topic title's `Font` stays as it is.
        sectionHeading: wide(AppTextRole.sectionHeading.baseSize, .headline, weight: boldText ? 800 : 700),
      topicTitle: wide(18, .title3),
        categoryName: role(Typography.Size.caption, .semibold, .caption1),
      subheadline: role(Typography.Size.subheadline, .medium, .subheadline),
      caption: role(Typography.Size.caption, .medium, .caption1),
      videosButton: videosButton,
      videoAuthor: role(Typography.Size.caption, .medium, .caption1),
      optionsGlyph: role(Typography.Size.subheadline, .medium, .subheadline),
      roleLineSpacing: fontManager.roleLineSpacing,
        topicDescriptionLineSpacing: fontManager.lineSpacing(for: .subheadline),
        sectionHeadingLineSpacing: fontManager.lineSpacing(for: .sectionHeading),
        topicTitleLineSpacing: fontManager.getLineSpacing(for: Typography.Size.body),
      videosButtonLineSpacing: fontManager.getLineSpacing(for: Typography.Size.subheadline),
      videoAuthorLineSpacing: authorLineSpacing,
      kerning: fontManager.letterSpacingValue,
      lineHeightFactor: fontManager.lineHeightFactor,
      markDiameter: min(diameter, 60),
        markIconPointSize: min(diameter, 60) * CatbirdKindMark.symbolScale,
      videoAuthorHeight: max(36, authorLine * 2 + max(0, authorLineSpacing)),
      videoAuthorAvatarSize: min(24, max(16, authorLine)),
      disclosureGlyph: disclosure,
      isAccessibilitySize: category.isAccessibilityCategory,
      displayScale: max(1, traits.displayScale),
      generationKey: key)
    cache = resolved
    return resolved
  }

  @MainActor private static var cache: TrendingInterstitialTypography?
}
#endif
