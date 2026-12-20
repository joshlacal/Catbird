import Foundation
import Petrel
import Testing
@testable import Catbird

struct AskCatbirdEvidenceSelectorTests {
  typealias Selector = AskCatbirdEvidenceSelector

  // MARK: Literal

  @Test func literalModeIsInputOrderPrefixWithNothingOmitted() throws {
    let posts = try (0..<8).map { try post("p\($0)", likes: $0 == 3 ? 500 : 0, reply: $0 % 2 == 0) }
    let selection = Selector.select(posts, mode: .literal, limit: 5)
    #expect(selection.posts.map(id) == (0..<5).map { "p\($0)" })
    #expect(selection.omittedCount == 0)
    #expect(selection.omittedReplies == 0)
    #expect(selection.omitted == nil)
  }

  // MARK: Discussion

  @Test func discussionDropsZeroEngagementRepliesButKeepsZeroEngagementOriginals() throws {
    let posts = try [
      post("reply0", reply: true),
      post("original0"),
      post("reply1", likes: 1, reply: true)
    ]
    let ids = Selector.select(posts, mode: .discussion, limit: 10).posts.map(id)
    #expect(!ids.contains("reply0"))
    #expect(ids.contains("original0"))
  }

  @Test func discussionRanksSourcesThenWidelySharedThenEngagement() throws {
    let posts = try [
      post("popular", likes: 40),
      post("linked", likes: 2, embed: external()),
      post("quoting", likes: 1, embed: quote()),
      post("viral", likes: 400, reposts: 50),
      post("plain", likes: 10)
    ]
    let ids = Selector.select(posts, mode: .discussion, limit: 10).posts.map(id)
    // Tier 0 (link card, quote) by engagement, then tier 1 by engagement; tier 2 not needed.
    #expect(ids == ["linked", "quoting", "viral", "popular"])
  }

  @Test func linkCardBesideMediaCountsAsASource() throws {
    let media = AppBskyEmbedRecordWithMedia.View(
      record: try quote().recordView,
      media: .appBskyEmbedExternalView(try externalView())
    )
    let withMedia = try post("mixed", embed: .appBskyEmbedRecordWithMediaView(media))
    #expect(AskCatbirdToolPostFormatter.hasLinkCard(withMedia))
    #expect(AskCatbirdToolPostFormatter.quotesRecord(withMedia))
    #expect(!AskCatbirdToolPostFormatter.hasLinkCard(try post("bare", likes: 99)))
  }

  @Test func widelySharedBoundaryIsExactlyTwentyFiveLikes() throws {
    let posts = try [post("at25", likes: 25), post("at24", likes: 24)]
    let ids = Selector.select(posts, mode: .discussion, limit: 10).posts.map(id)
    // 24 likes only reappears through the top-up, which is also capped by the minimum of 3.
    #expect(ids == ["at25", "at24"])
    let many = try (0..<4).map { try post("w\($0)", likes: 25 + $0) } + [post("low", likes: 24)]
    #expect(!Selector.select(many, mode: .discussion, limit: 10).posts.map(id).contains("low"))
  }

  @Test func discussionKeepsAtMostSixAndReportsTheRest() throws {
    let posts = try (0..<10).map { try post("p\($0)", likes: 100 - $0) } + [post("r", reply: true)]
    let selection = Selector.select(posts, mode: .discussion, limit: 10)
    #expect(selection.posts.count == Selector.Limits.discussionCap)
    #expect(selection.posts.map(id) == (0..<6).map { "p\($0)" })
    #expect(selection.omittedCount == 5)
    #expect(selection.omittedReplies == 1)
    #expect(selection.omitted?.count == 5)
  }

  @Test func capNeverExceedsTheRequestedLimit() throws {
    let posts = try (0..<10).map { try post("p\($0)", likes: 100 - $0) }
    #expect(Selector.select(posts, mode: .discussion, limit: 2).posts.count == 2)
  }

  @Test func topUpFillsToThreeFromNonRepliesOnly() throws {
    let posts = try [
      post("viral", likes: 90),
      post("replyA", likes: 20, reply: true),
      post("replyB", likes: 19, reply: true),
      post("originalA", likes: 5),
      post("originalB", likes: 4)
    ]
    let selection = Selector.select(posts, mode: .discussion, limit: 10)
    #expect(selection.posts.map(id) == ["viral", "originalA", "originalB"])
    #expect(selection.omittedCount == 2)
    #expect(selection.omittedReplies == 2)
  }

  @Test func topUpNeverAddsRepliesEvenWhenThatLeavesFewerThanThree() throws {
    let posts = try [post("replyA", likes: 20, reply: true), post("replyB", likes: 9, reply: true)]
    let selection = Selector.select(posts, mode: .discussion, limit: 10)
    #expect(selection.posts.isEmpty)
    #expect(selection.omittedCount == 2)
    #expect(selection.omittedReplies == 2)
  }

  @Test func preservingOrderKeepsRecencyAndLowEngagementOriginalsButStillDropsDeadReplies() throws {
    let posts = try [
      post("new", likes: 0),
      post("deadReply", reply: true),
      post("viral", likes: 900),
      post("older", likes: 1),
      post("repliedTo", likes: 2, reply: true)
    ]
    let selection = Selector.select(posts, mode: .discussion, limit: 10, preservingOrder: true)
    #expect(selection.posts.map(id) == ["new", "viral", "older", "repliedTo"])
    #expect(selection.omittedCount == 1)
    #expect(selection.omittedReplies == 1)
    let capped = Selector.select(
      try (0..<9).map { try post("p\($0)") }, mode: .discussion, limit: 10, preservingOrder: true
    )
    #expect(capped.posts.map(id) == (0..<6).map { "p\($0)" })
  }

  @Test func tiesKeepInputOrder() throws {
    let posts = try ["a", "b", "c", "d"].map { try post($0, likes: 30) }
    #expect(Selector.select(posts, mode: .discussion, limit: 10).posts.map(id) == ["a", "b", "c", "d"])
  }

  @Test func countsAddUpToTheInput() throws {
    let posts = try (0..<9).map { try post("p\($0)", likes: $0 * 10, reply: $0 % 3 == 0) }
    let selection = Selector.select(posts, mode: .discussion, limit: 10)
    #expect(selection.posts.count + selection.omittedCount == posts.count)
  }

  @Test func feedItemsKeyOffThePostAndItsReplyState() throws {
    let items = try [
      AppBskyFeedDefs.FeedViewPost(post: post("reply", reply: true)),
      AppBskyFeedDefs.FeedViewPost(post: post("viral", likes: 80)),
      AppBskyFeedDefs.FeedViewPost(post: post("linked", embed: external()))
    ]
    let selection = Selector.select(items, mode: .discussion, limit: 10)
    #expect(selection.posts.map { id($0.post) } == ["linked", "viral"])
    #expect(selection.omittedReplies == 1)
    let literal = Selector.select(items, mode: .literal, limit: 2)
    #expect(literal.posts.map { id($0.post) } == ["reply", "viral"])
  }

  // MARK: Search filter and formatter regressions

  @Test func searchFilterStillTruncatesToItsLimitInLiteralUse() throws {
    let posts = try (0..<6).map { try post("p\($0)", likes: $0) }
    let filtered = AskCatbirdSearchPostFilter.filterVisibleSearchPosts(posts, limit: 3)
    #expect(filtered.posts.map(id) == ["p0", "p1", "p2"])
    #expect(filtered.filteredCount == 0)
    let widened = AskCatbirdSearchPostFilter.filterVisibleSearchPosts(posts, limit: 20)
    #expect(widened.posts.count == 6)
  }

  @Test func listOmitsTheOmittedKeyUnlessPostsWereLeftOut() throws {
    let view = try post("only", likes: 3)
    let plain = AskCatbirdToolPostFormatter.list([view])
    #expect(!plain.contains("omitted"))
    let narrowed = AskCatbirdToolPostFormatter.list(
      [view], omitted: .init(count: 4, replies: 3)
    )
    #expect(narrowed.contains(#""omitted":{"count":4"#))
    #expect(narrowed.contains("4 lower-engagement posts were left out"))
    #expect(narrowed.contains(#""replies":3"#))
  }

  // MARK: Fixtures

  private func id(_ view: AppBskyFeedDefs.PostView) -> String {
    view.uri.uriString().split(separator: "/").last.map(String.init) ?? ""
  }

  private var timestamp: ATProtocolDate { ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000)) }

  private func cid() throws -> CID {
    try CID.parse("bafyreie5cvw4ly5exbmswkevvohgmc4uh5u5axhmxj3apcgu5wmlmj7x7i")
  }

  private func author() throws -> AppBskyActorDefs.ProfileViewBasic {
    try .init(did: DID(didString: "did:plc:example"), handle: Handle(handleString: "alice.bsky.social"), displayName: "Alice")
  }

  private func post(
    _ name: String,
    likes: Int = 0,
    reposts: Int = 0,
    reply: Bool = false,
    embed: AppBskyFeedDefs.PostViewEmbedUnion? = nil
  ) throws -> AppBskyFeedDefs.PostView {
    let replyRef: AppBskyFeedPost.ReplyRef? = reply
      ? try .init(
        root: .init(uri: ATProtocolURI(uriString: "at://did:plc:example/app.bsky.feed.post/root"), cid: CIDString(cid())),
        parent: .init(uri: ATProtocolURI(uriString: "at://did:plc:example/app.bsky.feed.post/parent"), cid: CIDString(cid()))
      )
      : nil
    return try .init(
      uri: ATProtocolURI(uriString: "at://did:plc:example/app.bsky.feed.post/\(name)"),
      cid: CIDString(cid()),
      author: author(),
      record: .record(AppBskyFeedPost(text: "Post \(name)", reply: replyRef, createdAt: timestamp)),
      embed: embed,
      repostCount: reposts == 0 ? nil : reposts,
      likeCount: likes == 0 ? nil : likes,
      indexedAt: timestamp
    )
  }

  private func externalView() throws -> AppBskyEmbedExternal.View {
    .init(external: .init(
      uri: URI(uriString: "https://example.test/story"), title: "Story", description: "Reporting"
    ))
  }

  private func external() throws -> AppBskyFeedDefs.PostViewEmbedUnion {
    .appBskyEmbedExternalView(try externalView())
  }

  private struct QuoteFixture {
    let recordView: AppBskyEmbedRecord.View
    var embed: AppBskyFeedDefs.PostViewEmbedUnion { .appBskyEmbedRecordView(recordView) }
  }

  private func quote() throws -> QuoteFixture {
    QuoteFixture(recordView: try .init(record: .appBskyEmbedRecordViewRecord(.init(
      uri: ATProtocolURI(uriString: "at://did:plc:example/app.bsky.feed.post/quoted"),
      cid: CIDString(cid()), author: author(),
      value: .record(AppBskyFeedPost(text: "Quoted", createdAt: timestamp)),
      indexedAt: timestamp
    ))))
  }

  private func post(
    _ name: String, likes: Int = 0, embed: QuoteFixture
  ) throws -> AppBskyFeedDefs.PostView {
    try post(name, likes: likes, embed: embed.embed)
  }
}
