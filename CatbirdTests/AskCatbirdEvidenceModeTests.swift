import Foundation
import Petrel
import Testing
@testable import Catbird

struct AskCatbirdEvidenceModeTests {
  private let topic = CopilotContext.topic(
    name: "Budget", description: "Why it is trending", link: "https://bsky.app/profile/trending.bsky.app/feed/abc"
  )
  private let post = CopilotContext.post(
    uri: "at://did:plc:alice/app.bsky.feed.post/example", cid: "cid",
    authorDID: "did:plc:alice", text: "Hello", evidence: nil
  )

  private func mode(_ prompt: String, _ context: CopilotContext) -> AskCatbirdEvidenceSelector.Mode {
    AskCatbirdEvidenceSelector.mode(
      for: CopilotTurnPlan.make(prompt: prompt, context: context), context: context
    )
  }

  @Test func findsPostCoversFindPostPhrasing() {
    for prompt in [
      "Find the post where someone compared it to a bridge",
      "Search for that post about the budget",
      "Look for a post about cats",
      "I am trying to find a post about this",
      "Who posted the chart about turnout?",
      "I half-remember a post about it",
      "I remember a post about taxes",
      "There was a post about the vote last week"
    ] {
      #expect(CopilotTurnPlan.findsPost(command: prompt), Comment(rawValue: prompt))
      #expect(CopilotTurnPlan.make(prompt: prompt, context: .general).findsPost, Comment(rawValue: prompt))
    }
    for prompt in [
      "Catch me up on what is happening", "How are people reacting to this?", "Summarize this thread",
      "Find out what people are saying about the tariffs", "Search for reactions to the verdict",
      "How are people reacting to that post?", "Explain that post", "Look for the reaction to the vote"
    ] {
      #expect(!CopilotTurnPlan.make(prompt: prompt, context: .general).findsPost, Comment(rawValue: prompt))
    }
  }

  @Test func topicsCatchUpAndViewpointsRankEvidence() {
    #expect(mode("What is going on with this?", topic) == .discussion)
    #expect(mode("Catch me up on the news", .general) == .discussion)
    #expect(mode("How are people reacting to this?", post) == .discussion)
  }

  @Test func findingAPostStaysLiteralEvenInATopic() {
    #expect(mode("Find the post where someone said it was a stunt", topic) == .literal)
    #expect(mode("I am trying to find a post about the news", .general) == .literal)
  }

  @Test func otherSkillsStayLiteral() {
    #expect(mode("Explain this post", post) == .literal)
    #expect(mode("Is this true? Fact-check it", post) == .literal)
  }

  @Test func handBuiltPlanDefaultsToLiteral() {
    let plan = CopilotTurnPlan(toolKinds: [], threadAnchorURI: nil, allowedActions: [])
    #expect(!plan.findsPost)
    #expect(AskCatbirdEvidenceSelector.mode(for: plan, context: .general) == .literal)
  }

  @available(iOS 26.0, macOS 26.0, *)
  @Test func trendingTextLeadsWithDescriptionAndNamesAFeedTheFeedToolAccepts() throws {
    let trend = AppBskyUnspeccedDefs.TrendView(
      topic: "budget", displayName: "Budget vote",
      description: "Congress voted on a spending bill.",
      link: "https://bsky.app/profile/trending.bsky.app/feed/budget-rkey",
      startedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000)),
      postCount: 1200, status: "hot", category: "politics", actors: []
    )
    let text = TrendingTopicsTool.render([trend])
    #expect(text.hasPrefix("Trending on Bluesky. Each description is Bluesky's own neutral summary"))
    #expect(!text.contains("search these topics"))
    let description = try #require(text.range(of: "Congress voted"))
    let counts = try #require(text.range(of: "1200 posts"))
    #expect(description.lowerBound < counts.lowerBound)
    let feedLine = try #require(text.split(separator: "\n").first { $0.contains("feed: ") })
    let reference = String(feedLine.trimmingCharacters(in: .whitespaces).dropFirst("feed: ".count))
    #expect(reference == "at://\(TrendingTopicPreviewPolicy.trendingDID)/app.bsky.feed.generator/budget-rkey")
    // Round trip: the printed reference is accepted by get_feed_posts as written.
    #expect(try AskCatbirdIdentifiers.feed(reference).uriString() == reference)
  }

  @available(iOS 26.0, macOS 26.0, *)
  @Test func trendingTextOmitsTheFeedLineForUnresolvableLinksAndTruncatesLongDescriptions() {
    let long = String(repeating: "word ", count: 120)
    let trend = AppBskyUnspeccedDefs.TrendView(
      topic: "x", displayName: "X", description: long, link: "https://example.com/x",
      startedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000)),
      postCount: 5, actors: []
    )
    let text = TrendingTopicsTool.render([trend])
    #expect(!text.contains("feed:"))
    #expect(text.count < 600)
  }

  @available(iOS 26.0, macOS 26.0, *)
  @Test func trendingDescriptionCapIsTighterOnTheCompactRoute() {
    let long = String(repeating: "word ", count: 120)
    let trend = AppBskyUnspeccedDefs.TrendView(
      topic: "x", displayName: "X", description: long, link: "https://example.com/x",
      startedAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000)),
      postCount: 5, actors: []
    )
    func descriptionLine(_ limit: Int) -> Int {
      let text = TrendingTopicsTool.render([trend], descriptionLimit: limit)
      return text.split(separator: "\n").first { $0.hasPrefix("  word") }?.count ?? 0
    }
    let compact = descriptionLine(TrendingTopicsTool.compactDescriptionLimit)
    let extended = descriptionLine(TrendingTopicsTool.descriptionLimit)
    #expect(compact > 0)
    #expect(compact < extended)
    #expect(compact <= TrendingTopicsTool.compactDescriptionLimit + 8)
    #expect(extended <= TrendingTopicsTool.descriptionLimit + 8)
  }
}
