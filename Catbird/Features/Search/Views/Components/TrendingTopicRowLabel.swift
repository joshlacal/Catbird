import SwiftUI

/// Keep the preview in a fixed slot so a late image never shifts a topic under the pointer. The slot
/// is on the trailing side, where a topic without pictures leaves no hole in front of its title.
struct TrendingTopicRowLabel: View {
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.locale) private var locale

  let item: TrendingTopicDisplayItem

  var body: some View {
    Group {
      if dynamicTypeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: Space.sm) {
          HStack(spacing: Space.md) {
            categoryMark
            artwork
          }
          topicText(item)
        }
      } else {
        #if os(macOS)
          HStack(spacing: Space.md) {
            categoryMark
            topicText(item)
              .frame(maxWidth: .infinity, alignment: .leading)
            artwork
            disclosure
          }
        #else
          HStack(alignment: .top, spacing: Space.md) {
            categoryMark
            VStack(alignment: .leading, spacing: Space.sm) {
              HStack(alignment: .top, spacing: Space.md) {
                topicSummary(item)
                  .frame(maxWidth: .infinity, alignment: .leading)
                artwork
              }
              topicDescription(item)
              TrendingTopicParticipants(link: item.previewKey, actors: item.seedActors)
            }
          }
        #endif
      }
    }
    .padding(.vertical, Space.md)
    .padding(.horizontal, Space.screenMargin)
    .contentShape(Rectangle())
  }

  #if os(macOS)
    private var disclosure: some View {
      Image(systemName: "chevron.forward")
        .appFont(AppTextRole.caption)
        .foregroundStyle(catbirdTheme.text(.tertiary))
        .accessibilityHidden(true)
    }
  #endif

  private var categoryMark: some View {
    TrendingTopicCategoryMark(category: item.category, diameter: AvatarSize.md)
  }

  private var artwork: some View {
    TrendingTopicArtwork(link: item.previewKey, actors: item.seedActors, showParticipants: false)
  }

  private func topicText(_ item: TrendingTopicDisplayItem) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      topicSummary(item)
      topicDescription(item)
      TrendingTopicParticipants(link: item.previewKey, actors: item.seedActors)
    }
  }

  /// Show activity below the title only when the source supplies displayable counts.
  private func topicSummary(_ item: TrendingTopicDisplayItem) -> some View {
    VStack(alignment: .leading, spacing: Space.xs) {
      TrendingTopicHeading(
        title: item.title,
        category: item.category,
        eyebrowOverride: item.eyebrowText,
        showsMark: false
      )
      if let count = item.postCount {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: Space.md) {
            topicStatus(item)
            topicNumbers(item, count: count)
          }
          VStack(alignment: .leading, spacing: Space.xs) {
            topicStatus(item)
            HStack(spacing: Space.md) { topicNumbers(item, count: count) }
          }
          VStack(alignment: .leading, spacing: Space.xs) {
            topicStatus(item)
            topicNumbers(item, count: count)
          }
        }
        .appFont(AppTextRole.caption)
        .foregroundStyle(catbirdTheme.text(.secondary))
      }
    }
  }

  @ViewBuilder
  private func topicDescription(_ item: TrendingTopicDisplayItem) -> some View {
    if let description = item.description {
      Text(description)
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder
  private func topicStatus(_ item: TrendingTopicDisplayItem) -> some View {
    if item.isHot {
      TrendingTopicHotLabel()
    }
  }

  @ViewBuilder
  private func topicNumbers(_ item: TrendingTopicDisplayItem, count: Int) -> some View {
    if item.isCommunity {
      Text(verbatim: ClusterTrendVelocityFormatter.postsLabel(count: count, locale: locale))
        .fixedSize()
      if let authors = item.authorsCount {
        Text(verbatim: ClusterTrendVelocityFormatter.authorsLabel(count: authors, locale: locale))
          .fixedSize()
      }
      if let lift = item.lift,
        let liftText = ClusterTrendVelocityFormatter.liftBadgeText(lift: lift, locale: locale)
      {
        Label {
          Text(verbatim: liftText)
        } icon: {
          Image(systemName: "arrow.up.right")
            .accessibilityHidden(true)
        }
        .foregroundStyle(catbirdTheme.accentText)
        .fixedSize()
      }
    } else {
      Text(formatPostCount(count)).fixedSize()
      if let startedAt = item.startedAt {
        Text(formatTimeSince(startedAt)).fixedSize()
      }
    }
  }

  private func formatPostCount(_ count: Int) -> String {
    if count >= 1_000 {
      let compact =
        count >= 1_000_000
        ? String(format: "%.1fM", Double(count) / 1_000_000.0)
        : String(format: "%.1fK", Double(count) / 1_000.0)
      var resource = LocalizedStringResource(
        "\(compact) posts",
        comment: "Compact post count (e.g. 1.2K) for a trending topic."
      )
      resource.locale = locale
      return String(localized: resource)
    } else {
      var resource = LocalizedStringResource(
        "\(count) posts",
        comment: "Post count for a trending topic."
      )
      resource.locale = locale
      return String(localized: resource)
    }
  }

  private func formatTimeSince(_ date: Date) -> String {
    TrendStartedLabel.text(since: date)
  }
}
