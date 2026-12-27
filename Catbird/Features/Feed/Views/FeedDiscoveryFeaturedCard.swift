import Petrel
import SwiftUI

/// Editorial featured feed card for the Discover Feeds storefront:
/// header with squircle icon and instant Add action, four interactive hairline-divided stats,
/// and an expandable inline Velocity drawer with recent activity and live sample posts.
struct FeedDiscoveryFeaturedCard: View {
  @Environment(AppState.self) private var appState
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  let feed: AppBskyFeedDefs.GeneratorView
  let preview: FeedDiscoveryPreviewModel
  let onSelectFeed: () -> Void
  let onOpenFeed: () -> Void
  let onOpenProfile: (String) -> Void
  let onOpenPost: (ATProtocolURI) -> Void
  let onSelectCategory: (FeedDiscoveryCategory) -> Void

  @State private var isVelocityExpanded = false
  @State private var velocityReloadToken = 0
  @State private var isLiking = false
  @State private var liked = false
  @State private var likeURI: ATProtocolURI?
  @State private var seededFeedID: String?
  @State private var countIncludesViewerLike = false

  private var effectiveReduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: reduceMotion)
  }

  private var category: FeedDiscoveryCategory? {
    FeedDiscoveryCategoryClassifier.primaryCategory(for: feed)
  }

  private var displayedLikeCount: Int {
    let base = max(0, (feed.likeCount ?? 0) - (countIncludesViewerLike ? 1 : 0))
    return base + (liked ? 1 : 0)
  }

  private var velocityTaskID: String {
    isVelocityExpanded ? "\(feed.id)#\(velocityReloadToken)" : ""
  }

  private var isPreviewForThisFeed: Bool {
    preview.selectedFeedURI == feed.id
  }

  private var velocityEstimate: FeedVelocityEstimate? {
    guard isPreviewForThisFeed else { return nil }
    switch preview.state {
    case .loaded:
      return FeedVelocityEstimator.estimate(from: preview.posts)
    case .empty, .filtered:
      return .empty
    case .idle, .loading, .failed:
      return nil
    }
  }

  private var isMeasuringPace: Bool {
    guard isVelocityExpanded else { return false }
    guard isPreviewForThisFeed else { return true }
    switch preview.state {
    case .idle, .loading:
      return true
    case .loaded, .empty, .filtered, .failed:
      return false
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      headerRow
        .padding(Space.lg)

      FeedProductFacts(
        likeCount: displayedLikeCount,
        liked: liked,
        isLiking: isLiking,
        pace: velocityEstimate,
        isMeasuringPace: isMeasuringPace,
        isVelocityExpanded: isVelocityExpanded,
        creatorHandle: feed.creator.handle.description,
        category: category,
        onToggleLike: toggleLike,
        onToggleVelocity: toggleVelocityDrawer,
        onSelectCreator: { onOpenProfile(feed.creator.did.didString()) },
        onSelectCategory: onSelectCategory
      )

      if isVelocityExpanded {
        velocityDrawer
          .catbirdTransition(.opacity)
      }
    }
    .catbirdCard(.panel)
    .catbirdAnimation(.enter, value: isVelocityExpanded)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("feed.storefront.featuredCard")
    .task(id: feed.id) {
      seedViewerLike()
    }
    .task(id: velocityTaskID) {
      guard isVelocityExpanded else { return }
      if !isPreviewForThisFeed || preview.state == .idle {
        await preview.load(feed: feed)
      }
    }
    .onChange(of: preview.selectedFeedURI) { _, newURI in
      if isVelocityExpanded && newURI != feed.id {
        velocityReloadToken += 1
      }
    }
    .onChange(of: preview.state == .idle) { _, isIdle in
      if isVelocityExpanded && isIdle {
        velocityReloadToken += 1
      }
    }
  }

  private var headerRow: some View {
    let isStacked = dynamicTypeSize.isAccessibilitySize
    let layout =
      isStacked
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.md))
      : AnyLayout(HStackLayout(alignment: .top, spacing: Space.md))
    return layout {
      Button(action: onSelectFeed) {
        HStack(alignment: .top, spacing: Space.md) {
          FeedArtwork(feed: feed, size: AvatarSize.lg)
          VStack(alignment: .leading, spacing: Space.xs) {
            Text(feed.displayName)
              .appFont(AppTextRole.headline)
              .foregroundStyle(theme.text(.primary))
              .lineLimit(2)
            Text(verbatim: "@\(feed.creator.handle.description)")
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(1)
            if let description = feed.description?.trimmingCharacters(in: .whitespacesAndNewlines),
              !description.isEmpty
            {
              Text(description)
                .appFont(AppTextRole.footnote)
                .foregroundStyle(theme.text(.primary))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("feed.storefront.featured.header")

      FeedLibraryButton(feed: feed, size: .compact, onOpen: onOpenFeed)
    }
  }

  private var velocityDrawer: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      if let estimate = velocityEstimate {
        HStack(spacing: Space.xs) {
          Image(systemName: estimate.symbolName)
            .foregroundStyle(theme.accentText)
            .accessibilityHidden(true)
          Text(estimate.detailLabel)
            .appFont(AppTextRole.caption.weight(.semibold))
            .foregroundStyle(theme.text(.secondary))
        }
      }

      drawerSamplePosts

      Button("Open Feed", action: onOpenFeed)
        .buttonStyle(.catbird(.primary, size: .md, fullWidth: true))
        .accessibilityIdentifier("feed.storefront.featured.openFeed")
    }
    .padding(Space.lg)
    .background(theme.surface(.grouped))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("feed.storefront.featured.velocityDrawer")
  }

  @ViewBuilder
  private var drawerSamplePosts: some View {
    if isMeasuringPace {
      ProgressView("Loading live posts…")
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.md)
    } else if isPreviewForThisFeed, preview.state == .loaded, !preview.posts.isEmpty {
      VStack(spacing: Space.md) {
        ForEach(Array(preview.posts.prefix(2)), id: \.id) { post in
          FeedFeaturedSamplePostRow(post: post) {
            onOpenPost(post.post.uri)
          }
        }
      }
    } else if isPreviewForThisFeed, case .failed(let message) = preview.state {
      ErrorStateView(
        message: message, style: .compact,
        retryAction: {
          Task { await preview.load(feed: feed, forceRefresh: true) }
        }
      )
    } else {
      Text("No recent posts available to preview.")
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
    }
  }

  private func toggleVelocityDrawer() {
    Motion.withAnimation(.enter, reduceMotion: effectiveReduceMotion) {
      isVelocityExpanded.toggle()
    }
  }

  private func seedViewerLike() {
    guard seededFeedID != feed.id else { return }
    if let uri = feed.viewer?.like {
      liked = true
      likeURI = uri
      countIncludesViewerLike = true
    } else {
      liked = false
      likeURI = nil
      countIncludesViewerLike = false
    }
    seededFeedID = feed.id
  }

  private func toggleLike() {
    guard !isLiking else { return }
    Task { @MainActor in
      isLiking = true
      defer { isLiking = false }
      if liked {
        guard let existingURI = likeURI else { return }
        if await FeedLikeService.unlike(likeURI: existingURI, appState: appState) {
          liked = false
          likeURI = nil
        }
      } else {
        let result = await FeedLikeService.like(feed: feed, appState: appState)
        if result.succeeded {
          liked = true
          likeURI = result.uri
        }
      }
    }
  }
}

/// Interactive live sample post inside the featured storefront card's Velocity drawer.
private struct FeedFeaturedSamplePostRow: View {
  let post: AppBskyFeedDefs.FeedViewPost
  let onTap: () -> Void

  @Environment(\.catbirdTheme) private var theme

  private var feedPost: AppBskyFeedPost? {
    post.post.record.decoded(AppBskyFeedPost.self)
  }

  private var postText: String {
    feedPost?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
  }

  private var createdAt: Date {
    feedPost?.createdAt.date ?? post.post.indexedAt.date
  }

  private var authorDisplayName: String {
    let name = post.post.author.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return name.isEmpty ? post.post.author.handle.description : name
  }

  var body: some View {
    Button(action: onTap) {
      VStack(alignment: .leading, spacing: Space.sm) {
        HStack(spacing: Space.sm) {
          ProfileAvatarView(
            url: post.post.author.finalAvatarURL(),
            fallbackText: String(authorDisplayName.prefix(1)).uppercased(),
            size: AvatarSize.xs
          )
          .accessibilityHidden(true)

          Text(authorDisplayName)
            .appFont(AppTextRole.footnote.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)

          Text(verbatim: "@\(post.post.author.handle.description)")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)

          Spacer(minLength: Space.xs)

          Text(createdAt, format: .relative(presentation: .named, unitsStyle: .abbreviated))
            .appFont(AppTextRole.caption2)
            .monospacedDigit()
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
        }

        if !postText.isEmpty {
          Text(postText)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.primary))
            .lineLimit(3)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(Space.md)
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
      .catbirdCard(.embed, radius: .sm)
      .contentShape(Radius.sm.shape)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityHint(String(localized: "Opens the post thread", comment: "VoiceOver hint for live sample post"))
    .accessibilityIdentifier("feed.storefront.featured.samplePost.\(post.id)")
  }
}
