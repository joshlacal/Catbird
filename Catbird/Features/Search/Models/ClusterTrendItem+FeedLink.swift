import Petrel

extension ClusterTrendItem {
  /// A missing optional URI can use the synthesized feed parameters. All supplied identifiers must agree.
  var verifiedTrendFeedURI: ATProtocolURI? {
    let expected = Self.feedURIPrefix + trendId
    guard Self.parseTrendFeedURI(expected) == trendId,
      feedUri == nil || feedUri == expected,
      feedParams.trendId == trendId, feedParams.communityId == communityId, feedParams.feed == expected,
      let uri = resolvedFeedURI, uri.uriString() == expected
    else { return nil }
    return uri
  }
}
