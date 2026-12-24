import SwiftUI

/// Keep the preview in a fixed slot so a late image never shifts a topic under the pointer.
struct TrendingTopicRowLabel: View {
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.locale) private var locale

  let item: TrendingTopicDisplayItem

  var body: some View {
    Group {
      if dynamicTypeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: Space.sm) {
          #if os(macOS)
            HStack(spacing: Space.md) {
              categoryMark
              artwork
            }
          #else
            topicMedia
          #endif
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
            topicMedia
            topicText(item)
              .frame(maxWidth: .infinity, alignment: .leading)
            disclosure.padding(.top, Space.xs)
          }
        #endif
      }
    }
    .padding(.vertical, Space.md)
    .padding(.horizontal, Space.screenMargin)
    .contentShape(Rectangle())
  }

  private var disclosure: some View {
    Image(systemName: "chevron.forward")
      .appFont(AppTextRole.caption)
      .foregroundStyle(catbirdTheme.text(.tertiary))
      .accessibilityHidden(true)
  }

  private var categoryMark: some View {
    TrendingTopicCategoryMark(category: item.category, diameter: AvatarSize.md)
  }

  private var artwork: some View {
    TrendingTopicArtwork(link: item.previewKey, actors: item.seedActors, showParticipants: false)
  }

  #if !os(macOS)
    private var topicMedia: some View {
      VStack(alignment: .leading, spacing: Space.md) {
        categoryMark
        artwork
      }
    }
  #endif

  private func topicText(_ item: TrendingTopicDisplayItem) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      TrendingTopicHeading(
        title: item.title,
        category: item.category,
        eyebrowOverride: item.eyebrowText,
        showsMark: false
      )
      if item.isHot {
        Label("Trending", systemImage: "flame.fill")
          .appFont(AppTextRole.caption)
          .foregroundStyle(catbirdTheme.semantic(.warning))
      }
      topicDetails(item)
      TrendingTopicParticipants(link: item.previewKey, actors: item.seedActors)
    }
  }

  private func topicDetails(_ item: TrendingTopicDisplayItem) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      if let description = item.description {
        Text(description)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .lineLimit(nil)
          .fixedSize(horizontal: false, vertical: true)
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Space.md) { topicMetadata(item) }
        VStack(alignment: .leading, spacing: Space.xs) { topicMetadata(item) }
      }
      .appFont(AppTextRole.caption)
      .foregroundStyle(catbirdTheme.text(.secondary))
    }
  }

  @ViewBuilder
  private func topicMetadata(_ item: TrendingTopicDisplayItem) -> some View {
    if item.isCommunity {
      Text(verbatim: ClusterTrendVelocityFormatter.postsLabel(count: item.postCount, locale: locale))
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
      Text(formatPostCount(item.postCount)).fixedSize()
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
