import Foundation

/// Narrows the evidence a turn already gathered, for the one retry that follows a
/// Private Cloud Compute safety block.
///
/// The cloud model's output filter trips on prose that restates abuse from
/// low-engagement replies. The retry therefore keeps what the filter has not
/// objected to: trend descriptions, non-post evidence, and posts that
/// `AskCatbirdEvidenceSelector` would keep in a discussion read. It works on the
/// evidence as recorded, before any carryover clipping, and fails closed: a post
/// list that cannot be decoded is dropped whole, never passed through.
enum AskCatbirdEvidenceNarrowing {
  /// Discussion reads: tools whose result is a post list in `AskCatbirdToolPostFormatter.List`
  /// shape and that rank through `AskCatbirdEvidenceSelector` in a discussion turn.
  /// Explicit lookups (`get_posts`, `get_author_posts`) are deliberately absent: the person
  /// named those posts, so they are carried over exactly as recorded.
  static let postListOrigins: Set<String> = [
    "search_posts", "get_feed_posts", "get_quotes"
  ]

  /// Tools a narrowed retry may call. Everything here either returns no post lists or
  /// narrows its post lists through `AskCatbirdEvidenceSelector`; tools that return raw
  /// posts (threads, timelines, author feeds, lookups, notifications, saved items) are
  /// withheld so the model cannot fetch the replies that were just left out.
  static let retryToolKinds: Set<CopilotTurnPlan.ToolKind> = [
    .searchPosts, .getQuotes, .getFeedPosts, .getTrends, .searchFeeds, .searchProfiles,
    .getProfile, .getSimilarAccounts, .findGroups, .fetchWebPage, .proposeAction
  ]
  static let trendOrigin = "get_trending_topics"

  /// Added to the prompt of the narrowed retry so the model does not go looking for
  /// the reactions that were left out.
  static let retryPromptNote = """
  Note: the evidence supplied is limited to widely shared posts and posts with links; other \
  replies were left out. Summarize in your own neutral words, never repeat insults or \
  accusations about named people, and say plainly when reactions were not available.
  """

  struct Result: Sendable {
    let evidence: [CopilotEvidence]
    let sources: [CopilotSource]
    let entities: [CopilotEntity]
    /// The first attempt read at least one post list, so there was something to narrow.
    let hadPostEvidence: Bool
    /// Posts that survived narrowing.
    let keptPostCount: Int
    let droppedPostCount: Int
    let hasTrendDescription: Bool
    /// Preserves private-data taint from the failed attempt across the narrowed retry.
    let wasTaintedByPrivateData: Bool

    /// A retry is worth its cost only when something the filter may accept is left.
    var canRetry: Bool { hadPostEvidence && (keptPostCount > 0 || hasTrendDescription) }
  }

  private struct DecodedList: Decodable {
    let posts: [AskCatbirdToolPostFormatter.Post]
    let coverage: String?
  }

  static func narrow(
    evidence: [CopilotEvidence],
    sources: [CopilotSource],
    entities: [CopilotEntity],
    wasTaintedByPrivateData: Bool = false,
    expand: (String) -> String = { $0 }
  ) -> Result {
    var narrowed: [CopilotEvidence] = []
    var keptURIs = Set<String>()
    var droppedURIs = Set<String>()
    var droppedCount = 0
    var hadPostEvidence = false
    var hasTrendDescription = false

    for item in evidence {
      let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { continue }
      guard postListOrigins.contains(item.origin) else {
        if item.origin == trendOrigin { hasTrendDescription = true }
        narrowed.append(item)
        continue
      }
      hadPostEvidence = true
      guard let list = decode(expand(trimmed)) else { continue }
      let kept = keep(list.posts)
      let keptIDs = Set(kept.map(\.id))
      for post in list.posts {
        if keptIDs.contains(post.id) { keptURIs.insert(post.id) } else { droppedURIs.insert(post.id) }
      }
      droppedCount += list.posts.count - kept.count
      guard !kept.isEmpty else { continue }
      let omitted = list.posts.count > kept.count
        ? AskCatbirdToolPostFormatter.Omitted(
          count: list.posts.count - kept.count,
          replies: list.posts.filter { $0.isReply == true && !keptIDs.contains($0.id) }.count
        )
        : nil
      let body = CopilotPrompt.sourceJSON(AskCatbirdToolPostFormatter.List(
        posts: kept.map(sanitized),
        coverage: list.coverage ?? AskCatbirdToolPostFormatter.coverage,
        omitted: omitted
      ))
      narrowed.append(CopilotEvidence(
        origin: item.origin, text: body, sources: item.sources, wasTruncated: item.wasTruncated
      ))
    }

    let withheld = droppedURIs.subtracting(keptURIs)
    let tainted =
      wasTaintedByPrivateData
      || evidence.contains { CopilotTurnPlan.ToolKind.isPrivateReadToolName($0.origin) }
    return Result(
      evidence: narrowed.map { item in
        CopilotEvidence(
          origin: item.origin, text: item.text,
          sources: item.sources.filter { !isWithheld($0.uri, withheld) },
          wasTruncated: item.wasTruncated
        )
      },
      sources: sources.filter { !isWithheld($0.uri, withheld) },
      entities: entities.filter { !($0.kind == .post && withheld.contains($0.id)) },
      hadPostEvidence: hadPostEvidence,
      keptPostCount: keptURIs.count,
      droppedPostCount: droppedCount,
      hasTrendDescription: hasTrendDescription,
      wasTaintedByPrivateData: tainted
    )
  }

  private static func isWithheld(_ uri: String?, _ withheld: Set<String>) -> Bool {
    uri.map(withheld.contains) ?? false
  }

  /// Result text is one JSON line, optionally after a plain header line.
  private static func decode(_ text: String) -> DecodedList? {
    guard let line = text.split(separator: "\n", omittingEmptySubsequences: true).last,
          let data = String(line).data(using: .utf8) else { return nil }
    return try? JSONDecoder().decode(DecodedList.self, from: data)
  }

  /// Posts a discussion read would keep, best first.
  private static func keep(_ posts: [AskCatbirdToolPostFormatter.Post]) -> [AskCatbirdToolPostFormatter.Post] {
    let signals = posts.map { post in
      AskCatbirdEvidenceSelector.Signals(
        engagement: (post.likes ?? 0) + (post.reposts ?? 0) + (post.quotes ?? 0),
        likes: post.likes ?? 0,
        hasSource: !(post.links ?? []).isEmpty || !(post.quotedPosts ?? []).isEmpty,
        isReply: post.isReply == true
      )
    }
    return AskCatbirdEvidenceSelector
      .discussionIndexes(signals, limit: AskCatbirdEvidenceSelector.Limits.discussionCap)
      .map { posts[$0] }
  }

  /// Masks severe language in text that was recorded before it was masked.
  private static func sanitized(_ post: AskCatbirdToolPostFormatter.Post) -> AskCatbirdToolPostFormatter.Post {
    var post = post
    post.text = post.text.map { AskCatbirdSearchPostFilter.sanitizeForModelSafety($0) }
    post.quotedPosts = post.quotedPosts?.map { quoted in
      var quoted = quoted
      quoted.text = quoted.text.map { AskCatbirdSearchPostFilter.sanitizeForModelSafety($0) }
      return quoted
    }
    return post
  }
}

extension CopilotTurnPlan {
  /// The same plan offering only the listed tools.
  func restrictingTools(to allowed: Set<ToolKind>) -> CopilotTurnPlan {
    CopilotTurnPlan(
      toolKinds: toolKinds.filter(allowed.contains),
      threadAnchorURI: threadAnchorURI,
      allowedActions: allowedActions,
      skill: skill,
      targetScope: targetScope,
      pinnedTargetHandle: pinnedTargetHandle,
      findsPost: findsPost
    )
  }
}
