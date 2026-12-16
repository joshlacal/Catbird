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
  /// The original lower bound remains fixed even after a newer refresh.
  var since: String?

  /// A gap holds only while its two rows are still adjacent. Any later
  /// replacement or filtering of the list that separates them retires it.
  func insertionIndex(in posts: [CachedFeedViewPost]) -> Int? {
    let indexByID = FeedHeadMerge.indexByID(for: posts)
    return insertionIndex(in: posts, indexByID: indexByID)
  }

  @inline(__always)
  func insertionIndex(in posts: [CachedFeedViewPost], indexByID: [String: Int]) -> Int? {
    guard let beforeIndex = indexByID[beforePostID],
          beforeIndex > 0,
          beforeIndex < posts.count,
          posts[beforeIndex].id == beforePostID,
          posts[beforeIndex - 1].id == afterPostID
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

  static func indexByID(for posts: [CachedFeedViewPost]) -> [String: Int] {
    var indices = Dictionary<String, Int>(minimumCapacity: posts.count)
    for (index, post) in posts.enumerated() where indices[post.id] == nil {
      indices[post.id] = index
    }
    return indices
  }

  /// An automatic refresh is worth publishing when more than a tenth of the
  /// fresh page is new. This measures the page, not the loaded rows, so a long
  /// reading history never stops automatic updates.
  static func isSignificant(fresh: [CachedFeedViewPost], existing: [CachedFeedViewPost]) -> Bool {
    guard !fresh.isEmpty else { return false }
    let threshold = fresh.count / 10
    guard !existing.isEmpty else { return fresh.count > threshold }

    // Index the smaller collection so a 600-post reading history never hashes all 600 IDs for a 50-post fresh page.
    if fresh.count * 2 < existing.count {
      var remainingCounts = Dictionary<String, Int>(minimumCapacity: fresh.count)
      for post in fresh {
        remainingCounts[post.id, default: 0] &+= 1
      }
      var uniqueNewCount = fresh.count
      for post in existing {
        if let matchedCount = remainingCounts.removeValue(forKey: post.id) {
          uniqueNewCount -= matchedCount
          if uniqueNewCount <= threshold {
            return false
          }
          if remainingCounts.isEmpty {
            break
          }
        }
      }
      return uniqueNewCount > threshold
    }

    var existingIDs = Set<String>(minimumCapacity: existing.count)
    for post in existing { existingIDs.insert(post.id) }
    var uniqueNewCount = 0
    for post in fresh where !existingIDs.contains(post.id) {
      uniqueNewCount &+= 1
      if uniqueNewCount > threshold {
        return true
      }
    }
    return false
  }

  static func overlaps(_ fresh: [CachedFeedViewPost], _ existing: [CachedFeedViewPost]) -> Bool {
    guard !fresh.isEmpty, !existing.isEmpty else { return false }
    if fresh.count <= existing.count {
      var freshIDs = Set<String>(minimumCapacity: fresh.count)
      for post in fresh { freshIDs.insert(post.id) }
      for post in existing where freshIDs.contains(post.id) {
        return true
      }
      return false
    } else {
      var existingIDs = Set<String>(minimumCapacity: existing.count)
      for post in existing { existingIDs.insert(post.id) }
      for post in fresh where existingIDs.contains(post.id) {
        return true
      }
      return false
    }
  }

  /// Puts the fresh rows above the retained ones. A row in both lists keeps
  /// its fresh position. `freshCursor` continues after the fresh rows; when
  /// they do not reach the retained rows and `tracksGaps` is set, the result
  /// records the gap between them.
  static func merge(
    fresh: [CachedFeedViewPost], freshCursor: String?, above existing: [CachedFeedViewPost],
    gaps: [FeedHeadGap], tracksGaps: Bool, since: String? = nil
  ) -> (posts: [CachedFeedViewPost], gaps: [FeedHeadGap]) {
    var freshIDs = Set<String>(minimumCapacity: fresh.count)
    for post in fresh { freshIDs.insert(post.id) }

    var merged: [CachedFeedViewPost] = []
    merged.reserveCapacity(fresh.count + existing.count)
    merged.append(contentsOf: fresh)

    var retainedCount = 0
    var firstRetainedID: String?
    for post in existing where !freshIDs.contains(post.id) {
      if retainedCount == 0 { firstRetainedID = post.id }
      merged.append(post)
      retainedCount &+= 1
    }

    var mergedGaps: [FeedHeadGap]
    if gaps.isEmpty {
      mergedGaps = []
    } else {
      let indexByID = Self.indexByID(for: merged)
      mergedGaps = gaps.filter { $0.insertionIndex(in: merged, indexByID: indexByID) != nil }
    }

    if tracksGaps, retainedCount == existing.count, let freshCursor,
       let lastFresh = fresh.last, let firstRetainedID {
      mergedGaps.insert(
        FeedHeadGap(cursor: freshCursor, afterPostID: lastFresh.id, beforePostID: firstRetainedID, since: since),
        at: 0
      )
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
    let indexByID = Self.indexByID(for: posts)
    guard let index = gap.insertionIndex(in: posts, indexByID: indexByID) else { return (posts, nil) }

    var missing: [CachedFeedViewPost] = []
    missing.reserveCapacity(page.count)
    for post in page {
      if indexByID[post.id] != nil {
        continue
      }
      missing.append(post)
    }

    var filled: [CachedFeedViewPost] = []
    filled.reserveCapacity(posts.count + missing.count)
    filled.append(contentsOf: posts[..<index])
    filled.append(contentsOf: missing)
    filled.append(contentsOf: posts[index...])

    guard missing.count == page.count, let pageCursor, pageCursor != gap.cursor,
      pageCursor != gap.since
    else { return (filled, nil) }
    let afterPostID = missing.last?.id ?? gap.afterPostID
    return (
      filled,
      FeedHeadGap(cursor: pageCursor, afterPostID: afterPostID, beforePostID: gap.beforePostID, since: gap.since)
    )
  }

  /// The gap whose position is within `gapFillDistance` rows of `postID`.
  static func gap(
    near postID: String, in posts: [CachedFeedViewPost], gaps: [FeedHeadGap],
    indexByID: [String: Int]? = nil
  ) -> FeedHeadGap? {
    guard !gaps.isEmpty, !posts.isEmpty else { return nil }
    let indexByID = indexByID ?? Self.indexByID(for: posts)
    guard let rowIndex = indexByID[postID] else { return nil }

    for gap in gaps {
      guard let gapIndex = gap.insertionIndex(in: posts, indexByID: indexByID) else { continue }
      if abs(gapIndex - rowIndex) <= gapFillDistance {
        return gap
      }
    }
    return nil
  }
}
