import Petrel
import SwiftUI

/// Compact App Store "Top Charts" feed row: crisp 48pt icon, 1-line title, 1-line subtitle,
/// and instant optimistic `+` / `✓` pill button. Keeps icons small to avoid low-res avatar blowout.
struct FeedStorefrontRow: View {
  let feed: AppBskyFeedDefs.GeneratorView
  var customSubtitle: String?
  let onSelect: () -> Void
  let onOpen: () -> Void

  /// Where the text starts, so a separator can line up with it.
  static let textLeading = AvatarSize.lg + Space.md

  private var subtitleText: String {
    if let customSubtitle, !customSubtitle.isEmpty {
      return customSubtitle
    }
    if let desc = feed.description?
      .replacingOccurrences(of: "\n", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines),
      !desc.isEmpty {
      return desc
    }
    let creatorHandle = feed.creator.handle.description
    if let likes = feed.likeCount, likes > 0 {
      if likes < 1_000 {
        return String(
          localized: "@\(creatorHandle) · \(likes) likes",
          comment: "Feed row subtitle with creator handle and like count — first variable is handle, second is number of likes"
        )
      }
      let compactLikes = FeedCountFormatter.compact(likes)
      return String(
        localized: "@\(creatorHandle) · \(compactLikes) likes",
        comment: "Feed row subtitle with creator handle and compact like count — first variable is handle, second is compact count like 1.2K"
      )
    }
    return "@\(creatorHandle)"
  }

  var body: some View {
    HStack(alignment: .center, spacing: Space.md) {
      Button(action: onSelect) {
        HStack(alignment: .center, spacing: Space.md) {
          FeedArtwork(feed: feed)

          VStack(alignment: .leading, spacing: Space.hairline) {
            Text(feed.displayName)
              .appFont(AppTextRole.subheadline.weight(.semibold))
              .foregroundStyle(.primary)
              .lineLimit(1)

            Text(subtitleText)
              .appFont(AppTextRole.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("\(feed.displayName), \(subtitleText)")
      .accessibilityHint("Opens live preview and details")
      .accessibilityIdentifier("feed.storefront.row.\(feed.uri.uriString())")

      FeedLibraryButton(feed: feed, size: .compact, onOpen: onOpen)
    }
    .padding(.vertical, Space.xs)
  }
}

/// App Store-style 3-row horizontal paging carousel (`.scrollTargetBehavior(.viewAligned)`).
/// Users scan 9–12 feeds in two seconds with peeking next-column affordance.
struct FeedStorefrontCarousel<Item: Identifiable>: View {
  let items: [Item]
  var rowsPerColumn: Int = 3
  let feedForItem: (Item) -> AppBskyFeedDefs.GeneratorView
  var subtitleForItem: (Item) -> String? = { _ in nil }
  let onSelect: (AppBskyFeedDefs.GeneratorView) -> Void
  let onOpen: (AppBskyFeedDefs.GeneratorView) -> Void

  private var columns: [[Item]] {
    FeedStorefrontViewModel.chunkIntoColumns(items, rowsPerColumn: rowsPerColumn)
  }

  var body: some View {
    ScrollView(.horizontal) {
      LazyHStack(alignment: .top, spacing: Space.md) {
        ForEach(Array(columns.enumerated()), id: \.offset) { _, column in
          VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(column.enumerated()), id: \.element.id) { rowIndex, item in
              let feed = feedForItem(item)
              FeedStorefrontRow(
                feed: feed,
                customSubtitle: subtitleForItem(item),
                onSelect: { self.onSelect(feed) },
                onOpen: { self.onOpen(feed) }
              )
              if rowIndex < column.count - 1 {
                CatbirdHairline(extent: .leadingInset(FeedStorefrontRow.textLeading))
              }
            }
          }
          .containerRelativeFrame(.horizontal) { width, _ in
            // Leave a ~36pt peek of the next column on compact screens; cap neatly on iPad/macOS.
            min(max(width - 44, 260), 360)
          }
        }
      }
      .scrollTargetLayout()
      .padding(.horizontal, Space.lg)
    }
    .scrollIndicators(.hidden)
    .scrollTargetBehavior(.viewAligned)
  }
}

/// Section header for a Storefront shelf with an optional "See All" navigation affordance.
struct FeedShelfHeader: View {
  let title: String
  var subtitle: String?
  var onSeeAll: (() -> Void)?

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(title)
          .appFont(AppTextRole.sectionHeading)
          .foregroundStyle(.primary)
          .accessibilityAddTraits(.isHeader)

        if let subtitle, !subtitle.isEmpty {
          Text(subtitle)
            .appFont(AppTextRole.caption)
            .foregroundStyle(.secondary)
        }
      }

      Spacer(minLength: Space.sm)

      if let onSeeAll {
        Button(action: onSeeAll) {
          Label("See All", systemImage: "chevron.forward")
            .labelStyle(DisclosureLinkLabelStyle())
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.accentText)
            .frame(minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("See all \(title)")
      }
    }
    .padding(.horizontal, Space.lg)
  }
}

/// Short counts such as "950", "1K" and "18.6K", abbreviated the way the reader's language does it.
enum FeedCountFormatter {
  static func compact(_ count: Int, locale: Locale = .autoupdatingCurrent) -> String {
    count.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)).locale(locale))
  }
}
