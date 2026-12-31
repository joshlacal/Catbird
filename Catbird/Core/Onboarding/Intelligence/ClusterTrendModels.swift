import Foundation
import Petrel

// MARK: - Cluster Trends Wire Models (`blue.catbird.intel.getClusterTrends` / `getClusterTrendFeed`)

public enum ClusterTrendScope: String, Codable, Hashable, Sendable {
  case community
  case sceneRollup = "scene_rollup"
  case scene
  case unknown

  public init(rawScope: String) {
    self = ClusterTrendScope(rawValue: rawScope) ?? .unknown
  }
}

public enum ClusterTrendChannel: String, Codable, Hashable, Sendable {
  case anchor
  case link
  case tag
  case entity
  case multi
  case unknown

  public init(rawChannel: String) {
    self = ClusterTrendChannel(rawValue: rawChannel) ?? .unknown
  }
}

public struct ClusterTrendMetrics: Codable, Hashable, Sendable {
  public let authors6h: Int
  public let posts6h: Int
  public let expectedAuthors6h: Double
  public let burstZ: Double
  public let lift: Double
  public let rankScore: Double
  public let clusterSpecificity: Double
  public let engagers6h: Int
  public let likes6h: Int
  public let reposts6h: Int
  public let quoteAuthors6h: Int
  public let replyAuthors6h: Int
  public let globalReplies: Int
  public let globalQuotes: Int
  public let dunkRatio: Double

  public init(
    authors6h: Int,
    posts6h: Int,
    expectedAuthors6h: Double = 0,
    burstZ: Double = 0,
    lift: Double = 1,
    rankScore: Double = 0,
    clusterSpecificity: Double = 0,
    engagers6h: Int = 0,
    likes6h: Int = 0,
    reposts6h: Int = 0,
    quoteAuthors6h: Int = 0,
    replyAuthors6h: Int = 0,
    globalReplies: Int = 0,
    globalQuotes: Int = 0,
    dunkRatio: Double = 0
  ) {
    self.authors6h = authors6h
    self.posts6h = posts6h
    self.expectedAuthors6h = expectedAuthors6h
    self.burstZ = burstZ
    self.lift = lift
    self.rankScore = rankScore
    self.clusterSpecificity = clusterSpecificity
    self.engagers6h = engagers6h
    self.likes6h = likes6h
    self.reposts6h = reposts6h
    self.quoteAuthors6h = quoteAuthors6h
    self.replyAuthors6h = replyAuthors6h
    self.globalReplies = globalReplies
    self.globalQuotes = globalQuotes
    self.dunkRatio = dunkRatio
  }
}

public struct ClusterTrendPostRef: Codable, Hashable, Sendable {
  public let post: String

  public init(post: String) {
    self.post = post
  }
}

public struct ClusterTrendFeedParams: Codable, Hashable, Sendable {
  public let feed: String
  public let trendId: String
  public let communityId: Int

  public init(feed: String, trendId: String, communityId: Int) {
    self.feed = feed
    self.trendId = trendId
    self.communityId = communityId
  }
}

public struct ClusterTrendItem: Identifiable, Codable, Hashable, Sendable {
  public static let feedURIPrefix = "at://did:web:intel.catbird.blue/app.bsky.feed.generator/trend-"

  /// Extracts `trendId` from a scoped cluster-trend feed generator URI
  /// (`at://did:web:intel.catbird.blue/app.bsky.feed.generator/trend-<id>`),
  /// returning `nil` for ordinary Bluesky feed generator URIs.
  public static func parseTrendFeedURI(_ uriString: String) -> String? {
    let trimmed = uriString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix(feedURIPrefix) else { return nil }
    let rawID = String(trimmed.dropFirst(feedURIPrefix.count))
    guard (3...80).contains(rawID.count), !rawID.contains("/") else { return nil }
    let isValid = rawID.unicodeScalars.allSatisfy { scalar in
      (scalar.value >= 0x30 && scalar.value <= 0x39)
        || (scalar.value >= 0x41 && scalar.value <= 0x5A)
        || (scalar.value >= 0x61 && scalar.value <= 0x7A)
        || scalar == "_"
        || scalar == "-"
    }
    return isValid ? rawID : nil
  }

  public static func isClusterTrendFeedURI(_ uri: ATProtocolURI) -> Bool {
    parseTrendFeedURI(uri.uriString()) != nil
  }

  public let trendId: String
  public let dedupKey: String
  public let scope: String
  public let communityId: Int
  public let communityLabel: String
  public let sceneSlug: String?
  public let sceneTitle: String?
  public let macroCategory: String?
  public let alsoTrendingInCommunityIds: [Int]
  public let sourceCommunityIds: [Int]?
  public let channel: String
  public let signalKey: String
  public let displayName: String?
  public let description: String?
  public let category: String?
  public let label: String
  public let summary: String?
  public let feedUri: String?
  public let evidenceFingerprint: String
  public let metrics: ClusterTrendMetrics
  public let anchorPost: ClusterTrendPostRef?
  public let samplePosts: [ClusterTrendPostRef]
  public let feedParams: ClusterTrendFeedParams

  public var id: String { trendId }

  public var trendScope: ClusterTrendScope {
    ClusterTrendScope(rawScope: scope)
  }

  public var trendChannel: ClusterTrendChannel {
    ClusterTrendChannel(rawChannel: channel)
  }

  /// Display title preferring the namer-generated `displayName` and falling back to `label`.
  public var resolvedDisplayName: String {
    let trimmedDisplay = (displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedDisplay.isEmpty {
      return trimmedDisplay
    }
    let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmedLabel.isEmpty ? signalKey : trimmedLabel
  }

  /// Only use a supplied label when the scope is known.
  public var resolvedCommunityBadge: String {
    // A result can carry the requested community even when it was measured elsewhere.
    guard trendScope != .unknown else { return String(localized: "Community trends") }
    let trimmedLabel = communityLabel.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedLabel.isEmpty { return trimmedLabel }
    if let sceneTitle = sceneTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !sceneTitle.isEmpty {
      return sceneTitle
    }
    if let slug = sceneSlug?.trimmingCharacters(in: .whitespacesAndNewlines), !slug.isEmpty {
      return
        slug
        .replacingOccurrences(of: "-", with: " ")
        .replacingOccurrences(of: "_", with: " ")
        .localizedCapitalized
    }
    return String(localized: "Community", comment: "Fallback community badge label for a localized cluster trend.")
  }

  /// Deduplicated sample post URIs (`anchorPost` first, then `samplePosts`), capped at 10.
  public var resolvedSamplePostURIs: [ATProtocolURI] {
    var seen = Set<String>()
    var uris: [ATProtocolURI] = []
    uris.reserveCapacity(min(10, 1 + samplePosts.count))
    let rawCandidates = [anchorPost?.post].compactMap { $0 } + samplePosts.map(\.post)
    for raw in rawCandidates {
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, seen.insert(trimmed).inserted,
        let uri = try? ATProtocolURI(uriString: trimmed)
      else { continue }
      uris.append(uri)
      if uris.count == 10 { break }
    }
    return uris
  }

  /// Scoped ATProto feed generator URI (`at://did:web:intel.catbird.blue/app.bsky.feed.generator/trend-<id>`).
  public var resolvedFeedURIString: String {
    if let feedUri = feedUri?.trimmingCharacters(in: .whitespacesAndNewlines), !feedUri.isEmpty {
      return feedUri
    }
    let paramFeed = feedParams.feed.trimmingCharacters(in: .whitespacesAndNewlines)
    if !paramFeed.isEmpty {
      return paramFeed
    }
    return "\(Self.feedURIPrefix)\(trendId)"
  }

  public var resolvedFeedURI: ATProtocolURI? {
    try? ATProtocolURI(uriString: resolvedFeedURIString)
  }

  enum CodingKeys: String, CodingKey {
    case trendId
    case dedupKey
    case scope
    case communityId
    case communityLabel
    case sceneSlug
    case sceneTitle
    case macroCategory
    case alsoTrendingInCommunityIds
    case sourceCommunityIds
    case channel
    case signalKey
    case displayName
    case description
    case category
    case label
    case summary
    case feedUri
    case evidenceFingerprint
    case metrics
    case anchorPost
    case samplePosts
    case feedParams
  }

  public init(
    trendId: String,
    dedupKey: String,
    scope: String = "community",
    communityId: Int,
    communityLabel: String,
    sceneSlug: String? = nil,
    sceneTitle: String? = nil,
    macroCategory: String? = nil,
    alsoTrendingInCommunityIds: [Int] = [],
    sourceCommunityIds: [Int]? = nil,
    channel: String = "multi",
    signalKey: String = "",
    displayName: String? = nil,
    description: String? = nil,
    category: String? = nil,
    label: String,
    summary: String? = nil,
    feedUri: String? = nil,
    evidenceFingerprint: String = "",
    metrics: ClusterTrendMetrics,
    anchorPost: ClusterTrendPostRef? = nil,
    samplePosts: [ClusterTrendPostRef] = [],
    feedParams: ClusterTrendFeedParams? = nil
  ) {
    self.trendId = trendId
    self.dedupKey = dedupKey
    self.scope = scope
    self.communityId = communityId
    self.communityLabel = communityLabel
    self.sceneSlug = sceneSlug
    self.sceneTitle = sceneTitle
    self.macroCategory = macroCategory
    self.alsoTrendingInCommunityIds = alsoTrendingInCommunityIds
    self.sourceCommunityIds = sourceCommunityIds
    self.channel = channel
    self.signalKey = signalKey
    self.displayName = displayName
    self.description = description
    self.category = category
    self.label = label
    self.summary = summary
    self.feedUri = feedUri
    self.evidenceFingerprint = evidenceFingerprint
    self.metrics = metrics
    self.anchorPost = anchorPost
    self.samplePosts = samplePosts
    self.feedParams =
      feedParams
      ?? ClusterTrendFeedParams(
        feed: feedUri ?? "\(Self.feedURIPrefix)\(trendId)",
        trendId: trendId,
        communityId: communityId
      )
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.trendId = try container.decode(String.self, forKey: .trendId)
    self.dedupKey = try container.decodeIfPresent(String.self, forKey: .dedupKey) ?? trendId
    self.scope = try container.decodeIfPresent(String.self, forKey: .scope) ?? ClusterTrendScope.unknown.rawValue
    self.communityId = try container.decodeIfPresent(Int.self, forKey: .communityId) ?? 0
    self.communityLabel = try container.decodeIfPresent(String.self, forKey: .communityLabel) ?? ""
    self.sceneSlug = try container.decodeIfPresent(String.self, forKey: .sceneSlug)
    self.sceneTitle = try container.decodeIfPresent(String.self, forKey: .sceneTitle)
    self.macroCategory = try container.decodeIfPresent(String.self, forKey: .macroCategory)
    self.alsoTrendingInCommunityIds =
      try container.decodeIfPresent([Int].self, forKey: .alsoTrendingInCommunityIds) ?? []
    self.sourceCommunityIds = try container.decodeIfPresent([Int].self, forKey: .sourceCommunityIds)
    self.channel = try container.decodeIfPresent(String.self, forKey: .channel) ?? "multi"
    self.signalKey = try container.decodeIfPresent(String.self, forKey: .signalKey) ?? ""
    self.displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
    self.description = try container.decodeIfPresent(String.self, forKey: .description)
    self.category = try container.decodeIfPresent(String.self, forKey: .category)
    self.label = try container.decodeIfPresent(String.self, forKey: .label) ?? self.displayName ?? self.signalKey
    self.summary = try container.decodeIfPresent(String.self, forKey: .summary)
    self.feedUri = try container.decodeIfPresent(String.self, forKey: .feedUri)
    self.evidenceFingerprint = try container.decodeIfPresent(String.self, forKey: .evidenceFingerprint) ?? ""
    self.metrics = try container.decode(ClusterTrendMetrics.self, forKey: .metrics)
    self.anchorPost = try container.decodeIfPresent(ClusterTrendPostRef.self, forKey: .anchorPost)
    self.samplePosts = try container.decodeIfPresent([ClusterTrendPostRef].self, forKey: .samplePosts) ?? []
    self.feedParams =
      try container.decodeIfPresent(ClusterTrendFeedParams.self, forKey: .feedParams)
      ?? ClusterTrendFeedParams(
        feed: self.feedUri ?? "\(Self.feedURIPrefix)\(self.trendId)",
        trendId: self.trendId,
        communityId: self.communityId
      )
  }
}

public struct ClusterTrendRollupApplied: Codable, Hashable, Sendable {
  public let communityId: Int
  public let sceneSlug: String
  public let reason: String
  public let addedCount: Int

  public init(communityId: Int, sceneSlug: String, reason: String, addedCount: Int) {
    self.communityId = communityId
    self.sceneSlug = sceneSlug
    self.reason = reason
    self.addedCount = addedCount
  }
}

public struct ClusterTrendsOutput: Codable, Hashable, Sendable {
  public let sourceVersion: String
  public let windowHours: Int
  public let baselineHours: Int
  public let refreshedAt: String
  public let unauthenticated: Bool?
  public let rollupsApplied: [ClusterTrendRollupApplied]
  public let trends: [ClusterTrendItem]
  public let cursor: String?

  enum CodingKeys: String, CodingKey {
    case sourceVersion
    case windowHours
    case baselineHours
    case refreshedAt
    case unauthenticated
    case rollupsApplied
    case trends
    case cursor
  }

  public init(
    sourceVersion: String,
    windowHours: Int = 6,
    baselineHours: Int = 162,
    refreshedAt: String,
    unauthenticated: Bool? = nil,
    rollupsApplied: [ClusterTrendRollupApplied] = [],
    trends: [ClusterTrendItem],
    cursor: String? = nil
  ) {
    self.sourceVersion = sourceVersion
    self.windowHours = windowHours
    self.baselineHours = baselineHours
    self.refreshedAt = refreshedAt
    self.unauthenticated = unauthenticated
    self.rollupsApplied = rollupsApplied
    self.trends = trends
    self.cursor = cursor
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.sourceVersion = try container.decodeIfPresent(String.self, forKey: .sourceVersion) ?? ""
    self.windowHours = try container.decodeIfPresent(Int.self, forKey: .windowHours) ?? 6
    self.baselineHours = try container.decodeIfPresent(Int.self, forKey: .baselineHours) ?? 162
    self.refreshedAt = try container.decodeIfPresent(String.self, forKey: .refreshedAt) ?? ""
    self.unauthenticated = try container.decodeIfPresent(Bool.self, forKey: .unauthenticated)
    self.rollupsApplied = try container.decodeIfPresent([ClusterTrendRollupApplied].self, forKey: .rollupsApplied) ?? []
    self.trends = try container.decodeIfPresent([ClusterTrendItem].self, forKey: .trends) ?? []
    self.cursor = try container.decodeIfPresent(String.self, forKey: .cursor)
  }
}

public struct ClusterTrendFeedOutput: Codable, Hashable, Sendable {
  public let trendId: String
  public let trend: ClusterTrendItem?
  public let feed: [ClusterTrendPostRef]
  public let cursor: String?
  public let unauthenticated: Bool?

  public init(
    trendId: String,
    trend: ClusterTrendItem? = nil,
    feed: [ClusterTrendPostRef],
    cursor: String? = nil,
    unauthenticated: Bool? = nil
  ) {
    self.trendId = trendId
    self.trend = trend
    self.feed = feed
    self.cursor = cursor
    self.unauthenticated = unauthenticated
  }
}

// MARK: - Discovery Source & Client-Side Filtering / Fallback Policy

public enum TrendingTopicsSource: String, CaseIterable, Hashable, Sendable {
  case communities
  case global

  static var settingLabels: [String: String] {
    [
      Self.communities.rawValue: String(localized: "Communities"),
      Self.global.rawValue: String(localized: "Global")
    ]
  }
}

public enum ClusterTrendFilter {
  /// Deduplicates cluster trends by `trendId` and normalized `dedupKey` (preserving order)
  /// and filters out any trends matching active muted words.
  static func prepare(
    _ trends: [ClusterTrendItem],
    mutedWords: [MutedWord],
    now: Date = Date()
  ) -> [ClusterTrendItem] {
    let activeMutedTexts =
      mutedWords
      .filter { word in
        if let expiresAt = word.expiresAt, expiresAt <= now {
          return false
        }
        return !word.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }
      .map(\.value)

    var seenTrendIDs = Set<String>()
    var seenDedupKeys = Set<String>()
    var output: [ClusterTrendItem] = []
    output.reserveCapacity(trends.count)

    for trend in trends {
      guard seenTrendIDs.insert(trend.trendId).inserted else { continue }
      let normalizedDedup = trend.dedupKey
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
      if !normalizedDedup.isEmpty {
        guard seenDedupKeys.insert(normalizedDedup).inserted else { continue }
      }
      if activeMutedTexts.contains(where: { TrendingTopicPresentation.matchesMutedText($0, clusterTrend: trend) }) {
        continue
      }
      output.append(trend)
    }

    return output
  }

  /// Resolves which trending source to render so Discovery safely falls back to global
  /// Bluesky trends whenever localized cluster trends are unavailable, unauthenticated, or empty.
  public static func effectiveSource(
    requested: TrendingTopicsSource,
    clusterTrends: [ClusterTrendItem],
    isClusterTrendsAvailable: Bool
  ) -> TrendingTopicsSource {
    guard requested == .communities, isClusterTrendsAvailable, !clusterTrends.isEmpty else {
      return .global
    }
    return .communities
  }
}
