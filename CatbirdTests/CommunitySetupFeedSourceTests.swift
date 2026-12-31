import PetrelCatbird
import Testing

@testable import Catbird

@Suite("Feed sources for community setup")
@MainActor
struct CommunitySetupFeedSourceTests {
  private typealias Fixture = OnboardingIntelligenceTests
  private let viewer = "did:plc:synthviewer"
  private let solverFeed = "at://did:plc:synthfeedgen/app.bsky.feed.generator/swiftui"

  private func topic(_ uri: String) -> OnboardingTopicFeed {
    .init(uri: uri, title: "Independent topic", symbolName: "leaf", communityTitle: "Topic search")
  }

  @Test("A solver suggestion keeps its selected community even when the same topic was picked first")
  func solverSource() async throws {
    let service = Fixture.MockIntelligenceService()
    let model = SceneOnboardingViewModel(service: service)
    await model.loadInitialCatalog()
    model.toggleTopicFeed(topic(solverFeed))
    model.toggleTopicFeed(topic(OnboardingFirstPartyFeeds.discoverFeedURI))
    model.toggleCommunity(try #require(model.featuredCommunities.first))
    await model.advanceFromExplorerToSetup()

    let options = try #require(model.setupOptions(for: viewer))
    #expect(options.feeds.map(\.uri) == model.activeTopicFeedURIs)
    #expect(options.feedSources == [solverFeed: 497])
    #expect(options.feeds.first { $0.uri == solverFeed }?.communityTitle == service.catalogTitle)
    #expect(model.selectedFeedURIs.isEmpty)
    #expect(service.writes == 0)
  }

  @Test("The first selected source wins and removing it cannot silently downgrade to an independent pin")
  func sharedGenerator() async throws {
    let service = Fixture.MockIntelligenceService()
    let model = SceneOnboardingViewModel(service: service)
    await model.loadInitialCatalog()
    let uri = Fixture.chickensFeedURI
    model.toggleTopicFeed(topic(uri))
    model.toggleCommunity(try Fixture.makeCommunity(id: 0, title: "First", feedGeneratorUris: [uri, uri]))
    model.toggleCommunity(try Fixture.makeCommunity(id: 71, title: "Second", feedGeneratorUris: [uri]))
    await model.advanceFromExplorerToSetup()

    let first = try #require(model.setupOptions(for: viewer))
    #expect(first.feeds.map(\.uri) == [uri])
    #expect(first.feeds.first?.communityTitle == "First")
    #expect(first.feedSources == [uri: 0])
    model.removeSelection(communityId: 0)
    #expect(model.setupOptions(for: viewer) == nil)
    await model.solveStartingLineup()
    let second = try #require(model.setupOptions(for: viewer))
    #expect(second.feeds.first?.communityTitle == "Second")
    #expect(second.feedSources == [uri: 71])
    service.omitFeeds = true
    await model.solveStartingLineup()
    #expect(model.setupOptions(for: viewer) == nil)

    model.removeSelection(communityId: 71)
    service.omitFeeds = false
    await model.solveStartingLineup()
    let independent = try #require(model.setupOptions(for: viewer))
    #expect(independent.feeds.map(\.uri) == [uri])
    #expect(independent.feedSources.isEmpty)
    #expect(service.writes == 0)
  }

  @Test("Catalog suggestions carry their source and a custom topic does not inherit community zero")
  func independentCustomTopic() async throws {
    let service = Fixture.MockIntelligenceService()
    let model = try Fixture.everydayViewModel(service)
    await model.loadInitialCatalog()
    await Fixture.search(model, "chickens")
    model.addCurrentSearchAsTopic()
    let catalogURI = Fixture.cookingFeedURI
    model.toggleCommunity(try Fixture.makeCommunity(id: 0, title: "Kitchen", feedGeneratorUris: [catalogURI]))
    await model.advanceFromExplorerToSetup()

    let options = try #require(model.setupOptions(for: viewer))
    #expect(options.feeds.map(\.uri) == [Fixture.chickensFeedURI, catalogURI])
    #expect(options.feedSources == [catalogURI: 0])
    #expect(model.selectedFeedURIs.isEmpty)
    model.closeSetup()
    #expect(model.setupOptions(for: viewer) == nil)
    #expect(service.writes == 0)
  }
}
