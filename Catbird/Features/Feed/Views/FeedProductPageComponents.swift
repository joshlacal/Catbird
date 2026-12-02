import Petrel
import SwiftUI

/// App Store-style horizontally scrollable stat bar directly beneath the feed product header:
/// Likes / Saves, live Velocity from preview post timestamps, tappable Creator, and Category.
struct FeedProductMetadataStrip: View {
  let feed: AppBskyFeedDefs.GeneratorView
  let displayedLikeCount: Int
  let liked: Bool
  let velocityEstimate: FeedVelocityEstimate?
  let category: FeedDiscoveryCategory?

  var body: some View {
    VStack(spacing: 0) {
      Divider()
        .padding(.horizontal, 16)

      ScrollView(.horizontal) {
        HStack(spacing: 0) {
          metadataTile(
            header: "LIKES",
            value: FeedCountFormatter.compact(displayedLikeCount),
            footer: liked
              ? String(localized: "Liked", comment: "Footer under feed likes count when liked by the user")
              : String(localized: "Community", comment: "Footer under feed likes count showing community likes"),
            symbol: liked ? "heart.fill" : "heart"
          )

          metadataDivider

          if let velocity = velocityEstimate {
            metadataTile(
              header: "VELOCITY",
              value: velocity.shortLabel,
              footer: velocity.detailLabel,
              symbol: velocity.symbolName
            )
          } else {
            VStack(spacing: 4) {
              Text("VELOCITY", comment: "Feed product page stat header for posting pace")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
              ProgressView()
                .controlSize(.small)
                .frame(height: 22)
              Text("Measuring", comment: "Placeholder while calculating feed posting pace")
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .frame(minWidth: 96)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
          }

          metadataDivider

          NavigationLink(value: NavigationDestination.profile(feed.creator.did.didString())) {
            VStack(spacing: 4) {
              Text("CREATOR", comment: "Feed product page stat header for the feed creator")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
              Image(systemName: "person.crop.circle.fill")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(height: 22)
              Text(verbatim: "@\(feed.creator.handle.description)")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .frame(maxWidth: 112)
            }
            .frame(minWidth: 100)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(
            Text(
              "Creator @\(feed.creator.handle.description), view profile",
              comment: "Accessibility label for feed creator stat tile — variable is the creator's handle"
            )
          )
          .accessibilityIdentifier("feed.product.stat.creator")

          if let category {
            metadataDivider

            metadataTile(
              header: "CATEGORY",
              value: category.shortTitle,
              footer: String(localized: "Topic", comment: "Footer under feed category stat tile"),
              symbol: category.symbolName
            )
          }
        }
        .padding(.horizontal, 6)
      }
      .scrollIndicators(.hidden)
      .accessibilityIdentifier("feed.product.metadataStrip")

      Divider()
        .padding(.horizontal, 16)
    }
  }

  private func metadataTile(
    header: LocalizedStringKey,
    value: String,
    footer: String,
    symbol: String
  ) -> some View {
    VStack(spacing: 4) {
      Text(header)
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.secondary)

      HStack(spacing: 4) {
        Image(systemName: symbol)
          .font(.caption.weight(.bold))
          .foregroundStyle(.secondary)
        Text(value)
          .font(.subheadline.weight(.bold).monospacedDigit())
          .foregroundStyle(.primary)
      }
      .frame(height: 22)

      Text(footer)
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
    .frame(minWidth: 96)
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
  }

  private var metadataDivider: some View {
    Divider()
      .frame(height: 36)
  }
}

struct FeedPreviewCarousel: View {
  let posts: ArraySlice<AppBskyFeedDefs.FeedViewPost>
  @Binding var path: NavigationPath

  @State private var visiblePostID: String?
  @State private var cardHeights: [String: CGFloat] = [:]
  @State private var isPaging = false

  private var visibleHeight: CGFloat? {
    if isPaging {
      return posts.compactMap { cardHeights[$0.id] }.max()
    }
    let id = visiblePostID ?? posts.first?.id
    return id.flatMap { cardHeights[$0] }
  }

  var body: some View {
    ScrollView(.horizontal) {
      HStack(alignment: .top, spacing: Space.md) {
        ForEach(posts, id: \.id) { post in
          FeedPreviewPostCard(post: EquatableBox(post.post), path: $path)
            .containerRelativeFrame(.horizontal) { width, _ in
              max(0, min(width - Space.x3l - Space.xl, 336))
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
              cardHeights[post.id] = height
            }
        }
      }
      .scrollTargetLayout()
    }
    .contentMargins(.horizontal, Space.screenMargin, for: .scrollContent)
    .scrollIndicators(.hidden)
    .scrollTargetBehavior(.viewAligned)
    .scrollPosition(id: $visiblePostID, anchor: .leading)
    .onScrollPhaseChange { _, phase in
      isPaging = phase == .interacting || phase == .decelerating || phase == .animating
    }
    // Keep the scroll content at its natural height so the next image can be measured before paging to it.
    .fixedSize(horizontal: false, vertical: true)
    .frame(height: visibleHeight, alignment: .top)
    .clipped()
    .contentShape(Rectangle())
  }
}

/// The standard feed post in a read-only card that opens its thread.
private struct FeedPreviewPostCard: View {
  @Environment(AppState.self) private var appState

  let post: EquatableBox<AppBskyFeedDefs.PostView>
  @Binding var path: NavigationPath

  var body: some View {
    PostView(
      postBox: post,
      grandparentAuthor: nil,
      isParentPost: false,
      isSelectable: false,
      path: $path,
      appState: appState
    )
    .environment(\.isReadOnlyPostPreview, true)
    .environment(\.feedInteractionTarget, nil)
    .padding(Space.sm)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.embed, radius: .lg)
    .contentShape(Radius.lg.shape)
    .onTapGesture(perform: openPost)
    .accessibilityAction(named: Text("Open Post"), openPost)
  }

  private func openPost() {
    path.append(NavigationDestination.post(post.value.uri))
  }
}
