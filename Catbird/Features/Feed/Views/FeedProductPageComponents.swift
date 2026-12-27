import NukeUI
import Petrel
import SwiftUI

/// Interactive four-cell metadata strip for a custom feed: Likes toggle, Velocity pace,
/// Creator profile link, and Category storefront filter.
struct FeedProductFacts: View {
  let likeCount: Int
  let liked: Bool
  var isLiking = false
  let pace: FeedVelocityEstimate?
  let isMeasuringPace: Bool
  var isVelocityExpanded = false
  let creatorHandle: String
  let category: FeedDiscoveryCategory?
  let onToggleLike: () -> Void
  var onToggleVelocity: (() -> Void)?
  let onSelectCreator: () -> Void
  var onSelectCategory: ((FeedDiscoveryCategory) -> Void)?

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  private struct FactItem: Identifiable {
    let id: String
    let systemImage: String?
    let tint: Color
    let value: String?
    let caption: String
    let isActive: Bool
    let isDisabled: Bool
    let accessibilityLabel: String
    let accessibilityValue: String?
    let accessibilityHint: String?
    let action: (() -> Void)?
  }

  private var facts: [FactItem] {
    var items: [FactItem] = [
      likesFact,
      velocityFact,
      creatorFact
    ]
    if let category {
      items.append(categoryFact(category))
    }
    return items
  }

  private var likesFact: FactItem {
    let formattedCount = FeedCountFormatter.compact(likeCount)
    return FactItem(
      id: "likes", systemImage: liked ? "heart.fill" : "heart",
      tint: liked ? theme.hue(.rosehip).ink : theme.text(.secondary),
      value: formattedCount,
      caption: String(localized: "Likes", comment: "Caption under the number of likes on a custom feed"),
      isActive: false, isDisabled: isLiking,
      accessibilityLabel: liked
        ? String(localized: "Unlike feed, \(formattedCount) likes", comment: "VoiceOver label for liked feed")
        : String(localized: "Like feed, \(formattedCount) likes", comment: "VoiceOver label for unliked feed"),
      accessibilityValue: nil,
      accessibilityHint: String(localized: "Toggles your like on this feed", comment: "VoiceOver hint for feed like"),
      action: onToggleLike
    )
  }

  private var velocityFact: FactItem {
    let paceValue: String? = pace?.shortLabel ?? (isMeasuringPace ? nil : "—")
    let spokenValue = pace?.shortLabel ?? String(localized: "Measuring", comment: "Spoken value while measuring")
    let isInteractive = onToggleVelocity != nil
    let active = isInteractive && isVelocityExpanded
    return FactItem(
      id: "pace", systemImage: nil,
      tint: active ? theme.accentText : theme.text(.primary),
      value: paceValue,
      caption: String(localized: "Velocity", comment: "Caption under feed posting velocity stat"),
      isActive: active, isDisabled: false,
      accessibilityLabel: String(
        localized: "Posting velocity, \(spokenValue)", comment: "VoiceOver label for feed velocity stat"),
      accessibilityValue: isInteractive
        ? (active
          ? String(localized: "Expanded", comment: "VoiceOver value when velocity drawer is open")
          : String(localized: "Collapsed", comment: "VoiceOver value when velocity drawer is closed"))
        : nil,
      accessibilityHint: isInteractive
        ? String(localized: "Shows or hides live sample posts", comment: "VoiceOver hint for feed velocity stat button")
        : nil,
      action: onToggleVelocity
    )
  }

  private var creatorFact: FactItem {
    let compactHandle = "@\(creatorHandle.split(separator: ".").first.map(String.init) ?? creatorHandle)"
    return FactItem(
      id: "creator", systemImage: nil, tint: theme.text(.primary), value: compactHandle,
      caption: String(localized: "Creator", comment: "Caption under feed creator handle stat"),
      isActive: false, isDisabled: false,
      accessibilityLabel: String(
        localized: "View creator @\(creatorHandle)", comment: "VoiceOver label for feed creator stat"),
      accessibilityValue: nil,
      accessibilityHint: String(localized: "Opens the creator's profile", comment: "VoiceOver hint for creator stat"),
      action: onSelectCreator
    )
  }

  private func categoryFact(_ category: FeedDiscoveryCategory) -> FactItem {
    FactItem(
      id: "topic", systemImage: nil, tint: theme.text(.primary), value: category.shortTitle,
      caption: String(localized: "Category", comment: "Footer under feed category stat tile"),
      isActive: false, isDisabled: onSelectCategory == nil,
      accessibilityLabel: String(
        localized: "Category, \(category.shortTitle)", comment: "VoiceOver label for feed category stat"),
      accessibilityValue: nil,
      accessibilityHint: onSelectCategory == nil
        ? nil
        : String(
          localized: "Filters Discover Feeds to \(category.shortTitle)", comment: "VoiceOver hint for category filter"),
      action: onSelectCategory.map { callback in { callback(category) } }
    )
  }

  private var isStacked: Bool { dynamicTypeSize.isAccessibilitySize }

  var body: some View {
    let items = facts
    let layout =
      isStacked
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
      : AnyLayout(HStackLayout(spacing: 0))
    VStack(spacing: 0) {
      CatbirdHairline()
      layout {
        ForEach(items) { item in
          factButton(item)
            .frame(maxWidth: .infinity, alignment: isStacked ? .leading : .center)
            .overlay(alignment: isStacked ? .bottom : .trailing) {
              if item.id != items.last?.id {
                CatbirdHairline(axis: isStacked ? .horizontal : .vertical)
              }
            }
        }
      }
      CatbirdHairline()
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("feed.product.metadataStrip")
  }

  @ViewBuilder
  private func factButton(_ item: FactItem) -> some View {
    if let action = item.action {
      Button(action: action) {
        factContent(item)
      }
      .buttonStyle(.plain)
      .disabled(item.isDisabled)
      .accessibilityLabel(item.accessibilityLabel)
      .accessibilityValue(item.accessibilityValue ?? "")
      .accessibilityHint(item.accessibilityHint ?? "")
      .accessibilityIdentifier("feed.product.stat.\(item.id)")
    } else {
      factContent(item)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.accessibilityLabel)
        .accessibilityIdentifier("feed.product.stat.\(item.id)")
    }
  }

  private func factContent(_ item: FactItem) -> some View {
    VStack(alignment: isStacked ? .leading : .center, spacing: Space.hairline) {
      HStack(spacing: Space.xs) {
        if let systemImage = item.systemImage {
          Image(systemName: systemImage)
            .foregroundStyle(item.tint)
            .accessibilityHidden(true)
        }
        if let value = item.value {
          Text(value)
            .monospacedDigit()
            .foregroundStyle(item.isActive ? theme.accentText : theme.text(.primary))
        } else {
          ProgressView()
            .controlSize(.small)
            .accessibilityHidden(true)
        }
      }
      .appFont(AppTextRole.subheadline.weight(.semibold))

      Text(item.caption)
        .appFont(AppTextRole.caption)
        .foregroundStyle(item.isActive ? theme.accentText : theme.text(.secondary))
    }
    .lineLimit(1)
    .minimumScaleFactor(0.8)
    .padding(.horizontal, Space.xs)
    .padding(.vertical, Space.sm)
    .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: isStacked ? .leading : .center)
    .background(item.isActive ? theme.hue(.sky).wash : Color.clear)
    .contentShape(Rectangle())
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
