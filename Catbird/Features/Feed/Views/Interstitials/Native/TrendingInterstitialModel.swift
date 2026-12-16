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
    let item: TrendingTopicDisplayItem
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

  private static var postCountCache: [Int: String] = [:]

  let showTopics: Bool
  let showVideos: Bool
  let effectiveSource: TrendingTopicsSource
  let canSwitchTopicSource: Bool
  let topicsHeading: String
  let topics: [Topic]
  /// Previews the account's policy lets the carousel list.
  let videos: [AppBskyFeedDefs.FeedViewPost]
  let videosState: TrendingInterstitialLayoutInput.Videos
  let policy: ModerationPolicy

  static let empty = TrendingInterstitialModel(
    showTopics: false, showVideos: false, effectiveSource: .global, canSwitchTopicSource: false,
    topicsHeading: TrendingInterstitialLayoutEngine.topicsHeading,
    topics: [], videos: [], videosState: .hidden, policy: .failClosed)

  var hasContent: Bool { !topics.isEmpty || videosState != .hidden }

  static func make(content: TrendingFeedContent, appState: AppState) -> TrendingInterstitialModel {
    let showTopics = appState.appSettings.showTrendingTopics
    let showVideos = appState.appSettings.showTrendingVideos
    let policy = appState.moderationPolicy

    let mutedWords = (try? appState.preferencesManager.getLocalPreferences())?.mutedWords ?? []
    let preparedClusterTrends = ClusterTrendFilter.prepare(content.clusterTrends, mutedWords: mutedWords)
    let hasClusterTrends = !preparedClusterTrends.isEmpty
    let hasGlobalTrends = !content.trends.isEmpty
    let canSwitchTopicSource = hasClusterTrends && hasGlobalTrends
    let requestedSource = appState.appSettings.resolvedTrendingTopicsSource
    let effectiveSource: TrendingTopicsSource
    if requestedSource == .communities && hasClusterTrends {
      effectiveSource = .communities
    } else if requestedSource == .global && hasGlobalTrends {
      effectiveSource = .global
    } else if hasClusterTrends {
      effectiveSource = .communities
    } else {
      effectiveSource = .global
    }

    let topicsHeading = effectiveSource == .communities
      ? TrendingInterstitialLayoutEngine.communitiesTopicsHeading
      : TrendingInterstitialLayoutEngine.topicsHeading

    let topics: [Topic]
    if showTopics {
      let visibleItems: [TrendingTopicDisplayItem]
      switch effectiveSource {
      case .communities:
        visibleItems = preparedClusterTrends.prefix(6).map { .community($0) }
      case .global:
        visibleItems = content.trends.prefix(6).map { .global($0) }
      }
      let artworks = appState.topicArtworks(for: visibleItems[...])
      topics = zip(visibleItems, artworks).map { item, artwork in
        topic(for: item, artwork: artwork)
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
    return TrendingInterstitialModel(
      showTopics: showTopics, showVideos: showVideos,
      effectiveSource: effectiveSource, canSwitchTopicSource: canSwitchTopicSource,
      topicsHeading: topicsHeading, topics: topics, videos: videos,
      videosState: videosState, policy: policy)
  }

  private static func topic(
    for item: TrendingTopicDisplayItem,
    artwork: (preview: TrendingTopicPreview, participants: [TrendingTopicPreview.Participant])
  ) -> Topic {
    // One evaluation gives both the media (the SwiftUI fan reads it without actors) and the
    // participants (trend actors first, then preview authors).
    let categoryName = item.eyebrowText
    let description = item.description
    let postCount = item.postCount > 0 ? postCountText(item.postCount) : nil
    let participants = artwork.participants
    return Topic(
      item: item,
      layout: .init(
        categoryName: categoryName, title: item.title, description: description,
        postCountText: postCount, participantCount: participants.count),
      symbol: TrendingTopicCategoryStyle.symbol(for: item.category),
      tint: TrendingTopicCategoryStyle.tint(for: item.category),
      media: Array(artwork.preview.media.prefix(3)),
      participants: participants,
      accessibilityLabel: [categoryName, item.title, description, postCount]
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
    TrendingInterstitialLayoutInput(
      width: width,
      typography: typography,
      topicsHeading: topicsHeading,
      topics: topics.map(\.layout),
      videos: videosState
    )
  }
}
#endif
