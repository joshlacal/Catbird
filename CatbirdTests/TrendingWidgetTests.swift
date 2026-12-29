import CatbirdShared
import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Trending Topics widget")
@MainActor
struct TrendingWidgetTests {
  private let owner = "did:plc:trendalice"
  private let now = Date(timeIntervalSince1970: 1_750_000_000)

  private func trend(
    _ name: String, detail: String? = nil, link: String? = nil,
    actors: [AppBskyActorDefs.ProfileViewBasic] = []
  ) -> AppBskyUnspeccedDefs.TrendView {
    AppBskyUnspeccedDefs.TrendView(
      topic: name, displayName: name, description: detail,
      link: link ?? "/profile/trending.bsky.app/feed/\(name)",
      startedAt: ATProtocolDate(date: now), postCount: 12, actors: actors)
  }

  private func topics(
    _ trends: [AppBskyUnspeccedDefs.TrendView], muted: [MutedWord] = [],
    policyOwner: String? = nil, confirmed: Bool = true
  ) -> [TrendingWidgetSnapshot.Topic] {
    let policy = ModerationPolicy(
      accountDID: policyOwner ?? owner, serverAdultContentEnabled: false,
      contentLabelPrefs: [], labelerDIDs: [], labelerDefinitions: [:], isConfirmed: confirmed)
    return TrendingWidgetTopics.make(
      from: trends, accountDID: owner, policy: policy, mutedWords: muted, now: now)
  }

  @Test func homeScreenShowsOnlyApprovedUniqueTopicsInRankOrder() throws {
    let actor = AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: "did:plc:trendactor"), handle: try Handle(handleString: "actor.test"),
      viewer: .init(muted: true))
    let words = [
      MutedWord(id: "1", value: "café", targets: ["content"], actorTarget: nil, expiresAt: nil),
      MutedWord(id: "2", value: "swift", targets: ["content"], actorTarget: nil, expiresAt: now)
    ]
    let result = topics(
      [
        trend("early", detail: "Meets at the CAFE"),
        trend("sensitive", actors: [actor]),
        trend("outside", link: "https://example.test/profile/trending.bsky.app/feed/abc"),
        trend("swift", detail: "  A <b>new</b> release. "),
        trend("duplicate", link: "https://bsky.app/profile/trending.bsky.app/feed/swift"),
        trend("second"), trend("third"), trend("fourth"), trend("fifth"), trend("sixth")
      ], muted: words)
    #expect(result.map(\.title) == ["swift", "second", "third", "fourth", "fifth"])
    #expect(result.first?.summary == "A new release.")
    #expect(result.last?.summary == nil)
  }

  @Test func unconfirmedAndOtherAccountPoliciesExportNothing() {
    #expect(topics([trend("swift")], confirmed: false).isEmpty)
    #expect(topics([trend("swift")], policyOwner: "did:plc:trendbob").isEmpty)
  }

  @Test func tapsUseInternalFeedAndSearchRoutesWithoutSwitchingAccounts() throws {
    let topic = try #require(topics([trend("swift")]).first)
    let url = try #require(topic.destination)
    let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    #expect(components.scheme == "blue.catbird")
    #expect(components.host == "feed")
    let target = "at://\(TrendingTopicPreviewPolicy.trendingDID)/app.bsky.feed.generator/swift"
    #expect(components.queryItems == [URLQueryItem(name: "url", value: target)])
    let search = try #require(TrendingWidgetSnapshot.searchURL)
    let searchComponents = try #require(URLComponents(url: search, resolvingAgainstBaseURL: false))
    #expect(search.absoluteString == "blue.catbird://search")
    #expect(searchComponents.scheme == "blue.catbird")
    #expect(searchComponents.host == "search")
    #expect(searchComponents.queryItems == nil)
    let resolution = WidgetURLRouter.resolve(
      components: searchComponents,
      host: try #require(searchComponents.host),
      activeAccountDID: owner
    )
    #expect(resolution.targetDID == owner)
    #expect(resolution.command == .showTab(1, resetPath: false))
  }

  @Test func storedTopicsExpireAndNeverCrossAccountsOrAppearAfterLogout() throws {
    let snapshot = TrendingWidgetSnapshot(accountDID: owner, fetchedAt: now, topics: topics([trend("swift")]))
    let data = try SharedIPCSerialization.makeEncoder().encode(snapshot)
    let loaded = try SharedIPCSerialization.makeDecoder().decode(TrendingWidgetSnapshot.self, from: data)
    #expect(loaded == snapshot)
    #expect(loaded.isCurrent(for: owner, now: now))
    #expect(!loaded.isCurrent(for: nil, now: now))
    #expect(!loaded.isCurrent(for: "did:plc:trendbob", now: now))
    #expect(!loaded.isCurrent(for: owner, now: now.addingTimeInterval(-1)))
    #expect(!loaded.isCurrent(for: owner, now: snapshot.expiresAt))
  }
}
