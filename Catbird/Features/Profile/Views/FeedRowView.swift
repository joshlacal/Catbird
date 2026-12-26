import Petrel
import SwiftUI

/// A custom feed in a list: its artwork, who made it, what it shows and how liked it is.
struct FeedRowView: View {
  let feed: AppBskyFeedDefs.GeneratorView
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(spacing: Space.md) {
      CollectionSummary(
        name: Text(feed.displayName),
        description: feed.description,
        count: feed.likeCount.flatMap { $0 > 0 ? .likes($0) : nil }
      ) {
        FeedArtwork(feed: feed)
      } byline: {
        Text(
          "by @\(feed.creator.handle.description)",
          comment: "Feed creator attribution — %1$@ is the creator's handle (without @)."
        )
      }

      Image(systemName: "chevron.forward")
        .appFont(AppTextRole.caption.weight(.semibold))
        .foregroundStyle(theme.text(.tertiary))
        .accessibilityHidden(true)
    }
    .padding(.vertical, Space.md)
    .contentShape(Rectangle())
  }
}
