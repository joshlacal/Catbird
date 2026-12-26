import Petrel
import SwiftUI

/// A feed, list or starter pack wherever it is listed or shared: its artwork, its name, who made
/// it, what it is for, and how many people like it or are in it.
struct CollectionSummary<Artwork: View, Byline: View>: View {
  let name: Text
  let description: String?
  let count: CollectionCount?
  let artwork: Artwork
  let byline: Byline

  @Environment(\.catbirdTheme) private var theme

  init(
    name: Text,
    description: String?,
    count: CollectionCount?,
    @ViewBuilder artwork: () -> Artwork,
    @ViewBuilder byline: () -> Byline
  ) {
    self.name = name
    self.description = description
    self.count = count
    self.artwork = artwork()
    self.byline = byline()
  }

  var body: some View {
    HStack(alignment: .top, spacing: Space.md) {
      artwork

      VStack(alignment: .leading, spacing: Space.hairline) {
        name
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
          .lineLimit(2)

        byline
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)

        if let description, !description.isEmpty {
          Text(description)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.primary))
            .lineLimit(2)
            .padding(.top, Space.hairline)
        }

        if let count {
          CollectionCountLabel(count: count)
            .padding(.top, Space.hairline)
        }
      }
      .multilineTextAlignment(.leading)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

struct CollectionCountLabel: View {
  let count: CollectionCount
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(spacing: Space.xs) {
      Image(systemName: count.systemImage)
        .foregroundStyle(theme.hue(count.hue).ink)
        .accessibilityHidden(true)
      count.text
        .foregroundStyle(theme.text(.secondary))
    }
    .appFont(AppTextRole.caption)
  }
}

/// How many people like a feed, or are in a list or starter pack.
enum CollectionCount {
  case likes(Int)
  case members(Int, hue: CatbirdHue)
  case profiles(Int)

  var text: Text {
    switch self {
    case .likes(let count):
      Text("\(count) likes", comment: "Number of likes on a custom feed — %1$lld is the like count.")
    case .members(let count, _):
      Text("\(count) members", comment: "Number of members on a user list — %1$lld is the member count.")
    case .profiles(let count):
      Text("\(count) profiles", comment: "Number of member profiles in a starter pack")
    }
  }

  var systemImage: String {
    switch self {
    case .likes: "heart.fill"
    case .members, .profiles: "person.2.fill"
    }
  }

  var hue: CatbirdHue {
    switch self {
    case .likes: .rosehip
    case .members(_, let hue): hue
    case .profiles: .thistle
    }
  }
}

// MARK: - Shared in a post

/// A feed, list or starter pack shared in a post.
struct CollectionEmbedCard: View {
  enum Item {
    case feed(AppBskyFeedDefs.GeneratorView)
    case list(AppBskyGraphDefs.ListView)
    case starterPack(AppBskyGraphDefs.StarterPackViewBasic)
  }

  let item: Item
  @Environment(\.locale) private var locale

  var body: some View {
    summary
      .padding(Space.md)
      .feedEmbedCardStyle()
  }

  @ViewBuilder
  private var summary: some View {
    switch item {
    case .feed(let feed):
      CollectionSummary(
        name: Text(feed.displayName),
        description: feed.description,
        count: feed.likeCount.flatMap { $0 > 0 ? .likes($0) : nil }
      ) {
        FeedArtwork(feed: feed)
      } byline: {
        EmbeddedAuthorNameView(
          name: byline(
            String(localized: "Feed", locale: locale, comment: "Fallback display name for a custom feed"),
            handle: feed.creator.handle),
          verification: feed.creator.verification,
          isAutomated: AutomationBadge.isSelfDeclared(labels: feed.creator.labels, authorDID: feed.creator.did)
        )
      }

    case .list(let list):
      CollectionSummary(
        name: Text(list.name),
        description: list.description,
        count: list.listItemCount.map { .members($0, hue: list.purpose.hue) }
      ) {
        ListAvatarView(list: list)
      } byline: {
        EmbeddedAuthorNameView(
          name: byline(list.purpose.listKindLabel, handle: list.creator.handle),
          verification: list.creator.verification,
          isAutomated: AutomationBadge.isSelfDeclared(labels: list.creator.labels, authorDID: list.creator.did)
        )
      }

    case .starterPack(let pack):
      let kind = String(
        localized: "Starter Pack", locale: locale, comment: "Fallback title for a starter pack card")
      let record = pack.record.decoded(AppBskyGraphStarterpack.self)
      CollectionSummary(
        name: Text(record?.name ?? kind),
        description: record?.description,
        count: pack.listItemCount.map { .profiles($0) }
      ) {
        AsyncProfileImage(
          url: pack.creator.finalAvatarURL(),
          displayName: pack.creator.displayName,
          handle: pack.creator.handle.description,
          size: AvatarSize.lg,
          did: pack.creator.did.didString(),
          labels: pack.creator.labels
        )
      } byline: {
        EmbeddedAuthorNameView(
          name: byline(kind, handle: pack.creator.handle),
          verification: pack.creator.verification,
          isAutomated: AutomationBadge.isSelfDeclared(labels: pack.creator.labels, authorDID: pack.creator.did)
        )
      }
    }
  }

  /// What it is and who made it, such as "Feed · by @alice.example".
  private func byline(_ kind: String, handle: Handle) -> String {
    let creator = String(
      localized: "by @\(handle.description)",
      locale: locale,
      comment: "Feed creator attribution — %1$@ is the creator's handle (without @)."
    )
    return "\(kind) · \(creator)"
  }
}
