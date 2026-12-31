import Petrel
import PetrelCatbird
import Testing

@testable import Catbird

@Suite("Setup handles failed community lookups")
@MainActor
struct CommunitySetupHydrationTests {
  private let viewer = "did:plc:synthviewer"
  private let person = HydratedRecommendedProfile(
    did: "did:plc:synthanchor1", handle: "maker.example", displayName: "Maker", bio: "SwiftUI developer")
  private let feed = HydratedFeedOption(
    uri: "at://did:plc:synthfeedgen/app.bsky.feed.generator/swiftui",
    displayName: "SwiftUI", creatorHandle: "maker.example", description: "", communityTitle: "iOS & SwiftUI Builders")

  private func makeModel(_ service: SetupLookupService) async throws -> SceneOnboardingViewModel {
    let model = SceneOnboardingViewModel(service: service)
    await model.loadInitialCatalog()
    model.toggleCommunity(try #require(model.featuredCommunities.first))
    return model
  }

  @Test("Interrupted viewer checks offer Retry without publishing stale data")
  func retryAfterInterruption() async throws {
    let service = SetupLookupService()
    let model = try await makeModel(service)
    service.response = .interrupted
    await model.advanceFromExplorerToSetup()
    #expect(model.errorBannerMessage != nil)
    #expect(!model.hasPreparedSetup)
    #expect(!model.isSolvingBundle)
    #expect(model.solvedBundle == nil)
    #expect(model.setupOptions(for: viewer) == nil)
    #expect(model.orderedSelectedCommunityIds == [497])

    service.response = .init(people: [person], feeds: [feed])
    await model.solveStartingLineup()
    let options = try #require(model.setupOptions(for: viewer))
    #expect(options.followSources == [person.did: 497])
    #expect(options.feedSources == [feed.uri: 497])
    #expect(service.requests.count == 2)
    #expect(service.requests.allSatisfy { !$0.people.isEmpty && $0.feeds.first?.uri.uriString() == feed.uri })
    #expect(model.errorBannerMessage == nil)
  }

  @Test("Filtered and missing records are a successful empty result unless a requested lookup failed")
  func unavailableVersusFailed() async throws {
    let service = SetupLookupService()
    let model = try await makeModel(service)
    let followed = HydratedRecommendedProfile(
      did: person.did, handle: person.handle, displayName: person.displayName, bio: "", alreadyFollowing: true)
    service.response = .init(people: [followed], postsFailed: true)
    await model.advanceFromExplorerToSetup()
    #expect(model.hasPreparedSetup)
    #expect(model.errorBannerMessage == nil)
    #expect(model.setupOptions(for: viewer) == nil)
    service.response.feedsFailed = true
    await model.solveStartingLineup()
    #expect(model.errorBannerMessage != nil)
    #expect(!model.hasPreparedSetup)
    #expect(model.lineupProfilesByDID.isEmpty)
    service.response = .init(peopleFailed: true)
    await model.solveStartingLineup()
    #expect(model.errorBannerMessage != nil)
    #expect(!model.hasPreparedSetup)
  }

  @Test("Successful batches remain reviewable and keep their community even if other batches fail")
  func partialLookup() async throws {
    let service = SetupLookupService()
    let model = try await makeModel(service)
    service.response = .init(people: [person], peopleFailed: true, feedsFailed: true)
    await model.advanceFromExplorerToSetup()
    let people = try #require(model.setupOptions(for: viewer))
    #expect(people.people == [person])
    #expect(people.feeds.isEmpty)
    #expect(people.followSources == [person.did: 497])
    service.response = .init(feeds: [feed], peopleFailed: true, feedsFailed: true)
    await model.solveStartingLineup()
    let feeds = try #require(model.setupOptions(for: viewer))
    #expect(feeds.people.isEmpty)
    #expect(feeds.feeds == [feed])
    #expect(feeds.feedSources == [feed.uri: 497])
  }

  @Test("Topics without a community selection use the same retry and retain independent provenance")
  func topicOnly() async throws {
    let service = SetupLookupService()
    let model = SceneOnboardingViewModel(service: service)
    await model.loadInitialCatalog()
    model.toggleTopicFeed(.init(uri: feed.uri, title: feed.displayName, symbolName: "leaf", communityTitle: "Topic"))
    service.response = .init(feedsFailed: true)
    await model.advanceFromExplorerToSetup()
    #expect(model.errorBannerMessage != nil)
    #expect(!model.hasPreparedSetup)
    service.response = .init(feeds: [feed])
    await model.solveStartingLineup()
    let options = try #require(model.setupOptions(for: viewer))
    #expect(options.feeds == [feed])
    #expect(options.feedSources.isEmpty)
    #expect(service.requests.allSatisfy { $0.people.isEmpty })
  }

  @Test("A late response cannot resurrect a dismissed setup or publish after cancellation")
  func staleCompletion() async throws {
    let service = SetupLookupService()
    let model = try await makeModel(service)
    service.response = .interrupted
    service.beforeReturn = { [weak model] in model?.closeSetup() }
    await model.advanceFromExplorerToSetup()
    #expect(model.currentBeat == .explorer)
    #expect(model.errorBannerMessage == nil)
    service.response = .init(people: [person])
    service.beforeReturn = { withUnsafeCurrentTask { $0?.cancel() } }
    await Task { await model.advanceFromExplorerToSetup() }.value
    #expect(service.requests.count == 2)
    #expect(model.lineupProfilesByDID.isEmpty)
    #expect(!model.hasPreparedSetup)
    #expect(!model.isSolvingBundle)
    #expect(model.errorBannerMessage == nil)
  }

  @Test("The same resolution keeps the sample attribution and lookup status")
  func sampleAttribution() async throws {
    let service = SetupLookupService()
    let uri = try ATProtocolURI(uriString: "at://\(person.did)/app.bsky.feed.post/sample")
    let sample = HydratedSamplePost(
      uri: uri.uriString(), authorDID: person.did, authorHandle: person.handle,
      authorDisplayName: person.displayName, text: "A sample")
    service.response = .init(posts: [sample], people: [person], feedsFailed: true)
    let result = await service.hydrateSetup(
      .init(posts: [uri], people: [try DID(didString: person.did)]),
      attributionByURI: [
        sample.uri: .init(communityId: 497, communityTitle: feed.communityTitle, authorRole: .anchorCreator)
      ])
    #expect(service.requests.count == 1)
    #expect(result.posts.first?.communityId == 497)
    #expect(result.posts.first?.communityTitle == feed.communityTitle)
    #expect(result.posts.first?.authorRole == .anchorCreator)
    #expect(result.feedsFailed)
  }
}

@MainActor
private final class SetupLookupService: CommunitySetupResolving {
  private let fixture = OnboardingIntelligenceTests.MockIntelligenceService()
  var requests: [CommunityVisibility.Request] = []
  var response = CommunityVisibility.Resolved.empty
  var beforeReturn: (@MainActor () -> Void)?

  func resolveCommunity(_ request: CommunityVisibility.Request) async -> CommunityVisibility.Resolved {
    requests.append(request)
    beforeReturn?()
    return response
  }

  func fetchSeedFollowDIDs(limit: Int) async -> [String] { [] }

  func getCatalog(
    seedFollowDIDs: [String], query: String?, macroCategory: String?, limit: Int
  ) async throws -> BlueCatbirdOnboardingGetCatalog.Output {
    try await fixture.getCatalog(
      seedFollowDIDs: seedFollowDIDs, query: query, macroCategory: macroCategory, limit: limit)
  }

  func solveBundle(input: BlueCatbirdOnboardingSolveBundle.Input) async throws
    -> BlueCatbirdOnboardingSolveBundle.Output
  {
    try await fixture.solveBundle(input: input)
  }

  func listCommunities(
    query: String?, macroCategory: String?, sceneSlug: String?, limit: Int, cursor: String?
  ) async throws -> BlueCatbirdIntelListCommunities.Output { throw CatbirdIntelligenceError.serviceUnavailable }

  func getCommunity(communityId: Int) async throws -> BlueCatbirdIntelGetCommunity.Output {
    throw CatbirdIntelligenceError.serviceUnavailable
  }

  func getCalibrationSwipes(
    selections: [BlueCatbirdOnboardingDefs.CommunitySelection], seedFollowDIDs: [String], maxSwipes: Int
  ) async throws -> BlueCatbirdOnboardingGetCalibrationSwipes.Output {
    throw CatbirdIntelligenceError.serviceUnavailable
  }

  func previewTimeline(
    selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
    swipes: [BlueCatbirdOnboardingDefs.CalibrationSwipeAnswer],
    controls: BlueCatbirdOnboardingDefs.BundleControls, limit: Int
  ) async throws -> BlueCatbirdOnboardingPreviewTimeline.Output { throw CatbirdIntelligenceError.serviceUnavailable }

  func hydratePosts(
    uris: [ATProtocolURI], attributionByURI: [String: PostAttributionMetadata]
  ) async -> [HydratedSamplePost] {
    Issue.record("Setup must not repeat sample lookups")
    return []
  }

  func hydrateProfiles(dids: [DID]) async -> [String: HydratedRecommendedProfile] {
    Issue.record("Setup must not discard profile lookup status")
    return [:]
  }

  func hydrateFeeds(recommended: [BlueCatbirdOnboardingDefs.RecommendedFeed]) async -> [HydratedFeedOption] {
    Issue.record("Setup must not discard feed lookup status")
    return []
  }

  func hydrateStarterPacks(
    recommended: [BlueCatbirdOnboardingDefs.RecommendedStarterPack]
  ) async -> [HydratedStarterPackOption] { [] }

  func commitLineup(
    followDIDs: [String], originalsOnlyDIDs: Set<String>, pinnedFeedURIs: [String]
  ) async throws -> OnboardingCommitReceipt {
    Issue.record("Resolving suggestions must not write")
    throw CatbirdIntelligenceError.serviceUnavailable
  }
}
