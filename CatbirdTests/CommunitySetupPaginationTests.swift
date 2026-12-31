import Foundation
import Petrel
import PetrelCatbird
import Testing

@testable import Catbird

@MainActor
@Suite("Community setup pagination")
struct CommunitySetupPaginationTests {
  private func explorer(_ service: SetupPageService) async -> SceneOnboardingViewModel {
    let model = SceneOnboardingViewModel(service: service)
    model.queryExpander = { _ in
      Issue.record("Do not expand a search that has another direct page")
      return []
    }
    await model.loadInitialCatalog(using: [])
    return model
  }

  @Test("Unsupported text cancels pending pages without searching, expanding or changing choices")
  func rejectUnsupportedSearch() async throws {
    let service = SetupPageService([.init([91], cursor: "old")])
    let model = await explorer(service)
    model.toggleCommunity(try #require(model.featuredCommunities.first))
    let draft = model.exportExplorerSnapshot()
    service.beforeResponse = { model.updateSearchQuery("https://example.test/birds") }
    await model.loadMoreCommunities()
    #expect(model.knownCommunitiesById[91] == nil)
    let unsupported = [
      "https://example.test/birds", "@sunrise", "example.test", "birds from:me",
      "猫 -lang:en", String(repeating: "鳥", count: 54)
    ]
    for term in unsupported {
      model.updateSearchQuery(term)
      #expect(!model.isSearching)
      #expect(model.searchGuidance != nil)
      await model.performSearchNow()
      await model.selectMacroCategory(.scienceNature)
      await model.loadMoreCommunities()
      #expect(model.searchErrorMessage == nil)
      #expect(model.displayedCommunities.isEmpty)
      #expect(model.setupPages.phase == .idle)
    }
    #expect(service.requests.count == 1)
    #expect(model.exportExplorerSnapshot() == draft)
    model.updateSearchQuery("")
    await model.selectMacroCategory(.all)
    #expect(model.searchGuidance == nil)
    #expect(model.displayedCommunities.count == 60)
    #expect(service.requests.count == 1)
  }

  @Test("A valid multilingual query fits at 160 UTF-8 bytes and invalid related terms stay local")
  func searchMultilingualTerms() async {
    let service = SetupPageService([.init([91]), .init([92])])
    let model = await explorer(service)
    let query = String(repeating: "鳥", count: 53) + "a"
    model.queryExpander = { _ in
      ["   ", "  طيور  ", "from:me", "https://example.test", "@bird", String(repeating: "鳥", count: 54)]
    }
    model.updateSearchQuery("  " + query + "   ")
    await model.performSearchNow()
    #expect(model.searchGuidance == nil)
    #expect(service.requests.map(\.query) == [query, "طيور"])
    #expect(model.displayedCommunities.map(\.communityId) == [91, 92])
    #expect(model.selectedCount == 0)
  }

  @Test("Featured is an independent sample and an overlapping directory page does not consume the next one")
  func browsePastFeatured() async throws {
    let service = SetupPageService([
      .init(Array(1...48), cursor: "next+A/="),
      .init(Array(49...96), cursor: "next+B/="),
      .init([96, 97, 97])
    ])
    let model = await explorer(service)
    #expect(model.displayedCommunities.count == 60)
    #expect(service.requests.isEmpty)
    let selected = try #require(model.featuredCommunities.first)
    model.toggleCommunity(selected)
    let draft = model.exportExplorerSnapshot()
    await model.loadMoreCommunities()
    #expect(model.setupPages.lastPageWasEmpty)
    #expect(model.setupPages.phase == .ready)
    #expect(model.displayedCommunities.count == 60)
    await model.loadMoreCommunities()
    await model.loadMoreCommunities()
    await model.loadMoreCommunities()
    #expect(model.setupPages.phase == .exhausted)
    #expect(model.displayedCommunities.map(\.communityId) == Array(1...97))
    #expect(service.requests.map(\.cursor) == [nil, "next+A/=", "next+B/="])
    #expect(service.requests.allSatisfy { $0.query == nil && $0.category == nil && $0.limit == 48 })
    #expect(model.exportExplorerSnapshot() == draft)
    #expect(model.orderedSelectedCommunityIds == [selected.communityId])
    #expect(model.knownCommunitiesById[97] != nil)
  }

  @Test("A filtered continuation can be empty, then fail and recover with the original query and opaque cursor")
  func retrySparseFilteredPage() async {
    let service = SetupPageService([
      .init(Array(101...148), cursor: "a"),
      .init([], cursor: "b-2/+"),
      nil,
      .init([149, 149])
    ])
    let model = await explorer(service)
    model.searchQuery = "  野鳥  "
    await model.selectMacroCategory(.scienceNature)
    await model.loadMoreCommunities()
    #expect(model.setupPages.lastPageWasEmpty)
    #expect(model.setupPages.phase == .ready)
    await model.loadMoreCommunities()
    #expect(model.setupPages.phase == .failed)
    #expect(model.searchErrorMessage == nil)
    #expect(model.displayedCommunities.map(\.communityId) == Array(101...148))
    await model.loadMoreCommunities()
    #expect(model.displayedCommunities.map(\.communityId) == Array(101...149))
    #expect(service.requests.map(\.cursor) == [nil, "a", "b-2/+", "b-2/+"])
    #expect(service.requests.allSatisfy { $0.query == "野鳥" && $0.category == "science_nature" })
    #expect(model.setupPages.phase == .exhausted)
    #expect(!model.canAdvanceFromExplorer)
  }

  @Test("A short first direct response still has a continuation. A cycle needs an explicit refresh")
  func shortAndCyclic() async {
    let service = SetupPageService([
      .init([], cursor: "a"), .init([71], cursor: "b"), .init([72], cursor: "a"),
      .init(Array(81...85))
    ])
    let model = await explorer(service)
    model.searchQuery = "é"
    await model.selectSceneFilter(slug: "nature")
    #expect(model.displayedCommunities.isEmpty)
    #expect(model.setupPages.phase == .ready)
    await model.loadMoreCommunities()
    await model.loadMoreCommunities()
    await model.loadMoreCommunities()
    #expect(model.displayedCommunities.map(\.communityId) == [71, 72])
    #expect(model.setupPages.phase == .repeatedCursor)
    #expect(service.requests.count == 3)
    await model.refreshCommunityResults()
    #expect(model.displayedCommunities.map(\.communityId) == Array(81...85))
    #expect(model.setupPages.phase == .exhausted)
    #expect(service.requests.map(\.cursor) == [nil, "a", "b", nil])
    #expect(service.requests.allSatisfy { $0.query == "é" && $0.scene == "nature" })
  }

  @Test("A changed catalog invalidates review without indexing a reused identifier")
  func changedCatalog() async throws {
    let service = SetupPageService([.init([1, 99], version: "replacement")])
    let model = await explorer(service)
    model.toggleCommunity(try #require(model.featuredCommunities.first))
    await model.loadMoreCommunities()
    await model.loadMoreCommunities()
    #expect(service.requests.count == 1)
    #expect(model.catalogNeedsRefresh)
    #expect(model.displayedCommunities.isEmpty)
    #expect(model.knownCommunitiesById[99] == nil)
    #expect(model.selectedCount == 1)
    #expect(!model.canAdvanceFromExplorer)
  }

  @Test("Switching category cancels late results and concurrent taps issue one request")
  func replaceWhileLoading() async {
    let service = SetupPageService([.init([91], cursor: "old"), .init([81], cursor: "new"), .init([82])])
    let model = await explorer(service)
    service.beforeResponse = {
      await Task { @MainActor in
        await model.loadMoreCommunities()
        await model.selectMacroCategory(.scienceNature)
      }.value
    }
    await model.loadMoreCommunities()
    await model.loadMoreCommunities()
    #expect(service.requests.map(\.cursor) == [nil, nil, "new"])
    #expect(model.displayedCommunities.map(\.communityId) == [81, 82])
    #expect(model.knownCommunitiesById[91] == nil)
    #expect(model.setupPages.phase == .exhausted)
  }

  @Test("Dismissal or a revoked viewer cannot publish a late page or advance its cursor")
  func cancelledOrRevoked() async {
    let service = SetupPageService([
      .init([71], cursor: "next"), .init([72]), .init([73]), .init([74])
    ])
    let model = await explorer(service)
    await model.loadMoreCommunities()
    service.beforeResponse = { model.cancelExplorerRequests() }
    await model.loadMoreCommunities()
    #expect(model.setupPages.phase == .ready)
    service.beforeResponse = { service.isCurrent = false }
    await model.loadMoreCommunities { service.isCurrent }
    await model.loadMoreCommunities { service.isCurrent }
    #expect(model.setupPages.phase == .ready)
    #expect(model.knownCommunitiesById[72] == nil)
    #expect(model.knownCommunitiesById[73] == nil)
    #expect(model.displayedCommunities.last?.communityId == 71)
    service.isCurrent = true
    await model.loadMoreCommunities { service.isCurrent }
    #expect(model.displayedCommunities.last?.communityId == 74)
    #expect(service.requests.map(\.cursor) == [nil, "next", "next", "next"])
  }
}

@MainActor
private final class SetupPageService: CatbirdIntelligenceServicing {
  struct Request {
    let query: String?
    let category: String?
    let scene: String?
    let limit: Int
    let cursor: String?
  }

  struct Page {
    let ids: [Int]
    let cursor: String?
    let version: String

    init(_ ids: [Int], cursor: String? = nil, version: String = "one") {
      self.ids = ids
      self.cursor = cursor
      self.version = version
    }
  }

  private var pages: [Page?]
  private(set) var requests: [Request] = []
  var beforeResponse: (@MainActor () async -> Void)?
  var isCurrent = true

  init(_ pages: [Page?]) {
    self.pages = pages
  }

  private func community(_ id: Int) throws -> BlueCatbirdIntelDefs.CommunitySummary {
    try OnboardingIntelligenceTests.makeCommunity(id: id, title: "Synthetic \(id)")
  }

  func fetchSeedFollowDIDs(limit: Int) async -> [String] { [] }

  func getCatalog(
    seedFollowDIDs: [String], query: String?, macroCategory: String?, limit: Int
  ) async throws -> BlueCatbirdOnboardingGetCatalog.Output {
    .init(
      catalogVersion: "one", totalCommunities: 150, scenes: [],
      featuredCommunities: try (1...60).map(community), warmStartCommunities: []
    )
  }

  func listCommunities(
    query: String?, macroCategory: String?, sceneSlug: String?, limit: Int, cursor: String?
  ) async throws -> BlueCatbirdIntelListCommunities.Output {
    requests.append(Request(query: query, category: macroCategory, scene: sceneSlug, limit: limit, cursor: cursor))
    guard !pages.isEmpty else {
      Issue.record("Unexpected extra page request")
      throw URLError(.badServerResponse)
    }
    guard let page = pages.removeFirst() else { throw URLError(.timedOut) }
    let before = beforeResponse
    beforeResponse = nil
    await before?()
    // This test service intentionally delivers replies even after cancellation.
    return .init(
      catalogVersion: page.version, totalCount: 150, cursor: page.cursor, scenes: [],
      communities: try page.ids.map(community)
    )
  }

  func getCommunity(communityId: Int) async throws -> BlueCatbirdIntelGetCommunity.Output {
    throw CatbirdIntelligenceError.serviceUnavailable
  }

  func getCalibrationSwipes(
    selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
    seedFollowDIDs: [String], maxSwipes: Int
  ) async throws -> BlueCatbirdOnboardingGetCalibrationSwipes.Output {
    throw CatbirdIntelligenceError.serviceUnavailable
  }

  func previewTimeline(
    selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
    swipes: [BlueCatbirdOnboardingDefs.CalibrationSwipeAnswer],
    controls: BlueCatbirdOnboardingDefs.BundleControls, limit: Int
  ) async throws -> BlueCatbirdOnboardingPreviewTimeline.Output {
    throw CatbirdIntelligenceError.serviceUnavailable
  }

  func solveBundle(input: BlueCatbirdOnboardingSolveBundle.Input) async throws
    -> BlueCatbirdOnboardingSolveBundle.Output
  {
    Issue.record("Paging should not request suggestions")
    throw CatbirdIntelligenceError.serviceUnavailable
  }

  func hydratePosts(uris: [ATProtocolURI], attributionByURI: [String: PostAttributionMetadata]) async
    -> [HydratedSamplePost]
  {
    []
  }
  func hydrateProfiles(dids: [DID]) async -> [String: HydratedRecommendedProfile] { [:] }
  func hydrateFeeds(recommended: [BlueCatbirdOnboardingDefs.RecommendedFeed]) async -> [HydratedFeedOption] { [] }
  func hydrateStarterPacks(
    recommended: [BlueCatbirdOnboardingDefs.RecommendedStarterPack]
  ) async -> [HydratedStarterPackOption] { [] }

  func searchPopularFeeds(query: String, limit: Int) async -> [HydratedFeedOption] {
    Issue.record("Community search must not request auxiliary feed matches")
    return []
  }

  func commitLineup(
    followDIDs: [String], originalsOnlyDIDs: Set<String>, pinnedFeedURIs: [String]
  ) async throws -> OnboardingCommitReceipt {
    Issue.record("Paging must never apply account changes")
    throw CatbirdIntelligenceError.serviceUnavailable
  }
}
