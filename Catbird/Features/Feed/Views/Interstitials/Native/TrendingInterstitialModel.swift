#if os(iOS)
import Foundation
import Petrel

// MARK: - Trending Interstitial Model

/// What the trending interstitial shows, derived from `TrendingFeedContent` and live app state:
/// trending settings, the moderation policy and each topic's moderated preview. Built inside observation tracking, so any of those changing
/// rebuilds it.
@MainActor
struct TrendingInterstitialModel {
  struct Topic {
    let trend: AppBskyUnspeccedDefs.TrendView
    let layout: TrendingInterstitialLayoutInput.Topic
    let symbol: String
    let tint: TrendingTopicCategoryStyle.Tint
    /// Decorative preview stills (at most three), already moderated.
    let media: [TrendingTopicPreview.Media]
    /// "Who is chatting" avatars, already moderated.
    let participants: [TrendingTopicPreview.Participant]
    /// `accessibilityElement(children: .combine)` over the card's visible text.
    let accessibilityLabel: String
  }

  struct VideoCard {
    enum Thumbnail: Equatable {
      /// Moderation covers the preview: show the cause, never request the image.
      case covered(title: String)
      case image(URL)
      case none
    }

    let post: AppBskyFeedDefs.PostView
    let uri: String
    let authorName: String
    let thumbnail: Thumbnail
    let accessibilityLabel: String
  }

  static let emptyVideosMessage: String = String(
    localized: "No video previews right now. Pull to refresh, or open The Vids.",
    comment: "Empty state message when trending video previews are unavailable"
  )

  private struct ArtworkSnapshot: Equatable {
    let preview: TrendingTopicPreview
    let participants: [TrendingTopicPreview.Participant]
  }

  private struct MakeCacheEntry {
    let content: TrendingFeedContent
    let showTopics: Bool
    let showVideos: Bool
    let policy: ModerationPolicy
    let artworks: [ArtworkSnapshot]
    let model: TrendingInterstitialModel

    func matches(
      content: TrendingFeedContent,
      showTopics: Bool,
      showVideos: Bool,
      policy: ModerationPolicy,
      artworks: [ArtworkSnapshot]
    ) -> Bool {
      self.showTopics == showTopics
        && self.showVideos == showVideos
        && self.policy == policy
        && self.artworks == artworks
        && self.content == content
    }
  }

  private static var postCountCache: [Int: String] = [:]
  private static var cachedMake: MakeCacheEntry?

  static func clearCache() {
    cachedMake = nil
  }

  let showTopics: Bool
  let showVideos: Bool
  let topics: [Topic]
  let layoutTopics: [TrendingInterstitialLayoutInput.Topic]
  /// Previews the account's policy lets the carousel list.
  let videos: [AppBskyFeedDefs.FeedViewPost]
  let videosState: TrendingInterstitialLayoutInput.Videos
  let policy: ModerationPolicy

  init(
    showTopics: Bool,
    showVideos: Bool,
    topics: [Topic],
    videos: [AppBskyFeedDefs.FeedViewPost],
    videosState: TrendingInterstitialLayoutInput.Videos,
    policy: ModerationPolicy
  ) {
    self.showTopics = showTopics
    self.showVideos = showVideos
    self.topics = topics
    self.layoutTopics = topics.map(\.layout)
    self.videos = videos
    self.videosState = videosState
    self.policy = policy
  }

  static let empty = TrendingInterstitialModel(
    showTopics: false, showVideos: false, topics: [], videos: [], videosState: .hidden, policy: .failClosed)

  var hasContent: Bool { !topics.isEmpty || videosState != .hidden }

  static func make(content: TrendingFeedContent, appState: AppState) -> TrendingInterstitialModel {
    // Always read all `@Observable` inputs before checking `cachedMake` so `withObservationTracking`
    // in `TrendingInterstitialCell.rebuildModel()` registers every dependency even on a cache hit.
    let showTopics = appState.appSettings.showTrendingTopics
    let showVideos = appState.appSettings.showTrendingVideos
    let policy = appState.moderationPolicy
    let visibleTrends = content.trends.prefix(6)
    let rawArtworks: [(preview: TrendingTopicPreview, participants: [TrendingTopicPreview.Participant])] =
      showTopics ? appState.topicArtworks(for: visibleTrends) : []
    var artworkSnapshots: [ArtworkSnapshot] = []
    artworkSnapshots.reserveCapacity(rawArtworks.count)
    for item in rawArtworks {
      artworkSnapshots.append(ArtworkSnapshot(preview: item.preview, participants: item.participants))
    }

    if let cached = cachedMake,
       cached.matches(
        content: content,
        showTopics: showTopics,
        showVideos: showVideos,
        policy: policy,
        artworks: artworkSnapshots
       ) {
      return cached.model
    }

    let topics: [Topic]
    if showTopics {
      topics = zip(visibleTrends, rawArtworks).map { trend, artwork in
        topic(for: trend, artwork: artwork)
      }
    } else {
      topics = []
    }

    var videos: [AppBskyFeedDefs.FeedViewPost] = []
    var videosState = TrendingInterstitialLayoutInput.Videos.hidden
    if showVideos && !content.videos.isEmpty {
      videos = TrendingVideoModeration.listed(content.videos, policy: policy)
      videosState = videos.isEmpty ? .empty(message: emptyVideosMessage) : .cards(count: videos.count)
    }
    let resolved = TrendingInterstitialModel(
      showTopics: showTopics, showVideos: showVideos, topics: topics, videos: videos,
      videosState: videosState, policy: policy)
    cachedMake = MakeCacheEntry(
      content: content,
      showTopics: showTopics,
      showVideos: showVideos,
      policy: policy,
      artworks: artworkSnapshots,
      model: resolved
    )
    return resolved
  }

  private static func topic(
    for trend: AppBskyUnspeccedDefs.TrendView,
    artwork: (preview: TrendingTopicPreview, participants: [TrendingTopicPreview.Participant])
  ) -> Topic {
    // One evaluation gives both the media (the SwiftUI fan reads it without actors) and the
    // participants (trend actors first, then preview authors).
    let categoryName = trend.category.map(TrendingTopicCategoryStyle.name(for:))
    let description = TrendingTopicPresentation.description(for: trend)
    let postCount = trend.postCount > 0 ? postCountText(trend.postCount) : nil
    let participants = artwork.participants
    return Topic(
      trend: trend,
      layout: .init(
        categoryName: categoryName, title: trend.displayName, description: description,
        postCountText: postCount, participantCount: participants.count),
      symbol: TrendingTopicCategoryStyle.symbol(for: trend.category),
      tint: TrendingTopicCategoryStyle.tint(for: trend.category),
      media: Array(artwork.preview.media.prefix(3)),
      participants: participants,
      accessibilityLabel: [categoryName, trend.displayName, description, postCount]
        .compactMap { $0 }.joined(separator: ", "))
  }

  /// "48K posts": compact notation, as the topic rows in Search.
  static func postCountText(_ count: Int) -> String {
    if let cached = postCountCache[count] { return cached }
    let compactCount = count.formatted(.number.notation(.compactName))
    let formatted = String(
      localized: "\(compactCount) posts",
      comment: "Compact post count on a trending topic card — variable is a compact formatted count such as '48K'."
    )
    if postCountCache.count >= 256 {
      postCountCache.removeAll(keepingCapacity: true)
    }
    postCountCache[count] = formatted
    return formatted
  }

  /// One video card, as `TrendingVideosSection.videoCard` derives it.
  static func videoCard(for post: AppBskyFeedDefs.PostView, policy: ModerationPolicy) -> VideoCard {
    let cover = TrendingVideoModeration.thumbnailUI(for: post, policy: policy)
    let coverTitle = cover.blur ? ModerationPresentation.title(for: cover) : nil
    let altText = cover.blur ? nil : TrendingVideoModeration.videoAltText(in: post)
    let thumbnail: VideoCard.Thumbnail
    if let coverTitle {
      thumbnail = .covered(title: coverTitle)
    } else if let url = TrendingVideoModeration.videoThumbnailURL(in: post) {
      thumbnail = .image(url)
    } else {
      thumbnail = .none
    }
    let displayName = post.author.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
    let author = displayName.flatMap { $0.isEmpty ? nil : $0 } ?? "@\(post.author.handle)"
    let detail = coverTitle ?? altText
    let accessibilityLabel: String
    if let detail {
      accessibilityLabel = String(
        localized: "Video by \(author), \(detail)",
        comment: "VoiceOver label for a trending video card with description or moderation label — first variable is the author name, second is the video alt text or moderation cover title."
      )
    } else {
      accessibilityLabel = String(
        localized: "Video by \(author)",
        comment: "VoiceOver label for a trending video card — variable is the author name."
      )
    }
    return VideoCard(
      post: post, uri: post.uri.uriString(), authorName: author, thumbnail: thumbnail,
      accessibilityLabel: accessibilityLabel)
  }

  func layoutInput(width: CGFloat, typography: TrendingInterstitialTypography) -> TrendingInterstitialLayoutInput {
    TrendingInterstitialLayoutInput(width: width, typography: typography, topics: layoutTopics, videos: videosState)
  }
}
#endif
