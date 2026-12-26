import SwiftUI

enum TrendingTopicCategoryStyle {
  private struct Style {
    let symbol: String
    let hue: CatbirdHue
    let name: String?
  }

  /// One symbol and hue per getTrends category, including legacy and alias values. Cinnamon is
  /// left out: it means "new for you".
  private static func style(for category: String?) -> Style {
    switch category?.lowercased() {
    case "culture":
      return Style(
        symbol: "theatermasks",
        hue: .mulberry,
        name: String(localized: "Culture", comment: "Trending topic category name")
      )
    case "entertainment", "pop-culture":
      return Style(
        symbol: "popcorn",
        hue: .thistle,
        name: String(localized: "Entertainment", comment: "Trending topic category name")
      )
    case "politics":
      return Style(
        symbol: "building.columns",
        hue: .slate,
        name: String(localized: "Politics", comment: "Trending topic category name")
      )
    case "news":
      return Style(
        symbol: "newspaper",
        hue: .rosehip,
        name: String(localized: "News", comment: "Trending topic category name")
      )
    case "world":
      return Style(
        symbol: "newspaper",
        hue: .rosehip,
        name: String(localized: "World", comment: "Trending topic category name")
      )
    case "sports":
      return Style(
        symbol: "figure.basketball",
        hue: .goldenrod,
        name: String(localized: "Sports", comment: "Trending topic category name")
      )
    case "video-games", "gaming":
      return Style(
        symbol: "gamecontroller",
        hue: .laurel,
        name: String(localized: "Video Games", comment: "Trending topic category name")
      )
    case "science-tech":
      return Style(
        symbol: "atom",
        hue: .pond,
        name: String(localized: "Science & Tech", comment: "Trending topic category name")
      )
    case "science":
      return Style(
        symbol: "atom",
        hue: .pond,
        name: String(localized: "Science", comment: "Trending topic category name")
      )
    case "tech", "technology":
      return Style(
        symbol: "cpu",
        hue: .sky,
        name: String(localized: "Tech", comment: "Trending topic category name")
      )
    case "business":
      return Style(
        symbol: "chart.line.uptrend.xyaxis",
        hue: .bark,
        name: String(localized: "Business", comment: "Trending topic category name")
      )
    case "economy":
      return Style(
        symbol: "chart.line.uptrend.xyaxis",
        hue: .bark,
        name: String(localized: "Economy", comment: "Trending topic category name")
      )
    case "finance":
      return Style(
        symbol: "chart.line.uptrend.xyaxis",
        hue: .bark,
        name: String(localized: "Finance", comment: "Trending topic category name")
      )
    case "health":
      return Style(
        symbol: "cross.case",
        hue: .rosehip,
        name: String(localized: "Health", comment: "Trending topic category name")
      )
    case "music":
      return Style(
        symbol: "music.note",
        hue: .thistle,
        name: String(localized: "Music", comment: "Trending topic category name")
      )
    case "weather":
      return Style(
        symbol: "cloud.sun",
        hue: .sky,
        name: String(localized: "Weather", comment: "Trending topic category name")
      )
    case "art_culture":
      return Style(
        symbol: "paintpalette",
        hue: .mulberry,
        name: String(localized: "Art & Culture", comment: "Trending topic category name")
      )
    case "community_meta":
      return Style(
        symbol: "person.2",
        hue: .laurel,
        name: String(localized: "Community", comment: "Trending topic category name")
      )
    case "other":
      return Style(
        symbol: "sparkles",
        hue: .goldenrod,
        name: String(localized: "Trending", comment: "Fallback trending topic category name")
      )
    default:
      return Style(symbol: "number", hue: .slate, name: nil)
    }
  }

  static func symbol(for category: String?) -> String { style(for: category).symbol }

  static func hue(for category: String?) -> CatbirdHue { style(for: category).hue }

  static func name(for category: String) -> String {
    style(for: category).name ?? category.replacingOccurrences(of: "-", with: " ").localizedCapitalized
  }
}

/// A decorative category mark occupies the same leading position as a post avatar.
struct TrendingTopicCategoryMark: View {
  let category: String?
  private let scaledDiameter: ScaledMetric<CGFloat>

  /// `diameter` is the default-text-size width.
  init(category: String?, diameter: CGFloat = 44) {
    self.category = category
    scaledDiameter = ScaledMetric(wrappedValue: diameter, relativeTo: .title3)
  }

  var body: some View {
    CatbirdKindMark(
      systemImage: TrendingTopicCategoryStyle.symbol(for: category),
      hue: TrendingTopicCategoryStyle.hue(for: category),
      size: min(scaledDiameter.wrappedValue, 60)
    )
  }
}

/// The flag on a topic that is picking up quickly.
struct TrendingTopicHotLabel: View {
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Label("Trending", systemImage: "flame.fill")
      .labelStyle(CatbirdTightLabelStyle())
      .appFont(AppTextRole.caption.weight(.semibold))
      .foregroundStyle(theme.hue(.goldenrod).ink)
      .fixedSize()
  }
}

/// A symbol and its text a hair apart, for flags in a line of small text.
private struct CatbirdTightLabelStyle: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: Space.xs) {
      configuration.icon.accessibilityHidden(true)
      configuration.title
    }
  }
}

struct TrendingTopicHeading: View {
  let title: String
  let category: String?
  var eyebrowOverride: String?
  var size: CGFloat = 22
  var titleLineLimit: Int?
  /// Search rows put media in the leading slot, so their heading omits the category mark.
  var showsMark = true

  @Environment(\.catbirdTheme) private var theme

  private var resolvedEyebrow: String? {
    if let override = eyebrowOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
      return override
    }
    return category.map(TrendingTopicCategoryStyle.name(for:))
  }

  var body: some View {
    HStack(alignment: .top, spacing: Space.sm) {
      if showsMark {
        TrendingTopicCategoryMark(category: category)
      }
      VStack(alignment: .leading, spacing: Space.xs) {
        if let resolvedEyebrow {
          Text(resolvedEyebrow)
            .appFont(AppTextRole.caption.weight(.semibold))
            .foregroundStyle(theme.hue(TrendingTopicCategoryStyle.hue(for: category)).ink)
            .lineLimit(1)
        }
        TrendingTopicTitle(title: title, size: size, lineLimit: titleLineLimit)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}
