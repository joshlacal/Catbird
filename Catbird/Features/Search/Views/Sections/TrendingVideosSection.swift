//
//  TrendingVideosSection.swift
//  Catbird
//

import Nuke
import Petrel
import SwiftUI

/// Horizontal previews of The Vids; cards open the pager at the selected video.
public struct TrendingVideosSection: View {
  public enum Presentation {
    case timeline, discovery

    var width: CGFloat { self == .timeline ? 136 : 156 }
    var thumbnailHeight: CGFloat { self == .timeline ? 144 : 176 }
  }

  public let videos: [AppBskyFeedDefs.FeedViewPost]
  public let presentation: Presentation
  public let isLoading: Bool
  public let onSelectPost: (AppBskyFeedDefs.PostView) -> Void
  public let onSeeAll: () -> Void
  public let onNavigateVideo: ((NavigationDestination) -> Void)?

  @Namespace private var videoTransitionNamespace
  @State private var videoTransitionSectionID = UUID()
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.fontManager) private var fontManager
  @Environment(\.displayScale) private var displayScale
  @Environment(\.moderationPolicy) private var moderationPolicy
  @Environment(\.catbirdTheme) private var theme
  @ScaledMetric(relativeTo: .caption) private var authorLineHeight: CGFloat = 18

  public static let thevidsURI = VideoFeedView.thevidsURI

  public init(
    videos: [AppBskyFeedDefs.FeedViewPost],
    presentation: Presentation = .discovery,
    isLoading: Bool = false,
    onSelectPost: @escaping (AppBskyFeedDefs.PostView) -> Void,
    onSeeAll: @escaping () -> Void,
    onNavigateVideo: ((NavigationDestination) -> Void)? = nil
  ) {
    self.videos = videos
    self.presentation = presentation
    self.isLoading = isLoading
    self.onSelectPost = onSelectPost
    self.onSeeAll = onSeeAll
    self.onNavigateVideo = onNavigateVideo
  }

  private var cardWidth: CGFloat { dynamicTypeSize.isAccessibilitySize ? 208 : presentation.width }
  private var authorHeight: CGFloat {
    let lineHeight = (fontManager.dynamicTypeEnabled ? authorLineHeight : 18) * fontManager.sizeScale
    let lineSpacing = fontManager.getLineSpacing(for: Typography.Size.caption)
    return max(36, lineHeight * 2 + max(0, lineSpacing))
  }
  /// Small author avatar sized to the first caption line so the caption area keeps its height.
  private var authorAvatarSize: CGFloat {
    let lineHeight = (fontManager.dynamicTypeEnabled ? authorLineHeight : 18) * fontManager.sizeScale
    return min(24, max(16, lineHeight))
  }

  /// The previews the account's policy lets the carousel list. The policy comes
  /// from the environment, so a policy change re-filters the loaded set in place.
  private var visibleVideos: [AppBskyFeedDefs.FeedViewPost] {
    TrendingVideoModeration.listed(videos, policy: moderationPolicy)
  }

  public var body: some View {
    let videos = visibleVideos
    VStack(alignment: .leading, spacing: Space.sm) {
      DiscoverySectionHeader(
        "Trending Videos",
        subtitle: presentation == .discovery ? "A preview of The Vids, Bluesky’s video feed." : nil
      ) {
        Button { openVideoFeed(startingAt: nil) } label: {
          Label("Open The Vids", systemImage: "chevron.forward")
            .labelStyle(DisclosureLinkLabelStyle())
            .appFont(size: Typography.Size.subheadline, weight: .medium, relativeTo: .subheadline)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: 44)
            .videoFeedZoomSource(postURI: nil, namespace: videoTransitionNamespace, cornerRadius: Radius.md.value)
        }
        .accessibilityHint(Text("Open the full-screen Bluesky video feed", comment: "Accessibility hint for Open The Vids button"))
      }
      if videos.isEmpty {
        HStack(spacing: Space.sm) {
          if isLoading { ProgressView() }
          Text(
            isLoading
              ? LocalizedStringResource("Loading video previews…", comment: "Loading placeholder message in Trending Videos section")
              : LocalizedStringResource("No video previews right now. Pull to refresh, or open The Vids.", comment: "Empty state message when no trending video previews are available")
          )
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .padding(.horizontal, Space.lg)
      } else {
        carouselView(videos)
      }
    }
  }

  private func carouselView(_ videos: [AppBskyFeedDefs.FeedViewPost]) -> some View {
    ScrollView(.horizontal, showsIndicators: false) {
      LazyHStack(alignment: .top, spacing: Space.md) {
        ForEach(videos, id: \.post.uri) { feedViewPost in
          videoCard(feedViewPost.post)
        }
      }
      .padding(.horizontal, Space.lg)
    }
    // A lazy horizontal stack needs an explicit cross-axis size inside the timeline's self-sizing cell.
    // Reserve two scaled author lines from first layout; remote images cannot change the cell height.
    .frame(height: presentation.thumbnailHeight + Space.sm + authorHeight)
  }

  private func videoCard(_ post: AppBskyFeedDefs.PostView) -> some View {
    // A covered thumbnail is neither requested nor drawn; the card shows the
    // cause instead and the pager it opens offers Show where allowed.
    let cover = TrendingVideoModeration.thumbnailUI(for: post, policy: moderationPolicy)
    let thumbnailURL = cover.blur ? nil : TrendingVideoModeration.videoThumbnailURL(in: post)
    let altText = cover.blur ? nil : TrendingVideoModeration.videoAltText(in: post)
    let authorName = post.author.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
    let author = authorName.flatMap { $0.isEmpty ? nil : $0 } ?? "@\(post.author.handle)"
    let coverTitle = cover.blur ? ModerationPresentation.title(for: cover) : nil

    return Button { openVideoFeed(startingAt: post) } label: {
      VStack(alignment: .leading, spacing: Space.sm) {
        ZStack(alignment: .bottomLeading) {
          if let coverTitle {
            coveredThumbnail(title: coverTitle)
          } else if let url = thumbnailURL {
            TrendingVideoThumbnailImage(
              request: TrendingTopicImageRequests.request(
                url,
                size: CGSize(width: cardWidth, height: presentation.thumbnailHeight),
                displayScale: displayScale,
                priority: .normal
              )
            ) {
              fallbackThumbnail
            }
          } else {
            fallbackThumbnail
          }
        }
        .frame(width: cardWidth, height: presentation.thumbnailHeight)
        .clipped()
        .overlay(alignment: .bottomLeading) {
          if coverTitle == nil {
            // design-lint:ignore:next bespoke_button_chrome -- reason: Decorative video thumbnail play glyph badge inside full-card button (DECISIONS.md)
            Image(systemName: "play.fill")
              .appFont(AppTextRole.caption.weight(.semibold))
              .foregroundStyle(theme.text(.primary))
              .frame(width: 28, height: 28)
              .background(theme.surface(.card), in: Circle())
              .overlay(Circle().strokeBorder(theme.border(.subtle), lineWidth: 0.5))
              .catbirdElevation(.raised)
              .padding(Space.sm)
              .accessibilityHidden(true)
          }
        }
        .catbirdClip(.sm)
        .videoFeedZoomSource(
          postURI: post.uri.uriString(),
          namespace: videoTransitionNamespace,
          cornerRadius: Radius.sm.value
        )

        authorRow(post, name: author)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .ignore)
    // The replacement element drops the Button trait on iOS 27; restore it for VoiceOver.
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel(videoAccessibilityLabel(author: author, detail: coverTitle ?? altText))
    .accessibilityHint(Text("Play this video in The Vids", comment: "Accessibility hint for a trending video preview card"))
  }

  private func videoAccessibilityLabel(author: String, detail: String?) -> Text {
    if let detail, !detail.isEmpty {
      return Text(
        "Video by \(author), \(detail)",
        comment: "Accessibility label for a trending video card — first variable is the creator name or handle, second is the video description or moderation warning"
      )
    }
    return Text(
      "Video by \(author)",
      comment: "Accessibility label for a trending video card — variable is the creator name or handle"
    )
  }

  private func openVideoFeed(startingAt post: AppBskyFeedDefs.PostView?) {
    #if os(iOS)
    if !reduceMotion, let onNavigateVideo {
      let source = VideoFeedZoomSource(
        sectionID: videoTransitionSectionID,
        postURI: post?.uri.uriString(),
        namespace: videoTransitionNamespace
      )
      onNavigateVideo(.videoFeedZoom(initialPost: post, source: source))
      return
    }
    #endif
    if let post {
      onSelectPost(post)
    } else {
      onSeeAll()
    }
  }

  /// The thumbnail area of a moderated preview: the cause's name over the
  /// neutral fill, with no media and no play badge.
  private func coveredThumbnail(title: String) -> some View {
    Rectangle()
      .fill(theme.surface(.elevated))
      .overlay {
        VStack(spacing: Space.xs) {
          Image(systemName: "eye.slash.fill")
            .appFont(AppTextRole.title2)
            .foregroundStyle(.secondary)
          Text(title)
            .appFont(AppTextRole.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .lineLimit(2)
        }
        .padding(.horizontal, Space.sm)
      }
      .accessibilityIdentifier("moderation.trendingVideoCover")
  }

  /// Small avatar beside the creator's name; the row keeps the fixed author height.
  private func authorRow(_ post: AppBskyFeedDefs.PostView, name: String) -> some View {
    HStack(alignment: .top, spacing: Space.sm) {
      AsyncProfileImage(
        url: post.author.finalAvatarURL(),
        displayName: post.author.displayName,
        handle: post.author.handle.description,
        size: authorAvatarSize,
        did: post.author.did.didString(),
        labels: post.author.labels
      )
      .accessibilityHidden(true)

      Text(name)
        .appFont(size: Typography.Size.caption, weight: .medium, relativeTo: .caption)
        .lineLimit(2)
        .multilineTextAlignment(.leading)
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
    .frame(width: cardWidth, height: authorHeight, alignment: .topLeading)
  }

  private var fallbackThumbnail: some View {
    Rectangle()
      .fill(theme.surface(.elevated))
      .overlay {
        Image(systemName: "play.rectangle")
          .appFont(AppTextRole.title2)
          .foregroundStyle(.secondary)
      }
  }
}

/// Flicker-free thumbnail loader for Trending Videos cards: renders Nuke memory hits synchronously
/// on frame 0 and retains the loaded bitmap across navigation returns instead of resetting on appear.
private struct TrendingVideoThumbnailImage<Fallback: View>: View {
  @Environment(\.catbirdTheme) private var theme
  let request: ImageRequest
  @ViewBuilder let fallback: () -> Fallback

  @State private var loadedIdentity: TrendingTopicImageRequests.Identity?
  @State private var loadedImage: Nuke.PlatformImage?
  @State private var didFail = false

  var body: some View {
    let identity = TrendingTopicImageRequests.identity(request)
    let displayImage: Nuke.PlatformImage? = if let cached = ImageLoadingManager.cachedImage(for: request) {
      cached
    } else if loadedIdentity == identity {
      loadedImage
    } else {
      nil
    }

    Group {
      if let displayImage {
        Image(platformImage: displayImage)
          .resizable()
          .scaledToFill()
      } else if didFail && loadedIdentity == identity {
        fallback()
      } else {
        theme.surface(.elevated)
      }
    }
    .task(id: identity) {
      if let cached = ImageLoadingManager.cachedImage(for: request) {
        loadedIdentity = identity
        loadedImage = cached
        didFail = false
        return
      }
      if loadedIdentity == identity, loadedImage != nil {
        return
      }
      didFail = false
      do {
        let response = try await ImageLoadingManager.shared.pipeline.imageTask(with: request).response
        guard !Task.isCancelled, !response.container.isPreview else { return }
        loadedIdentity = identity
        loadedImage = response.image
        didFail = false
      } catch is CancellationError {
        return
      } catch {
        loadedIdentity = identity
        didFail = true
      }
    }
  }
}
