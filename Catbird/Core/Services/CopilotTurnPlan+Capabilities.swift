import Foundation

extension CopilotTurnPlan.ToolKind {
  /// Security capability class for each Ask Catbird tool.
  enum Capability: Equatable, Hashable, Sendable {
    case publicRead
    case privateRead
    case webEgress
    case action
  }

  /// Explicit capability classification covering every `ToolKind`.
  var capability: Capability {
    switch self {
    case .getTimeline, .getNotifications, .getBookmarks, .getMyLikes,
      .getLists, .getMyFilters, .getSocialGraph:
      return .privateRead
    case .fetchWebPage:
      return .webEgress
    case .proposeAction:
      return .action
    case .fetchThread, .searchPosts, .searchProfiles, .searchFeeds,
      .getProfile, .getAuthorPosts, .getSimilarAccounts, .getPosts,
      .getQuotes, .getFeedPosts, .getTrends, .findGroups,
      .getListContents, .getStarterPacks:
      return .publicRead
    }
  }

  var isPrivateRead: Bool { capability == .privateRead }
  var isPublicRead: Bool { capability == .publicRead }
  var isWebEgress: Bool { capability == .webEgress }

  /// Runtime tool name reported to `ToolContext.read(_:...)` and `LanguageModelSession`.
  var toolName: String {
    Self.toolNameByKind[self] ?? rawValue
  }

  private static let toolNameByKind: [Self: String] = [
    .fetchThread: "fetch_thread",
    .searchPosts: "search_posts",
    .searchProfiles: "search_profiles",
    .searchFeeds: "search_feeds",
    .getProfile: "get_profile",
    .getAuthorPosts: "get_author_posts",
    .getSimilarAccounts: "get_similar_accounts",
    .getPosts: "get_posts",
    .getQuotes: "get_quotes",
    .getFeedPosts: "get_feed_posts",
    .getTrends: "get_trending_topics",
    .findGroups: "find_catbird_groups",
    .fetchWebPage: "fetch_web_page",
    .getTimeline: "get_following_timeline",
    .getNotifications: "get_notifications",
    .getBookmarks: "get_bookmarks",
    .getMyLikes: "get_my_likes",
    .getLists: "get_lists",
    .getListContents: "get_list_contents",
    .getStarterPacks: "get_starter_packs",
    .getSocialGraph: "get_social_graph",
    .getMyFilters: "get_my_filters_and_feeds",
    .proposeAction: "propose_action"
  ]

  static let privateReadTools: Set<Self> = Set(allCases.filter(\.isPrivateRead))
  static let publicReadTools: Set<Self> = Set(allCases.filter(\.isPublicRead))
  static let webEgressTools: Set<Self> = Set(allCases.filter(\.isWebEgress))
  static let privateReadToolNames: Set<String> = Set(privateReadTools.map(\.toolName))

  static func isPrivateReadToolName(_ name: String) -> Bool {
    privateReadToolNames.contains(name)
  }
}

extension CopilotContext {
  /// Whether this attached context carries private account state.
  var isPrivateContext: Bool {
    switch self {
    case .bookmarks, .notifications, .smartFilter:
      return true
    case .general, .topic, .post, .thread, .profile, .feed, .search, .list, .starterPack:
      return false
    }
  }
}

extension [CopilotStoredTurn] {
  /// Whether an earlier answer in this conversation read private account data. That answer is
  /// part of every later prompt, so the whole rest of the conversation stays off the web.
  /// `researchSteps` outlives the trimming of old evidence; both are checked.
  var carriesPrivateData: Bool {
    contains { turn in
      turn.researchSteps?.contains { CopilotTurnPlan.ToolKind.isPrivateReadToolName($0.toolName) } == true
        || turn.evidence?.contains { CopilotTurnPlan.ToolKind.isPrivateReadToolName($0.origin) } == true
    }
  }
}

extension CopilotTurnPlan {
  /// Mutually exclusive capability partition for read tools in a single turn.
  ///
  /// A turn may either read private account data (`.privateReads`) or fetch
  /// external web pages (`.publicWeb`), never both.
  enum CapabilityPartition: Equatable, Hashable, Sendable {
    case privateReads
    case publicWeb

    var allowedReadTools: Set<ToolKind> {
      switch self {
      case .privateReads:
        return ToolKind.publicReadTools.union(ToolKind.privateReadTools)
      case .publicWeb:
        return ToolKind.publicReadTools.union(ToolKind.webEgressTools)
      }
    }

    var orderedFallbackReadTools: [ToolKind] {
      let allowed = allowedReadTools
      return ToolKind.allCases.filter { allowed.contains($0) }
    }
  }

  static func resolvePartition(
    skill: Skill,
    personalFocus: ToolKind?,
    context: CopilotContext,
    hasLink: Bool,
    preferred: [ToolKind]
  ) -> CapabilityPartition {
    if context.isPrivateContext || personalFocus != nil || skill == .personalCatchUp {
      return .privateReads
    }
    if !hasLink && preferred.contains(where: \.isPrivateRead) {
      return .privateReads
    }
    return .publicWeb
  }

  static func partitionedReadTools(
    focused: [ToolKind],
    partition: CapabilityPartition,
    route: CopilotModelRoute,
    contextSize: Int?,
    reservedSlots: Int = 0
  ) -> [ToolKind] {
    let allowed = partition.allowedReadTools
    let filtered = focused.filter { allowed.contains($0) }
    let fallback = partition.orderedFallbackReadTools.filter { !filtered.contains($0) }
    if let rawLimit = toolLimit(for: route, contextSize: contextSize) {
      let limit = max(0, rawLimit - reservedSlots)
      if route == .privateCloudCompute {
        return Array((filtered + fallback).prefix(limit))
      }
      return Array(filtered.prefix(limit))
    }
    return filtered + fallback
  }

  /// Returns the same plan with external web egress tools removed.
  func excludingWebEgress() -> CopilotTurnPlan {
    CopilotTurnPlan(
      toolKinds: toolKinds.filter { !$0.isWebEgress },
      threadAnchorURI: threadAnchorURI,
      allowedActions: allowedActions,
      skill: skill,
      targetScope: targetScope,
      pinnedTargetHandle: pinnedTargetHandle,
      findsPost: findsPost
    )
  }
}
