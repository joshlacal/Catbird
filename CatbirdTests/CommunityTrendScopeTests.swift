import Foundation
import Testing

@testable import Catbird

@Suite("Trend scope attribution")
struct CommunityTrendScopeTests {
  private func decode(scope: Any?) throws -> ClusterTrendItem {
    let requested = ClusterTrendItem(
      trendId: "trend123", dedupKey: "birds", communityId: 160, communityLabel: "UK birders",
      sceneTitle: "Wildlife", label: "Spring migration", metrics: .init(authors6h: 6, posts6h: 9)
    )
    let data = try JSONEncoder().encode(requested)
    var payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    payload["scope"] = scope
    return try JSONDecoder().decode(ClusterTrendItem.self, from: JSONSerialization.data(withJSONObject: payload))
  }

  @Test("Missing, null and unsupported scopes never attribute evidence to the requested community")
  func neutralAttribution() throws {
    for scope: Any? in [nil, NSNull(), "", "future_scope"] {
      let trend = try decode(scope: scope)
      #expect(trend.trendScope == .unknown)
      #expect(trend.scope == (scope as? String ?? "unknown"))
      #expect(trend.resolvedCommunityBadge == String(localized: "Community trends"))
      #expect(trend.communityLabel == "UK birders")
      #expect(trend.feedParams.communityId == 160)
      #expect(trend.feedParams.trendId == "trend123")
      #expect(trend.resolvedFeedURIString == ClusterTrendItem.feedURIPrefix + "trend123")
      #if os(iOS)
        let item = TrendingTopicDisplayItem.community(trend)
        #expect(item.eyebrowText == String(localized: "Community trends"))
        #expect(item.filterChipTitle == item.eyebrowText)
        #expect(item.accessibilityHintText == String(localized: "Open posts about this topic"))
      #endif
    }
  }

  @Test("Only explicit community scope uses the requested community as the iOS badge")
  func explicitScopes() throws {
    let community = try decode(scope: "community")
    #expect(community.trendScope == .community)
    #expect(community.resolvedCommunityBadge == "UK birders")
    for scope in [ClusterTrendScope.scene, .sceneRollup] {
      let broader = try decode(scope: scope.rawValue)
      #expect(broader.trendScope == scope)
      #expect(broader.feedParams == community.feedParams)
      #if os(iOS)
        let item = TrendingTopicDisplayItem.community(broader)
        #expect(item.eyebrowText == "Across Wildlife")
        #expect(item.accessibilityHintText == String(localized: "Open posts about this topic"))
      #endif
    }
  }
}
