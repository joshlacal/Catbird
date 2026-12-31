import SwiftUI

/// Section header that labels where a group of settings is stored, using a badge
/// instead of a text suffix.
struct FeedSettingsSourceHeader: View {
  enum Source { case synced, thisDevice }
  let title: LocalizedStringKey
  let source: Source

  var body: some View {
    HStack(spacing: Space.sm) {
      Text(title)
      switch source {
      case .synced: CatbirdBadge("Synced", tone: .info)
      case .thisDevice: CatbirdBadge("This Device", tone: .neutral)
      }
    }
  }
}

/// Keep the full selected source visible and tappable at accessibility sizes.
struct TrendingSourceLabel: View {
  @Environment(\.catbirdTheme) private var theme
  let source: TrendingTopicsSource

  static func value(for source: TrendingTopicsSource) -> Text {
    switch source {
    case .communities: Text("Your Communities")
    case .global: Text("Global")
    }
  }

  var body: some View {
    HStack(spacing: Space.md) {
      VStack(alignment: .leading, spacing: Space.xs) {
        Text("Trending Topics Source")
          .appFont(AppTextRole.body)
        Self.value(for: source)
          .appFont(AppTextRole.subheadline)
      }
      .foregroundStyle(theme.text(.primary))
      .multilineTextAlignment(.leading)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      Image(systemName: "chevron.up.chevron.down")
        .imageScale(.small)
        .accessibilityHidden(true)
    }
    .frame(minHeight: ControlHeight.minHitTarget)
    .contentShape(Rectangle())
  }
}
