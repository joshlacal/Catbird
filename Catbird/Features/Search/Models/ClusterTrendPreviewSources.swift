import Petrel

/// A row may supply a subset before the first list arrives. Only a list response can
/// replace that snapshot afterwards, including when the new list is empty.
struct ClusterTrendPreviewSources {
  private struct Source: Equatable {
    let communityID: Int
    let fingerprint: String
    let samples: [ATProtocolURI]

    init(_ trend: ClusterTrendItem) {
      communityID = trend.communityId
      fingerprint = trend.evidenceFingerprint
      samples = trend.resolvedSamplePostURIs
    }
  }

  private var sources: [String: Source] = [:]
  private var hasList = false

  func samples(for link: String) -> [ATProtocolURI]? {
    sources[link]?.samples
  }

  func matches(_ trend: ClusterTrendItem) -> Bool {
    guard let source = sources[trend.resolvedFeedURIString] else { return false }
    return source.communityID == trend.communityId && source.fingerprint == trend.evidenceFingerprint
      && source.samples == trend.resolvedSamplePostURIs
  }

  /// Return links whose previously selected, fetched or pending media is no longer valid.
  mutating func update(_ trends: [ClusterTrendItem], replacing: Bool) -> Set<String> {
    guard replacing || !hasList else { return [] }
    hasList = replacing
    var next = replacing ? [:] : sources
    var seen = Set<String>()
    for trend in trends {
      let link = trend.resolvedFeedURIString
      guard ClusterTrendItem.parseTrendFeedURI(link) != nil, seen.insert(link).inserted else { continue }
      if next.count >= 100 && next[link] == nil { break }
      next[link] = Source(trend)
    }
    let invalid = Set(sources.keys.filter { next[$0] != sources[$0] })
    sources = next
    return invalid
  }
}
