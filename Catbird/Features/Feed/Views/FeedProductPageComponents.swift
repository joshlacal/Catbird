import NukeUI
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

/// Bento "Screenshot" tile for the feed product page's waterfall preview: a live recent post
/// (with its lead media at its real aspect ratio) sized to its content, so a two-column
/// masonry can pack tiles of different heights.
struct FeedPreviewScreenshotCard: View {
  let post: AppBskyFeedDefs.FeedViewPost
  let onTap: () -> Void

  private struct LeadMedia {
    let url: URL
    /// width / height
    let aspectRatio: CGFloat
  }

  private var feedPost: AppBskyFeedPost? {
    if case .knownType(let raw) = post.post.record { return raw as? AppBskyFeedPost }
    return nil
  }

  private var postText: String {
    feedPost?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
  }

  private var createdAt: Date {
    feedPost?.createdAt.date ?? post.post.indexedAt.date
  }

  private static func ratio(_ aspect: AppBskyEmbedDefs.AspectRatio?, fallback: CGFloat) -> CGFloat {
    guard let aspect, aspect.width > 0, aspect.height > 0 else { return fallback }
    // Clamp so panoramas and very tall images still read as tiles.
    return min(max(CGFloat(aspect.width) / CGFloat(aspect.height), 0.6), 1.9)
  }

  private static func images(_ view: AppBskyEmbedImages.View) -> LeadMedia? {
    guard let first = view.images.first, let url = URL(string: first.thumb.uriString()) else { return nil }
    return LeadMedia(url: url, aspectRatio: ratio(first.aspectRatio, fallback: 1))
  }

  private var leadMedia: LeadMedia? {
    guard let embed = post.post.embed else { return nil }
    switch embed {
    case .appBskyEmbedImagesView(let imagesView):
      return Self.images(imagesView)
    case .appBskyEmbedVideoView(let videoView):
      guard let thumb = videoView.thumbnail, let url = URL(string: thumb.uriString()) else { return nil }
      return LeadMedia(url: url, aspectRatio: Self.ratio(videoView.aspectRatio, fallback: 16.0 / 9.0))
    case .appBskyEmbedExternalView(let externalView):
      guard let thumb = externalView.external.thumb, let url = URL(string: thumb.uriString()) else { return nil }
      return LeadMedia(url: url, aspectRatio: 1.91)
    case .appBskyEmbedRecordWithMediaView(let rwm):
      if case .appBskyEmbedImagesView(let imagesView) = rwm.media { return Self.images(imagesView) }
      return nil
    default:
      return nil
    }
  }

  private var authorDisplayName: String {
    let name = post.post.author.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return name.isEmpty ? post.post.author.handle.description : name
  }

  var body: some View {
    let media = leadMedia
    Button(action: onTap) {
      VStack(alignment: .leading, spacing: Space.sm) {
        if let media {
          mediaView(media)
        }

        VStack(alignment: .leading, spacing: Space.sm) {
          if !postText.isEmpty {
            Text(postText)
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(.primary)
              .lineLimit(media == nil ? 8 : 4)
              .multilineTextAlignment(.leading)
              .fixedSize(horizontal: false, vertical: true)
          }

          HStack(spacing: Space.xs) {
            ProfileAvatarView(
              url: post.post.author.finalAvatarURL(),
              fallbackText: String(authorDisplayName.prefix(1)).uppercased(),
              size: AvatarSize.xs
            )
            VStack(alignment: .leading, spacing: 0) {
              Text(authorDisplayName)
                .appFont(AppTextRole.caption)
                .fontWeight(.semibold)
                .foregroundStyle(.primary)
                .lineLimit(1)
              Text(createdAt, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                .appFont(AppTextRole.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
          }

          HStack(spacing: Space.sm) {
            stat(post.post.replyCount, systemImage: "bubble.right")
            stat(post.post.repostCount, systemImage: "arrow.2.squarepath")
            stat(post.post.likeCount, systemImage: "heart")
          }
          .appFont(AppTextRole.caption2)
          .monospacedDigit()
          .foregroundStyle(.secondary)
          .lineLimit(1)
        }
        .padding(.horizontal, Space.md)
        .padding(.top, media == nil ? Space.md : 0)
        .padding(.bottom, Space.md)
      }
      .frame(maxWidth: .infinity, alignment: .topLeading)
      .catbirdCard(.panel)
      .contentShape(Radius.lg.shape)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityHint("Opens the post")
  }

  private func stat(_ value: Int?, systemImage: String) -> some View {
    HStack(spacing: Space.hairline) {
      Image(systemName: systemImage)
      Text(value ?? 0, format: .number.notation(.compactName))
    }
  }

  private func mediaView(_ media: LeadMedia) -> some View {
    Color.clear
      .aspectRatio(media.aspectRatio, contentMode: .fit)
      .overlay {
        LazyImage(url: media.url) { state in
          if let image = state.image {
            image
              .resizable()
              .scaledToFill()
          } else {
            Rectangle()
              .fill(.quaternary)
          }
        }
      }
      .clipped()
  }
}
