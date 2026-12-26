import NukeUI
import Petrel
import SwiftUI

/// What a feed is like at a glance: how many people like it, how often it posts, and its topic.
struct FeedProductFacts: View {
  let likeCount: Int
  let liked: Bool
  /// Worked out from the preview's posts, so it arrives after them.
  let pace: FeedVelocityEstimate?
  let isMeasuringPace: Bool
  let category: FeedDiscoveryCategory?

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  private struct Fact: Identifiable {
    let id: String
    let systemImage: String
    let hue: CatbirdHue
    /// Nothing while it is still being measured.
    let value: String?
    let caption: String
  }

  private var facts: [Fact] {
    var facts = [
      Fact(
        id: "likes",
        systemImage: liked ? "heart.fill" : "heart",
        hue: .rosehip,
        value: FeedCountFormatter.compact(likeCount),
        caption: String(localized: "Likes", comment: "Caption under the number of likes on a custom feed"))
    ]
    if let pace {
      facts.append(
        Fact(
          id: "pace",
          systemImage: pace.symbolName,
          hue: .goldenrod,
          value: pace.shortLabel,
          caption: pace.detailLabel))
    } else if isMeasuringPace {
      facts.append(
        Fact(
          id: "pace",
          systemImage: "clock",
          hue: .goldenrod,
          value: nil,
          caption: String(localized: "Measuring", comment: "Placeholder while calculating feed posting pace")))
    }
    if let category {
      facts.append(
        Fact(
          id: "topic",
          systemImage: category.symbolName,
          hue: category.hue,
          value: category.shortTitle,
          caption: String(localized: "Topic", comment: "Footer under feed category stat tile")))
    }
    return facts
  }

  private var isStacked: Bool { dynamicTypeSize.isAccessibilitySize }

  var body: some View {
    let facts = facts
    let layout =
      isStacked
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.md))
      : AnyLayout(HStackLayout(spacing: 0))
    VStack(spacing: Space.md) {
      CatbirdHairline()
      layout {
        ForEach(facts) { fact in
          factView(fact)
            .frame(maxWidth: .infinity, alignment: isStacked ? .leading : .center)
            .overlay(alignment: .trailing) {
              if !isStacked, fact.id != facts.last?.id {
                CatbirdHairline(axis: .vertical)
              }
            }
        }
      }
      CatbirdHairline()
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("feed.product.metadataStrip")
  }

  private func factView(_ fact: Fact) -> some View {
    VStack(alignment: isStacked ? .leading : .center, spacing: Space.hairline) {
      HStack(spacing: Space.xs) {
        Image(systemName: fact.systemImage)
          .foregroundStyle(theme.hue(fact.hue).ink)
          .accessibilityHidden(true)
        if let value = fact.value {
          Text(value)
            .foregroundStyle(theme.text(.primary))
        } else {
          ProgressView()
            .controlSize(.small)
            .accessibilityHidden(true)
        }
      }
      .appFont(AppTextRole.headline)

      Text(fact.caption)
        .appFont(AppTextRole.caption)
        .foregroundStyle(theme.text(.secondary))
    }
    .lineLimit(1)
    .minimumScaleFactor(0.75)
    .padding(.horizontal, isStacked ? 0 : Space.xs)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("feed.product.stat.\(fact.id)")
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
    /// The author's description, for VoiceOver.
    var alt = ""
  }

  private var feedPost: AppBskyFeedPost? {
    post.post.record.decoded(AppBskyFeedPost.self)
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
    return LeadMedia(url: url, aspectRatio: ratio(first.aspectRatio, fallback: 1), alt: first.alt)
  }

  private var leadMedia: LeadMedia? {
    guard let embed = post.post.embed else { return nil }
    switch embed {
    case .appBskyEmbedImagesView(let imagesView):
      return Self.images(imagesView)
    case .appBskyEmbedVideoView(let videoView):
      guard let thumb = videoView.thumbnail, let url = URL(string: thumb.uriString()) else { return nil }
      return LeadMedia(
        url: url,
        aspectRatio: Self.ratio(videoView.aspectRatio, fallback: 16.0 / 9.0),
        alt: videoView.alt ?? "")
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
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
              Text(authorDisplayName)
                .appFont(AppTextRole.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
              Text(createdAt, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                .appFont(AppTextRole.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
          }

          HStack(spacing: Space.sm) {
            stat(post.post.replyCount, systemImage: "bubble.right") { "\($0) replies" }
            stat(post.post.repostCount, systemImage: "arrow.2.squarepath") { "\($0) reposts" }
            stat(post.post.likeCount, systemImage: "heart") { "\($0) likes" }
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
      .catbirdCard(.embed)
      .contentShape(Radius.md.shape)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityHint("Opens the post")
  }

  private func stat(_ value: Int?, systemImage: String, label: (Int) -> LocalizedStringKey) -> some View {
    HStack(spacing: Space.hairline) {
      Image(systemName: systemImage)
      Text(value ?? 0, format: .number.notation(.compactName))
    }
    .accessibilityElement()
    .accessibilityLabel(label(value ?? 0))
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
      .accessibilityElement()
      .accessibilityLabel(Text(verbatim: media.alt))
      .accessibilityAddTraits(.isImage)
      .accessibilityHidden(media.alt.isEmpty)
  }
}
