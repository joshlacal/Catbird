import Foundation
import Petrel

/// Chooses which fetched posts reach the model.
///
/// Reads about a topic, trend or set of viewpoints return many replies whose only
/// content is abuse. Those replies do not help an answer and they trip the
/// cloud model's output safety filter. In `discussion` mode the selector keeps
/// primary sources (posts with a link card or a quoted record) and widely shared
/// posts, drops zero-engagement replies, and caps the result. `literal` mode is
/// today's behavior and is used for find-a-post requests, which must still see
/// low-engagement posts.
enum AskCatbirdEvidenceSelector {
  enum Mode: Equatable, Sendable {
    /// Input order, cut to the requested limit.
    case literal
    /// Ranked, capped and stripped of zero-engagement replies.
    case discussion
  }

  enum Limits {
    /// Likes at which a post without a source counts as widely shared.
    static let minLikes = 25
    /// Most posts a discussion read returns.
    static let discussionCap = 6
    /// Fewest posts a discussion read tries to return before giving up on engagement.
    static let minimumKept = 3
  }

  struct Selection<Item> {
    let posts: [Item]
    /// Posts that were fetched but not returned (zero in `literal` mode).
    let omittedCount: Int
    /// How many of the omitted posts were replies.
    let omittedReplies: Int

    var omitted: AskCatbirdToolPostFormatter.Omitted? {
      omittedCount > 0
        ? AskCatbirdToolPostFormatter.Omitted(count: omittedCount, replies: omittedReplies)
        : nil
    }
  }

  /// The one place the mode for a turn is decided: topic and viewpoint reads rank,
  /// unless the person is looking for a particular post.
  static func mode(for plan: CopilotTurnPlan, context: CopilotContext) -> Mode {
    guard !plan.findsPost else { return .literal }
    if plan.skill == .catchUp || plan.skill == .compareViewpoints { return .discussion }
    if case .topic = context { return .discussion }
    return .literal
  }

  static func select(
    _ posts: [AppBskyFeedDefs.PostView],
    mode: Mode,
    limit: Int,
    preservingOrder: Bool = false
  ) -> Selection<AppBskyFeedDefs.PostView> {
    select(
      posts, mode: mode, limit: limit, preservingOrder: preservingOrder,
      post: { $0 }, isReply: AskCatbirdToolPostFormatter.isReply
    )
  }

  /// Feed items key off the post; an item with reply context counts as a reply.
  static func select(
    _ items: [AppBskyFeedDefs.FeedViewPost],
    mode: Mode,
    limit: Int
  ) -> Selection<AppBskyFeedDefs.FeedViewPost> {
    select(
      items, mode: mode, limit: limit, preservingOrder: false, post: \.post,
      isReply: { $0.reply != nil || AskCatbirdToolPostFormatter.isReply($0.post) }
    )
  }

  /// What ranking needs to know about one post, whatever shape the post arrives in.
  struct Signals: Equatable, Sendable {
    let engagement: Int
    let likes: Int
    /// A link card or a quoted record: the post points at a primary source.
    let hasSource: Bool
    let isReply: Bool
  }

  /// Indexes of the posts a discussion read keeps, best first. Shared by live reads
  /// and by narrowing evidence that was already recorded, so both apply one rule.
  /// With `preservingOrder` the posts are not ranked: zero-engagement replies are
  /// dropped and the first `limit` of the rest are kept in the order given.
  static func discussionIndexes(_ signals: [Signals], limit: Int, preservingOrder: Bool = false) -> [Int] {
    if preservingOrder {
      let cap = min(max(0, limit), Limits.discussionCap)
      return signals.indices
        .filter { !(signals[$0].isReply && signals[$0].engagement == 0) }
        .prefix(cap).map { $0 }
    }
    struct Candidate {
      let index: Int
      let tier: Int
      let engagement: Int
      let isReply: Bool
    }
    var candidates: [Candidate] = []
    for (index, signal) in signals.enumerated() {
      if signal.isReply && signal.engagement == 0 { continue }
      let tier = signal.hasSource ? 0 : (signal.likes >= Limits.minLikes ? 1 : 2)
      candidates.append(Candidate(
        index: index, tier: tier, engagement: signal.engagement, isReply: signal.isReply
      ))
    }
    candidates.sort {
      ($0.tier, -$0.engagement, $0.index) < ($1.tier, -$1.engagement, $1.index)
    }

    let cap = min(max(0, limit), Limits.discussionCap)
    var kept = candidates.filter { $0.tier <= 1 }.prefix(cap).map { $0 }
    let floor = min(Limits.minimumKept, cap)
    if kept.count < floor {
      let topUp = candidates.filter { $0.tier == 2 && !$0.isReply }.prefix(floor - kept.count)
      kept.append(contentsOf: topUp)
    }
    return kept.map(\.index)
  }

  private static func select<Item>(
    _ items: [Item],
    mode: Mode,
    limit: Int,
    preservingOrder: Bool,
    post: (Item) -> AppBskyFeedDefs.PostView,
    isReply: (Item) -> Bool
  ) -> Selection<Item> {
    let limit = max(0, limit)
    guard mode == .discussion else {
      return Selection(posts: Array(items.prefix(limit)), omittedCount: 0, omittedReplies: 0)
    }

    let signals = items.map { item -> Signals in
      let view = post(item)
      return Signals(
        engagement: AskCatbirdToolPostFormatter.engagement(view),
        likes: view.likeCount ?? 0,
        hasSource: AskCatbirdToolPostFormatter.hasLinkCard(view)
          || AskCatbirdToolPostFormatter.quotesRecord(view),
        isReply: isReply(item)
      )
    }
    let ranked = discussionIndexes(signals, limit: limit, preservingOrder: preservingOrder)
    let keptIndexes = Set(ranked)
    let omittedReplies = items.indices.filter { !keptIndexes.contains($0) && signals[$0].isReply }.count
    return Selection(
      posts: ranked.map { items[$0] },
      omittedCount: items.count - keptIndexes.count,
      omittedReplies: omittedReplies
    )
  }
}
