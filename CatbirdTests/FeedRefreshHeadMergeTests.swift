#if os(iOS)
import Foundation
import Petrel
import Testing
@testable import Catbird

/// An automatic refresh used to replace every loaded row with the fresh first
/// page, which removed the post the reader was on and lost their place in the
/// feed. The fresh page now goes above the rows that are already loaded, and
/// posts between the two in a chronological feed stay reachable as a gap.
@Suite("Feed refresh head merge")
@MainActor
struct FeedRefreshHeadMergeTests {
  @Test("Rows the reader scrolled to survive a refresh that brings a new head")
  func deepRowsSurviveRefresh() throws {
    let existing = try Self.makePosts(ids: (0..<60).map { "old\($0)" })
    let fresh = try Self.makePosts(ids: (0..<25).map { "new\($0)" } + ["old0", "old1", "old2"])

    let merge = FeedHeadMerge.merge(
      fresh: fresh, freshCursor: "after-fresh", above: existing, gaps: [], tracksGaps: true)

    let expectedIDs: [String] = Self.ids(fresh) + Self.ids(Array(existing.dropFirst(3)))
    #expect(Self.ids(merge.posts) == expectedIDs)
    #expect(merge.gaps.isEmpty, "Overlapping pages leave nothing missing")
  }

  @Test("A row in both pages appears once, at its fresh position")
  func overlappingRowsAreNotDuplicated() throws {
    let existing = try Self.makePosts(ids: ["a", "b", "c"])
    let fresh = try Self.makePosts(ids: ["x", "b"])

    let merge = FeedHeadMerge.merge(
      fresh: fresh, freshCursor: nil, above: existing, gaps: [], tracksGaps: true)

    let expectedIDs: [String] = [fresh[0].id, fresh[1].id, existing[0].id, existing[2].id]
    #expect(Self.ids(merge.posts) == expectedIDs)
  }

  @Test("A fresh page that does not reach the retained rows records the gap between them")
  func disjointPagesRecordGap() throws {
    let existing = try Self.makePosts(ids: ["old0", "old1"])
    let fresh = try Self.makePosts(ids: ["new0", "new1"])

    let merge = FeedHeadMerge.merge(
      fresh: fresh, freshCursor: "after-new1", above: existing, gaps: [], tracksGaps: true)

    let gap = try #require(merge.gaps.first)
    #expect(merge.gaps.count == 1)
    #expect(gap.cursor == "after-new1")
    #expect(gap.afterPostID == fresh[1].id)
    #expect(gap.beforePostID == existing[0].id)
    #expect(gap.insertionIndex(in: merge.posts) == 2)
  }

  @Test("Feeds without a time order record no gap")
  func untrackedFeedsRecordNoGap() throws {
    let existing = try Self.makePosts(ids: ["old0"])
    let fresh = try Self.makePosts(ids: ["new0"])

    let merge = FeedHeadMerge.merge(
      fresh: fresh, freshCursor: "after-new0", above: existing, gaps: [], tracksGaps: false)

    #expect(merge.gaps.isEmpty)
  }

  @Test("Filling stops at the first row that is already loaded")
  func fillClosesAtOverlap() throws {
    let posts = try Self.makePosts(ids: ["new0", "old0", "old1"])
    let page = try Self.makePosts(ids: ["mid0", "mid1", "old0"])
    let gap = FeedHeadGap(cursor: "c1", afterPostID: posts[0].id, beforePostID: posts[1].id)

    let fill = FeedHeadMerge.fill(gap, with: page, pageCursor: "c2", in: posts)

    let expectedIDs: [String] = [posts[0].id, page[0].id, page[1].id, posts[1].id, posts[2].id]
    #expect(Self.ids(fill.posts) == expectedIDs)
    #expect(fill.remainingGap == nil)
  }

  @Test("A page entirely inside the gap continues it after the inserted rows")
  func fillContinuesWhenPageIsMissingRows() throws {
    let posts = try Self.makePosts(ids: ["new0", "old0"])
    let page = try Self.makePosts(ids: ["mid0", "mid1"])
    let gap = FeedHeadGap(cursor: "c1", afterPostID: posts[0].id, beforePostID: posts[1].id)

    let fill = FeedHeadMerge.fill(gap, with: page, pageCursor: "c2", in: posts)

    let remaining = try #require(fill.remainingGap)
    #expect(remaining.cursor == "c2")
    #expect(remaining.afterPostID == page[1].id)
    #expect(remaining.beforePostID == posts[1].id)
    #expect(remaining.insertionIndex(in: fill.posts) == 3)
  }

  @Test("A gap whose rows are no longer adjacent is retired")
  func separatedGapIsRetired() throws {
    let posts = try Self.makePosts(ids: ["new0", "other", "old0"])
    let gap = FeedHeadGap(cursor: "c1", afterPostID: posts[0].id, beforePostID: posts[2].id)

    #expect(gap.insertionIndex(in: posts) == nil)
    #expect(FeedHeadMerge.gap(near: posts[0].id, in: posts, gaps: [gap]) == nil)
  }

  @Test("Reordering interior rows keeps a still-adjacent gap reachable")
  func reorderWithinExistingBuffer() throws {
    var posts = try Self.makePosts(ids: ["head", "near", "above", "below", "tail"])
    let gap = FeedHeadGap(cursor: "more", afterPostID: posts[2].id, beforePostID: posts[3].id)
    #expect(gap.insertionIndex(in: posts) == 3)
    posts[1...3] = [posts[2], posts[3], posts[1]][...]
    #expect(gap.insertionIndex(in: posts) == 2)
    #expect(FeedHeadMerge.gap(near: posts[0].id, in: posts, gaps: [gap]) == gap)
  }

  @Test("A long reading history does not stop automatic refreshes")
  func significanceIgnoresRetainedRowCount() throws {
    let existing = try Self.makePosts(ids: (0..<600).map { "old\($0)" })
    let fresh = try Self.makePosts(ids: (0..<50).map { "new\($0)" })
    let mostlySeen = try Self.makePosts(ids: ["new0"] + (0..<49).map { "old\($0)" })

    #expect(FeedHeadMerge.isSignificant(fresh: fresh, existing: existing))
    #expect(!FeedHeadMerge.isSignificant(fresh: mostlySeen, existing: existing))
  }

  private static func ids(_ posts: [CachedFeedViewPost]) -> [String] {
    posts.map(\.id)
  }

  private static func makePosts(ids: [String]) throws -> [CachedFeedViewPost] {
    try ids.enumerated().map { index, id in
      let timestamp = ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000 - Double(index)))
      let author = AppBskyActorDefs.ProfileViewBasic(
        did: try DID(didString: "did:plc:refreshmergeauthor"),
        handle: try Handle(handleString: "refresh-merge.test"), displayName: "Merge fixture",
        pronouns: nil, avatar: nil, associated: nil, viewer: nil, labels: nil,
        createdAt: nil, verification: nil, status: nil, debug: nil)
      let record = AppBskyFeedPost(text: "post \(id)",
        entities: nil, facets: nil, reply: nil, embed: nil, langs: nil, labels: nil,
        tags: nil, createdAt: timestamp)
      let post = AppBskyFeedDefs.PostView(
        uri: try ATProtocolURI(uriString: "at://did:plc:refreshmergeauthor/app.bsky.feed.post/\(id)"),
        cid: CIDString(CID.fromDAGCBOR(Data("merge-\(id)".utf8))), author: author,
        record: .knownType(record), embed: nil, bookmarkCount: nil,
        replyCount: 0, repostCount: 0, likeCount: 0, quoteCount: nil,
        indexedAt: timestamp, viewer: nil, labels: nil, threadgate: nil, debug: nil)
      let feedPost = AppBskyFeedDefs.FeedViewPost(post: post, reply: nil, reason: nil,
        feedContext: nil, reqId: nil)
      return try #require(CachedFeedViewPost(from: feedPost, feedType: "timeline"))
    }
  }
}
#endif
