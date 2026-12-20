import Foundation
import Petrel

/// Unified presentation adapter for global Bluesky trends and localized cluster trends.
enum TrendingTopicDisplayItem: Identifiable, Hashable, Sendable {
  case global(AppBskyUnspeccedDefs.TrendView)
  case community(ClusterTrendItem)

  var id: String {
    switch self {
    case .global(let topic):
      return topic.link.isEmpty ? topic.topic : topic.link
    case .community(let trend):
      return trend.trendId
    }
  }

  var isCommunity: Bool {
    if case .community = self { return true }
    return false
  }

  var globalTrend: AppBskyUnspeccedDefs.TrendView? {
    if case .global(let topic) = self { return topic }
    return nil
  }

  var clusterTrend: ClusterTrendItem? {
    if case .community(let trend) = self { return trend }
    return nil
  }

  var title: String {
    switch self {
    case .global(let topic):
      let trimmed = topic.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? topic.topic : trimmed
    case .community(let trend):
      return trend.resolvedDisplayName
    }
  }

  var category: String? {
    switch self {
    case .global(let topic):
      return topic.category
    case .community(let trend):
      return trend.category
    }
  }

  var eyebrowText: String? {
    switch self {
    case .global(let topic):
      return topic.category.map(TrendingTopicCategoryStyle.name(for:))
    case .community(let trend):
      return trend.resolvedCommunityBadge
    }
  }

  var description: String? {
    switch self {
    case .global(let topic):
      return TrendingTopicPresentation.description(for: topic)
    case .community(let trend):
      return TrendingTopicPresentation.description(for: trend)
    }
  }

  var isHot: Bool {
    switch self {
    case .global(let topic):
      return topic.status == "hot"
    case .community(let trend):
      return trend.metrics.lift >= 5.0 && trend.metrics.authors6h >= 10
    }
  }

  var postCount: Int {
    switch self {
    case .global(let topic):
      return topic.postCount
    case .community(let trend):
      return trend.metrics.posts6h
    }
  }

  var authorsCount: Int? {
    switch self {
    case .global:
      return nil
    case .community(let trend):
      return trend.metrics.authors6h
    }
  }

  var lift: Double? {
    switch self {
    case .global:
      return nil
    case .community(let trend):
      return trend.metrics.lift
    }
  }

  var startedAt: Date? {
    switch self {
    case .global(let topic):
      return topic.startedAt.date
    case .community:
      return nil
    }
  }

  var previewKey: String {
    switch self {
    case .global(let topic):
      return topic.link
    case .community(let trend):
      return trend.resolvedFeedURIString
    }
  }

  var samplePostURIs: [ATProtocolURI] {
    switch self {
    case .global:
      return []
    case .community(let trend):
      return trend.resolvedSamplePostURIs
    }
  }

  var seedActors: [AppBskyActorDefs.ProfileViewBasic] {
    switch self {
    case .global(let topic):
      return topic.actors
    case .community:
      return []
    }
  }

  var feedURI: ATProtocolURI? {
    switch self {
    case .global(let topic):
      return TrendingTopicPreviewPolicy.feedURI(for: topic.link)
    case .community(let trend):
      return trend.resolvedFeedURI
    }
  }

  var copilotContext: CopilotContext {
    .topic(name: title, description: description, link: previewKey)
  }

  var accessibilityHintText: String {
    switch self {
    case .global:
      return String(localized: "Open posts about this topic")
    case .community(let trend):
      return String(
        localized: "Open posts trending in \(trend.resolvedCommunityBadge)",
        comment: "Accessibility hint for a localized community trending topic row."
      )
    }
  }

  var filterChipKey: String? {
    switch self {
    case .global(let topic):
      return topic.category
    case .community(let trend):
      return trend.resolvedCommunityBadge
    }
  }

  var filterChipTitle: String? {
    switch self {
    case .global(let topic):
      return topic.category.map(TrendingTopicCategoryStyle.name(for:))
    case .community(let trend):
      return trend.resolvedCommunityBadge
    }
  }
}
