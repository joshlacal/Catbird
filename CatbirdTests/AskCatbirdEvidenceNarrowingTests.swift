import Foundation
import Testing
@testable import Catbird

struct AskCatbirdEvidenceNarrowingTests {
  typealias Narrowing = AskCatbirdEvidenceNarrowing

  private func uri(_ name: String) -> String { "at://did:plc:a/app.bsky.feed.post/\(name)" }

  private func posts(_ items: [String]) -> String {
    "{\"coverage\":\"c\",\"posts\":[\(items.joined(separator: ","))]}"
  }

  private func post(
    _ name: String, likes: Int? = nil, reply: Bool = false, link: Bool = false, text: String? = nil
  ) -> String {
    var fields = ["\"id\":\"\(uri(name))\"", "\"text\":\"\(text ?? "text of \(name)")\""]
    if let likes { fields.append("\"likes\":\(likes)") }
    if reply { fields.append("\"isReply\":true") }
    if link { fields.append("\"links\":[\"https://example.com/\(name)\"]") }
    return "{" + fields.joined(separator: ",") + "}"
  }

  private func evidence(_ origin: String, _ text: String, sources: [CopilotSource] = []) -> CopilotEvidence {
    CopilotEvidence(origin: origin, text: text, sources: sources, wasTruncated: false)
  }

  private func keptIDs(_ result: Narrowing.Result) throws -> [String] {
    struct List: Decodable { struct Item: Decodable { let id: String }; let posts: [Item] }
    return try result.evidence
      .filter { Narrowing.postListOrigins.contains($0.origin) }
      .flatMap { try JSONDecoder().decode(List.self, from: Data($0.text.utf8)).posts.map(\.id) }
  }

  @Test func keepsTrendDescriptionsVerbatimAndCountsThemAsRetryable() {
    let trend = "Trending on Bluesky:\n1. Senate vote — Bluesky says it is about a budget bill."
    let result = Narrowing.narrow(
      evidence: [evidence("get_trending_topics", trend), evidence("search_posts", posts([post("r", reply: true)]))],
      sources: [], entities: []
    )
    #expect(result.evidence.first { $0.origin == "get_trending_topics" }?.text == trend)
    #expect(result.hasTrendDescription)
    #expect(result.keptPostCount == 0)
    #expect(result.canRetry)
  }

  @Test func dropsZeroEngagementRepliesAndPrunesSourcesAndEntities() throws {
    let list = posts([
      post("hot", likes: 80, link: true),
      post("quiet", reply: true),
      post("mild", likes: 2, reply: true)
    ])
    let sources = [
      CopilotSource(label: "hot", uri: uri("hot")),
      CopilotSource(label: "quiet", uri: uri("quiet")),
      CopilotSource(label: "mild", uri: uri("mild")),
      CopilotSource(label: "profile", uri: "at://did:plc:a")
    ]
    let entities = [
      CopilotEntity(id: uri("hot"), kind: .post, title: "hot"),
      CopilotEntity(id: uri("quiet"), kind: .post, title: "quiet"),
      CopilotEntity(id: "did:plc:a", kind: .profile, title: "a")
    ]
    let result = Narrowing.narrow(
      evidence: [evidence("search_posts", list, sources: sources)], sources: sources, entities: entities
    )
    #expect(try keptIDs(result) == [uri("hot")])
    #expect(result.keptPostCount == 1)
    #expect(result.droppedPostCount == 2)
    #expect(result.sources.map(\.label) == ["hot", "profile"])
    #expect(result.evidence[0].sources.map(\.label) == ["hot", "profile"])
    #expect(result.entities.map(\.id) == [uri("hot"), "did:plc:a"])
    #expect(result.evidence[0].text.contains("omitted"))
    #expect(result.canRetry)
  }

  @Test func failsClosedOnUndecodableOrTruncatedPostLists() {
    let truncated = String(posts([post("hot", likes: 80)]).dropLast(12))
    let result = Narrowing.narrow(
      evidence: [evidence("search_posts", truncated), evidence("get_feed_posts", "not json at all")],
      sources: [], entities: []
    )
    #expect(result.evidence.isEmpty)
    #expect(result.hadPostEvidence)
    #expect(!result.canRetry)
  }

  @Test func explicitLookupsPassThroughUnchangedAndAreNotRetryEvidence() {
    let lookup = posts([post("named", likes: 0), post("reply", reply: true)])
    for origin in ["get_posts", "get_author_posts"] {
      let result = Narrowing.narrow(
        evidence: [evidence(origin, lookup)], sources: [], entities: []
      )
      #expect(result.evidence.first?.text == lookup, Comment(rawValue: origin))
      #expect(!result.hadPostEvidence)
      #expect(!result.canRetry)
    }
  }

  @Test func retryToolsExcludeRawPostReadersAndKeepSelectorRoutedOnes() {
    let plan = CopilotTurnPlan(
      toolKinds: [.fetchThread, .searchPosts, .getAuthorPosts, .getPosts, .getTimeline, .getTrends, .proposeAction],
      threadAnchorURI: "at://x", allowedActions: ["follow"], skill: .catchUp, findsPost: true
    )
    let restricted = plan.restrictingTools(to: Narrowing.retryToolKinds)
    #expect(restricted.toolKinds == [.searchPosts, .getTrends, .proposeAction])
    #expect(restricted.skill == .catchUp)
    #expect(restricted.allowedActions == ["follow"])
    #expect(restricted.findsPost)
    #expect(restricted.threadAnchorURI == "at://x")
  }

  @Test func nothingToRetryWhenNoPostListWasRead() {
    let result = Narrowing.narrow(
      evidence: [evidence("get_profile", "{\"handle\":\"a\"}")], sources: [], entities: []
    )
    #expect(!result.hadPostEvidence)
    #expect(!result.canRetry)
    #expect(result.evidence.count == 1)
  }

  @Test func nothingToRetryWhenOnlyLowEngagementRepliesRemain() {
    let result = Narrowing.narrow(
      evidence: [evidence("search_posts", posts([post("a", reply: true), post("b", likes: 1, reply: true)]))],
      sources: [], entities: []
    )
    #expect(result.keptPostCount == 0)
    #expect(!result.canRetry)
  }

  @Test func expandsShortIdsBeforeDecidingAndAcceptsAHeaderLine() throws {
    let list = "2 requested post(s) are unavailable.\n"
      + posts(["{\"id\":\"p1\",\"text\":\"hello\",\"likes\":40}"])
    let result = Narrowing.narrow(
      evidence: [evidence("get_quotes", list)], sources: [], entities: [],
      expand: { $0.replacingOccurrences(of: "\"p1\"", with: "\"\(uri("one"))\"") }
    )
    #expect(try keptIDs(result) == [uri("one")])
  }

  @Test func capsAtSixAndRanksLinkedPostsFirst() throws {
    var items = (0..<8).map { post("n\($0)", likes: 30 + $0) }
    items.append(post("linked", likes: 0, link: true))
    let result = Narrowing.narrow(
      evidence: [evidence("search_posts", posts(items))], sources: [], entities: []
    )
    let ids = try keptIDs(result)
    #expect(ids.count == 6)
    #expect(ids.first == uri("linked"))
  }

  @Test func masksSevereLanguageInKeptPosts() {
    let result = Narrowing.narrow(
      evidence: [evidence("search_posts", posts([post("hot", likes: 90, text: "this is fucking wild")]))],
      sources: [], entities: []
    )
    #expect(!result.evidence[0].text.contains("fucking"))
    #expect(result.evidence[0].text.contains("[expletive]"))
  }
}
