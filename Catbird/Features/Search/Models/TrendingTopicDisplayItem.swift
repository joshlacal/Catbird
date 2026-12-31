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

  // A broader result can carry the requested community ID. Its scene
  // describes where the conversation was measured.
  private func scopeLabel(for trend: ClusterTrendItem) -> String {
    #if os(iOS)
      switch trend.trendScope {
      case .scene, .sceneRollup:
        let title = trend.sceneTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let title, !title.isEmpty {
          return String(localized: "Across \(title)", comment: "Trend across a wider subject")
        }
        return String(localized: "Across communities")
      case .unknown:
        return String(localized: "Community trends")
      case .community:
        return trend.resolvedCommunityBadge
      }
    #else
      return trend.resolvedCommunityBadge
    #endif
  }

  var eyebrowText: String? {
    switch self {
    case .global(let topic):
      return topic.category.map(TrendingTopicCategoryStyle.name(for:))
    case .community(let trend):
      return scopeLabel(for: trend)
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

  // A recent fetch only dates the read. Community rankings lack the source
  // publication, count window end and expiry needed to display current activity.
  private var communityMetrics: ClusterTrendMetrics? {
    #if os(iOS)
      nil
    #else
      clusterTrend?.metrics
    #endif
  }

  var isHot: Bool {
    if let topic = globalTrend { return topic.status == "hot" }
    guard let metrics = communityMetrics else { return false }
    return metrics.lift >= 5.0 && metrics.authors6h >= 10
  }

  var postCount: Int? { globalTrend?.postCount ?? communityMetrics?.posts6h }

  var authorsCount: Int? { communityMetrics?.authors6h }

  var lift: Double? { communityMetrics?.lift }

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
      #if os(iOS)
        if trend.trendScope == .community {
          return String(localized: "Open posts in \(trend.resolvedCommunityBadge)")
        }
        return String(localized: "Open posts about this topic")
      #else
        return String(
          localized: "Open posts trending in \(trend.resolvedCommunityBadge)",
          comment: "Accessibility hint for a localized community trending topic row."
        )
      #endif
    }
  }

  var filterChipKey: String? {
    switch self {
    case .global(let topic):
      return topic.category
    case .community(let trend):
      #if os(iOS)
        if trend.trendScope == .scene || trend.trendScope == .sceneRollup {
          return "scene-" + (trend.sceneSlug ?? scopeLabel(for: trend))
        }
      #endif
      return scopeLabel(for: trend)
    }
  }

  var filterChipTitle: String? {
    switch self {
    case .global(let topic):
      return topic.category.map(TrendingTopicCategoryStyle.name(for:))
    case .community(let trend):
      return scopeLabel(for: trend)
    }
  }
}
