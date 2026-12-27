import Foundation
import Petrel
import Testing

@testable import Catbird

struct TwoWaveQuoteFixture {
  let sharedQuote: AppBskyFeedDefs.PostView
  let quoteB: AppBskyFeedDefs.PostView
  let quoteC: AppBskyFeedDefs.PostView
  let allPostsByURI: [String: AppBskyFeedDefs.PostView]
  let inputs: [TopicPreviewBatchHydration.BatchTrendInput]
}

enum TopicPreviewBatchTestFixture {
  enum TestError: Error {
    case timeout
    case networkFailure
  }

  private static let timestamp = "2026-01-01T00:00:00Z"
  private static let fixtureCID = "bafyreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku"

  @MainActor
  static func makeContext(
    batchID: UUID,
    store: TrendingTopicMediaStore,
    hydratePosts: @escaping @MainActor ([ATProtocolURI]) async throws -> [String: AppBskyFeedDefs.PostView]
  ) -> TopicPreviewBatchHydration.BatchContext {
    let revision = store.revision
    return TopicPreviewBatchHydration.BatchContext(
      batchID: batchID,
      revision: revision,
      store: store,
      scopeIsCurrent: { store.isActive && store.revision == revision },
      hydratePosts: hydratePosts
    )
  }

  @MainActor
  static func waitUntil(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while !condition() {
      guard ContinuousClock.now < deadline else { throw TestError.timeout }
      await Task.yield()
    }
  }

  static func did(_ index: Int) -> String { "did:plc:batchauthor\(index)" }

  static func uri(_ key: String, author: Int = 1) -> String {
    "at://\(did(author))/app.bsky.feed.post/\(key)"
  }

  static func imagePost(_ key: String, author: Int = 1) throws -> AppBskyFeedDefs.PostView {
    try postView(key, author: author, embed: images(key))
  }

  static func quotePost(
    _ key: String,
    author: Int = 1,
    quoting target: AppBskyFeedDefs.PostView
  ) throws -> AppBskyFeedDefs.PostView {
    try postView(key, author: author, embed: quotedRecord(for: target))
  }

  static func makeTwoWaveQuoteFixture() throws -> TwoWaveQuoteFixture {
    let sharedQuote = try imagePost("shared-quote", author: 10)
    let quoteB = try imagePost("quote-b", author: 11)
    let quoteC = try imagePost("quote-c", author: 12)
    let plainPostA = try imagePost("plain-a", author: 1)
    let quotePostB1 = try quotePost("wrapper-b1", author: 2, quoting: sharedQuote)
    let quotePostB2 = try quotePost("wrapper-b2", author: 3, quoting: quoteB)
    let quotePostC1 = try quotePost("wrapper-c1", author: 4, quoting: sharedQuote)
    let quotePostC2 = try quotePost("wrapper-c2", author: 5, quoting: quoteC)
    let allPosts = [sharedQuote, quoteB, quoteC, plainPostA, quotePostB1, quotePostB2, quotePostC1, quotePostC2]
    return TwoWaveQuoteFixture(
      sharedQuote: sharedQuote,
      quoteB: quoteB,
      quoteC: quoteC,
      allPostsByURI: Dictionary(uniqueKeysWithValues: allPosts.map { ($0.uri.uriString(), $0) }),
      inputs: [
        .init(cacheKey: "|trend-a", orderedPostURIs: [plainPostA.uri.uriString()]),
        .init(cacheKey: "|trend-b", orderedPostURIs: [quotePostB1.uri.uriString(), quotePostB2.uri.uriString()]),
        .init(cacheKey: "|trend-c", orderedPostURIs: [quotePostC1.uri.uriString(), quotePostC2.uri.uriString()])
      ]
    )
  }

  static func postView(
    _ key: String,
    author: Int = 1,
    embed: [String: Any]? = nil
  ) throws -> AppBskyFeedDefs.PostView {
    let record: [String: Any] = [
      "$type": "app.bsky.feed.post",
      "text": "Post \(key)",
      "createdAt": timestamp
    ]
    let profile: [String: Any] = [
      "did": did(author),
      "handle": "author\(author).test",
      "avatar": "https://cdn.example.test/avatar-\(author).jpg",
      "labels": []
    ]
    var post: [String: Any] = [
      "$type": "app.bsky.feed.defs#postView",
      "uri": uri(key, author: author),
      "cid": fixtureCID,
      "author": profile,
      "record": record,
      "indexedAt": timestamp,
      "likeCount": 2,
      "labels": []
    ]
    if let embed { post["embed"] = embed }
    let data = try JSONSerialization.data(withJSONObject: post)
    return try JSONDecoder().decode(AppBskyFeedDefs.PostView.self, from: data)
  }

  static func images(_ key: String) -> [String: Any] {
    [
      "$type": "app.bsky.embed.images#view",
      "images": [
        [
          "thumb": "https://cdn.example.test/\(key)-thumb.jpg",
          "fullsize": "https://cdn.example.test/\(key)-full.jpg",
          "alt": "Image \(key)"
        ]
      ]
    ]
  }

  static func quotedRecord(for post: AppBskyFeedDefs.PostView) throws -> [String: Any] {
    let encoded = try #require(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(post)) as? [String: Any]
    )
    var record: [String: Any] = [
      "$type": "app.bsky.embed.record#viewRecord",
      "uri": post.uri.uriString(),
      "cid": fixtureCID,
      "author": try #require(encoded["author"]),
      "value": try #require(encoded["record"]),
      "indexedAt": timestamp
    ]
    if let labels = encoded["labels"] { record["labels"] = labels }
    if let embed = encoded["embed"] { record["embeds"] = [embed] }
    return ["$type": "app.bsky.embed.record#view", "record": record]
  }
}
