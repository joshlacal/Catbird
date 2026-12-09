import Foundation
import Petrel
import SwiftData
import Testing
@testable import Catbird

@Suite("Feed slice serialization optimization")
struct FeedSliceSerializationTests {
  private func makeFeedViewPost(
    rkey: String,
    text: String = "Post body",
    reason: AppBskyFeedDefs.FeedViewPostReasonUnion? = nil
  ) throws -> AppBskyFeedDefs.FeedViewPost {
    let record = AppBskyFeedPost(
      text: text,
      entities: nil,
      facets: nil,
      reply: nil,
      embed: nil,
      langs: nil,
      labels: nil,
      tags: nil,
      createdAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000))
    )
    let author = AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: "did:plc:slicefixture"),
      handle: try Handle(handleString: "author.test"),
      displayName: "Fixture Author",
      pronouns: nil,
      avatar: nil,
      associated: nil,
      viewer: nil,
      labels: nil,
      createdAt: nil,
      verification: nil,
      status: nil,
      debug: nil
    )
    let post = AppBskyFeedDefs.PostView(
      uri: try ATProtocolURI(uriString: "at://did:plc:slicefixture/app.bsky.feed.post/\(rkey)"),
      cid: CIDString(CID.fromDAGCBOR(Data("cid-\(rkey)".utf8))),
      author: author,
      record: .record(record),
      embed: nil,
      bookmarkCount: nil,
      replyCount: 0,
      repostCount: 0,
      likeCount: 1,
      quoteCount: nil,
      indexedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000)),
      viewer: nil,
      labels: nil,
      threadgate: nil,
      debug: nil
    )
    return AppBskyFeedDefs.FeedViewPost(
      post: post,
      reply: nil,
      reason: reason,
      feedContext: nil,
      reqId: nil
    )
  }

  private func makeSliceItem(_ entry: AppBskyFeedDefs.FeedViewPost) throws -> FeedSliceItem {
    let record = try #require(entry.post.record.decoded(AppBskyFeedPost.self))
    return FeedSliceItem(post: entry.post, record: record)
  }

  private func makeInMemoryContainer() throws -> ModelContainer {
    let schema = Schema(CatbirdSwiftDataStore.modelTypes)
    let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
    return try ModelContainer(for: schema, configurations: [config])
  }

  @Test("Single-item standalone post and repost omit serializedSliceItems")
  @MainActor
  func singleItemSlicesOmitSerializedSliceItems() async throws {
    let standalone = try makeFeedViewPost(rkey: "single-post")
    let standaloneItem = try makeSliceItem(standalone)
    let standaloneSlice = FeedSlice(
      items: [standaloneItem],
      rootUri: standaloneItem.id,
      feedPostUri: standaloneItem.id
    )

    let reposter = AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: "did:plc:reposter"),
      handle: try Handle(handleString: "reposter.test"),
      displayName: "Reposter",
      pronouns: nil,
      avatar: nil,
      associated: nil,
      viewer: nil,
      labels: nil,
      createdAt: nil,
      verification: nil,
      status: nil,
      debug: nil
    )
    let repostReason = AppBskyFeedDefs.FeedViewPostReasonUnion.appBskyFeedDefsReasonRepost(
      AppBskyFeedDefs.ReasonRepost(
        by: reposter,
        uri: nil,
        cid: nil,
        indexedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_100))
      )
    )
    let repost = try makeFeedViewPost(rkey: "repost-item", reason: repostReason)
    let repostItem = try makeSliceItem(repost)
    let repostSlice = FeedSlice(
      items: [repostItem],
      rootUri: repostItem.id,
      feedPostUri: repostItem.id,
      reason: repostReason
    )

    let prepared = try await PreparedFeedSlice.prepare([standaloneSlice, repostSlice])
    #expect(prepared.count == 2)
    for preparedSlice in prepared {
      #expect(preparedSlice.serializedSliceItems == nil)
      let cached = CachedFeedViewPost(prepared: preparedSlice, feedType: "timeline")
      #expect(cached.serializedSliceItems == nil)
      #expect(cached.threadDisplayMode == "standard")
      #expect(cached.threadPostCount == 1)
      #expect(cached.isThreadSlice == false)
      #expect(cached.sliceItems == nil)
    }
  }

  @Test("Multi-post expanded and collapsed slices retain serializedSliceItems across persistence")
  @MainActor
  func multiPostSlicesRetainSerializedSliceItemsAcrossPersistence() async throws {
    let posts = try ["p1", "p2", "p3"].map { try makeFeedViewPost(rkey: $0) }
    let items = try posts.map(makeSliceItem)

    let expandedSlice = FeedSlice(
      items: Array(items.prefix(2)),
      isIncompleteThread: false,
      rootUri: items[0].id,
      feedPostUri: items[1].id
    )
    let collapsedSlice = FeedSlice(
      items: items,
      isIncompleteThread: true,
      rootUri: items[0].id,
      feedPostUri: items[2].id
    )

    let prepared = try await PreparedFeedSlice.prepare([expandedSlice, collapsedSlice])
    #expect(prepared.count == 2)
    #expect(prepared[0].serializedSliceItems != nil)
    #expect(prepared[1].serializedSliceItems != nil)

    let cachedPosts = prepared.map { CachedFeedViewPost(prepared: $0, feedType: "timeline") }
    #expect(cachedPosts[0].threadDisplayMode == "expanded")
    #expect(cachedPosts[0].isThreadSlice == true)
    #expect(cachedPosts[1].threadDisplayMode == "collapsed")
    #expect(cachedPosts[1].isThreadSlice == true)

    let container = try makeInMemoryContainer()
    let manager = PersistentFeedStateManager(modelContainer: container)
    await manager.saveFeedData(cachedPosts, for: "timeline")

    let bundle = try #require(await manager.loadFeedBundle(for: "timeline"))
    #expect(bundle.posts.count == 2)
    #expect(bundle.posts[0].serializedSliceItems != nil)
    #expect(bundle.posts[0].sliceItems?.map(\.id) == [items[0].id, items[1].id])
    #expect(bundle.posts[1].serializedSliceItems != nil)
    #expect(bundle.posts[1].sliceItems?.map(\.id) == items.map(\.id))
  }

  @Test("Restoring legacy v4 standard rows normalizes serializedSliceItems to nil without decoding")
  @MainActor
  func legacyStandardRowRestoreNormalizesSliceItemsWithoutDecoding() async throws {
    let container = try makeInMemoryContainer()
    let context = ModelContext(container)

    let post = try makeFeedViewPost(rkey: "legacy-standard")
    let item = try makeSliceItem(post)
    let legacyCached = try #require(CachedFeedViewPost(from: post, feedType: "timeline"))
    legacyCached.threadDisplayMode = "standard"
    legacyCached.threadPostCount = 1
    legacyCached.serializedSliceItems = try JSONEncoder().encode([item])
    context.insert(legacyCached)

    let feedState = PersistedFeedState(
      feedIdentifier: "timeline",
      postIds: [legacyCached.id],
      cursor: "cursor-1"
    )
    context.insert(feedState)
    try context.save()

    let manager = PersistentFeedStateManager(modelContainer: container)
    let bundle = try #require(await manager.loadFeedBundle(for: "timeline"))
    let restored = try #require(bundle.posts.first)

    #expect(restored.threadDisplayMode == "standard")
    #expect(restored.serializedSliceItems == nil)
    #expect(restored.isThreadSlice == false)
    #expect(restored.sliceItems == nil)
  }

  #if os(iOS)
  @Test("PostHeightCalculator.ThreadContext ignores legacy serializedSliceItems on standard rows without decoding")
  @MainActor
  func threadContextSkipsSliceDecodeForStandardRow() throws {
    let container = try makeInMemoryContainer()
    let writer = ModelContext(container)

    let post = try makeFeedViewPost(rkey: "height-standard")
    let item = try makeSliceItem(post)
    let saved = try #require(CachedFeedViewPost(from: post, feedType: "timeline"))
    saved.threadDisplayMode = "standard"
    saved.threadPostCount = 1
    saved.serializedSliceItems = try JSONEncoder().encode([item])
    writer.insert(saved)
    try writer.save()

    let reader = ModelContext(container)
    let fetched = try #require(reader.fetch(FetchDescriptor<CachedFeedViewPost>()).first)
    #expect(fetched.hasDecodedSliceItemsForTesting == false)

    let threadContext = PostHeightCalculator.ThreadContext(from: fetched)
    #expect(threadContext.displayMode == .standard)
    #expect(threadContext.sliceItems == nil)
    #expect(fetched.hasDecodedSliceItemsForTesting == false)
    #expect(fetched.isThreadSlice == false)
    #expect(fetched.hasDecodedSliceItemsForTesting == false)
  }
  #endif
}
