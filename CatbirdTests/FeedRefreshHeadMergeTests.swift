#if os(iOS)
import Foundation
import Petrel
import Testing
@testable import Catbird

/// An automatic refresh used to replace every loaded row with the fresh first
/// page, which removed the post the reader was on and lost their place in the
/// feed. The fresh page now goes above the rows that are already loaded.
@Suite("Feed refresh head merge")
@MainActor
struct FeedRefreshHeadMergeTests {
  @Test("Rows the reader scrolled to survive a refresh that brings a new head")
  func deepRowsSurviveRefresh() throws {
    let existing = try Self.makePosts(ids: (0..<60).map { "old\($0)" })
    let fresh = try Self.makePosts(ids: (0..<25).map { "new\($0)" } + ["old0", "old1", "old2"])

    let merged = FeedModel.mergingRefreshedHead(fresh, above: existing)

    let mergedIDs: [String] = merged.map(\.id)
    let expectedIDs: [String] = fresh.map(\.id) + existing.dropFirst(3).map(\.id)
    let deepRowID: String = existing[45].id
    #expect(mergedIDs == expectedIDs)
    #expect(mergedIDs.contains(deepRowID))
  }

  @Test("A row in both pages appears once, at its fresh position")
  func overlappingRowsAreNotDuplicated() throws {
    let existing = try Self.makePosts(ids: ["a", "b", "c"])
    let fresh = try Self.makePosts(ids: ["x", "b"])

    let merged = FeedModel.mergingRefreshedHead(fresh, above: existing)

    let mergedIDs: [String] = merged.map(\.id)
    let expectedIDs: [String] = [fresh[0].id, fresh[1].id, existing[0].id, existing[2].id]
    #expect(mergedIDs == expectedIDs)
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
