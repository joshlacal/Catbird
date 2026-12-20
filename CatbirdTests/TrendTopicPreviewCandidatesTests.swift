import Foundation
import Testing
@testable import Catbird

@Suite("Trend topic preview candidates from Nest")
struct TrendTopicPreviewCandidatesTests {
  private let blueskyFeed = "at://did:plc:qrz3lhbyuxbeilrc6nekdqme/app.bsky.feed.generator/665497821"
  private let localizedFeed = "at://did:web:intel.catbird.blue/app.bsky.feed.generator/trend-abc_123"

  private func post(_ rkey: String) -> String {
    "at://did:plc:ewvi7nxzyoun6zhxrhs64oiz/app.bsky.feed.post/3l\(rkey)"
  }

  // MARK: - Request feed URIs

  @Test("Bluesky trending links map to their trending feed URI")
  func blueskyTrendingLinks() {
    #expect(
      TrendTopicPreviewCandidates.requestFeedURI(for: "/profile/trending.bsky.app/feed/665497821") == blueskyFeed
    )
    #expect(
      TrendTopicPreviewCandidates.requestFeedURI(
        for: "https://bsky.app/profile/did:plc:qrz3lhbyuxbeilrc6nekdqme/feed/665497821"
      ) == blueskyFeed
    )
  }

  @Test("Localized trend feed URIs pass through unchanged")
  func localizedTrendFeeds() {
    #expect(TrendTopicPreviewCandidates.requestFeedURI(for: localizedFeed) == localizedFeed)
  }

  @Test("Feeds Nest does not serve are left to the app")
  func unservedLinks() {
    #expect(TrendTopicPreviewCandidates.requestFeedURI(for: "/profile/did:plc:someoneelse/feed/whatever") == nil)
    let foreignHost = "https://example.com/profile/trending.bsky.app/feed/1"
    #expect(TrendTopicPreviewCandidates.requestFeedURI(for: foreignHost) == nil)
    #expect(TrendTopicPreviewCandidates.requestFeedURI(for: " \(localizedFeed)") == nil)
    #expect(TrendTopicPreviewCandidates.requestFeedURI(for: "") == nil)
  }

  // MARK: - Decoding

  @Test("Checked feeds return their candidates in order, others stay unavailable")
  func decodesOutcomes() throws {
    let json = """
      {"previews":[
        {"feed":"\(blueskyFeed)","status":"ok","posts":[
          {"uri":"\(post("a"))","cid":"bafya","author":"did:plc:authora","media":"image"},
          {"uri":"\(post("b"))","cid":"bafyb","author":"did:plc:authorb","media":"none"}
        ]},
        {"feed":"\(localizedFeed)","status":"unavailable","posts":[]},
        {"feed":"at://did:web:intel.catbird.blue/app.bsky.feed.generator/trend-unasked","status":"ok","posts":[
          {"uri":"\(post("c"))","cid":"bafyc","author":"did:plc:authorc","media":"image"}
        ]}
      ]}
      """
    let missing = "at://did:web:intel.catbird.blue/app.bsky.feed.generator/trend-missing"
    let outcomes = try TrendTopicPreviewCandidates.outcomes(
      from: Data(json.utf8),
      requestedFeeds: [blueskyFeed, localizedFeed, missing]
    )

    #expect(outcomes.count == 3)
    #expect(outcomes[blueskyFeed] == .candidates([post("a"), post("b")]))
    #expect(outcomes[localizedFeed] == .unavailable)
    #expect(outcomes[missing] == .unavailable)
  }

  @Test("A checked feed with no safe posts is served with no candidates")
  func emptyCheckedFeed() throws {
    let json = #"{"previews":[{"feed":"\#(blueskyFeed)","status":"ok","posts":[]}]}"#
    let outcomes = try TrendTopicPreviewCandidates.outcomes(from: Data(json.utf8), requestedFeeds: [blueskyFeed])
    #expect(outcomes[blueskyFeed] == .candidates([]))
  }

  @Test("Duplicate and malformed post URIs are dropped and candidates are capped")
  func sanitizesCandidates() throws {
    var posts = [
      #"{"uri":"https://example.com/not-a-post"}"#,
      #"{"uri":"\#(post("a"))"}"#,
      #"{"uri":"\#(post("a"))"}"#,
    ]
    posts += (0..<12).map { index in #"{"uri":"\#(post("p\(index)"))"}"# }
    let json = #"{"previews":[{"feed":"\#(blueskyFeed)","status":"ok","posts":[\#(posts.joined(separator: ","))]}]}"#
    let outcomes = try TrendTopicPreviewCandidates.outcomes(from: Data(json.utf8), requestedFeeds: [blueskyFeed])

    guard case .candidates(let uris) = outcomes[blueskyFeed] else {
      Issue.record("Expected candidates for the checked feed")
      return
    }
    #expect(uris.count == TrendTopicPreviewCandidates.maxCandidatesPerFeed)
    #expect(uris.first == post("a"))
    #expect(Set(uris).count == uris.count)
    #expect(!uris.contains("https://example.com/not-a-post"))
  }

  @Test("A malformed answer is an error so every trend falls back")
  func malformedAnswer() {
    #expect(throws: (any Error).self) {
      try TrendTopicPreviewCandidates.outcomes(from: Data(#"{"feeds":[]}"#.utf8), requestedFeeds: [blueskyFeed])
    }
  }

  // MARK: - Served links

  @Test("Only served trends are cached from the batch, in request order")
  func servedLinksKeepOrder() {
    let globalLink = "/profile/trending.bsky.app/feed/665497821"
    let requests = [
      TrendTopicPreviewCandidates.Request(link: localizedFeed, feed: localizedFeed),
      TrendTopicPreviewCandidates.Request(link: globalLink, feed: blueskyFeed),
    ]
    let served = TrendTopicPreviewCandidates.servedLinks(
      requests,
      outcomes: [localizedFeed: .unavailable, blueskyFeed: .candidates([post("a")])]
    )
    #expect(served == [TrendTopicPreviewCandidates.ServedLink(link: globalLink, uris: [post("a")])])

    let none = TrendTopicPreviewCandidates.servedLinks(requests, outcomes: [:])
    #expect(none.isEmpty)
  }
}
