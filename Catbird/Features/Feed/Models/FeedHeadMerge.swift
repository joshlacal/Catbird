import Foundation

// MARK: - Feed Head Gap

/// Posts a background refresh could not connect to the rows already loaded.
///
/// An automatic refresh puts the fresh first page above the rows the reader
/// already has, so their place in the feed survives the refresh. When more
/// than a page arrived in a chronological feed, the fresh rows and the old
/// rows do not meet; this records where the missing posts belong and the
/// cursor that continues after the fresh rows.
struct FeedHeadGap: Equatable, Sendable {
  /// Continues the feed after `afterPostID`.
  let cursor: String
  /// The last fresh row above the missing posts.
  let afterPostID: String
  /// The first retained row below the missing posts.
  let beforePostID: String

  /// A gap holds only while its two rows are still adjacent. Any later
  /// replacement or filtering of the list that separates them retires it.
  func insertionIndex(in posts: [CachedFeedViewPost]) -> Int? {
    guard let beforeIndex = posts.firstIndex(where: { $0.id == beforePostID }),
      beforeIndex > 0, posts[beforeIndex - 1].id == afterPostID
    else { return nil }
    return beforeIndex
  }
}

// MARK: - Feed Head Merge

enum FeedHeadMerge {
  /// Pages a refresh fetches past the fresh head to reach the retained rows
  /// before it leaves the rest as a gap to fill when the reader nears it.
  static let maxConnectingPages = 4

  /// Rows within this distance of a gap start filling it.
  static let gapFillDistance = 8

  /// An automatic refresh is worth publishing when more than a tenth of the
  /// fresh page is new. This measures the page, not the loaded rows, so a long
  /// reading history never stops automatic updates.
  static func isSignificant(fresh: [CachedFeedViewPost], existing: [CachedFeedViewPost]) -> Bool {
    let existingIDs = Set(existing.map(\.id))
    let uniqueNewCount = fresh.reduce(into: 0) { count, post in
      if !existingIDs.contains(post.id) { count += 1 }
    }
    return uniqueNewCount > fresh.count / 10
  }

  static func overlaps(_ fresh: [CachedFeedViewPost], _ existing: [CachedFeedViewPost]) -> Bool {
    let existingIDs = Set(existing.map(\.id))
    return fresh.contains { existingIDs.contains($0.id) }
  }

  /// Puts the fresh rows above the retained ones. A row in both lists keeps
  /// its fresh position. `freshCursor` continues after the fresh rows; when
  /// they do not reach the retained rows and `tracksGaps` is set, the result
  /// records the gap between them.
  static func merge(
    fresh: [CachedFeedViewPost], freshCursor: String?, above existing: [CachedFeedViewPost],
    gaps: [FeedHeadGap], tracksGaps: Bool
  ) -> (posts: [CachedFeedViewPost], gaps: [FeedHeadGap]) {
    let freshIDs = Set(fresh.map(\.id))
    let retained = existing.filter { !freshIDs.contains($0.id) }
    let merged = fresh + retained
    var mergedGaps = gaps.filter { $0.insertionIndex(in: merged) != nil }
    if tracksGaps, retained.count == existing.count, let freshCursor,
      let lastFresh = fresh.last, let firstRetained = retained.first {
      mergedGaps.insert(
        FeedHeadGap(cursor: freshCursor, afterPostID: lastFresh.id, beforePostID: firstRetained.id),
        at: 0)
    }
    return (merged, mergedGaps)
  }

  /// Inserts a page fetched for `gap` where the missing posts belong. The gap
  /// closes once the page reaches a row already loaded or the feed ends;
  /// otherwise it continues after the last inserted row.
  static func fill(
    _ gap: FeedHeadGap, with page: [CachedFeedViewPost], pageCursor: String?,
    in posts: [CachedFeedViewPost]
  ) -> (posts: [CachedFeedViewPost], remainingGap: FeedHeadGap?) {
    guard let index = gap.insertionIndex(in: posts) else { return (posts, nil) }
    let loadedIDs = Set(posts.map(\.id))
    let missing = page.filter { !loadedIDs.contains($0.id) }
    var filled = posts
    filled.insert(contentsOf: missing, at: index)
    guard missing.count == page.count, let pageCursor else { return (filled, nil) }
    let afterPostID = missing.last?.id ?? gap.afterPostID
    return (filled, FeedHeadGap(cursor: pageCursor, afterPostID: afterPostID, beforePostID: gap.beforePostID))
  }

  /// The gap whose position is within `gapFillDistance` rows of `postID`.
  static func gap(
    near postID: String, in posts: [CachedFeedViewPost], gaps: [FeedHeadGap]
  ) -> FeedHeadGap? {
    guard !gaps.isEmpty, let rowIndex = posts.firstIndex(where: { $0.id == postID }) else { return nil }
    return gaps.first { gap in
      guard let index = gap.insertionIndex(in: posts) else { return false }
      return abs(index - rowIndex) <= gapFillDistance
    }
  }
}
