import PetrelCatbird
import Testing
@testable import Catbird

@Suite("Community catalog recovery")
@MainActor
struct CommunityCatalogRecoveryTests {
  typealias Service = OnboardingIntelligenceTests.MockIntelligenceService

  @Test("Welcome reloads once and never transfers choices to a reused community ID")
  func welcomeSearchMismatch() async throws {
    let service = Service()
    let model = SceneOnboardingViewModel(service: service)
    let seeds = ["did:plc:synthseed"]
    service.liveMode = true
    await model.loadInitialCatalog(using: seeds)
    let old = try #require(model.featuredCommunities.first)
    model.toggleHeartBoost(for: old)
    model.togglePinAuthor(did: "did:plc:synthmember")
    let draft = model.exportExplorerSnapshot()
    service.searchVersion = "new"
    await OnboardingIntelligenceTests.search(model, "Swift")
    #expect(model.catalogNeedsRefresh)
    #expect(!model.canAdvanceFromExplorer)
    #expect(model.displayedCommunities.isEmpty)
    #expect(model.selectedCount == 1)
    await model.performSearchNow()
    await model.advanceFromExplorerToSetup()
    #expect(service.searchQueries == ["Swift"])
    #expect(service.lastSolveInput == nil)

    service.liveMode = false
    service.catalogVersion = "new"
    service.catalogTitle = "A different community"
    await model.reloadInitialCatalog()
    #expect(!model.catalogNeedsRefresh)
    #expect(model.catalogVersion == "new")
    #expect(model.knownCommunitiesById[old.communityId]?.title == "A different community")
    #expect(!model.isLiveEngine)
    #expect(model.searchQuery.isEmpty)
    #expect(model.selectionWeights.isEmpty)
    #expect(model.pinnedDIDs.isEmpty)
    await model.restoreExplorerSnapshot(draft)
    #expect(!model.canAdvanceFromExplorer)
    #expect(service.catalogRequests == [seeds, seeds])
    #expect(service.seedRequests.isEmpty)
    #expect(service.writes == 0)
  }

  @Test("A related search on a different version invalidates the direct results")
  func expandedSearchMismatch() async {
    let service = Service()
    let model = SceneOnboardingViewModel(service: service)
    await model.loadInitialCatalog()
    model.queryExpander = { _ in ["Indie"] }
    service.searchStarted = { [weak service] _ in service?.searchVersion = "new" }
    await OnboardingIntelligenceTests.search(model, "Swift")
    #expect(service.searchQueries == ["Swift", "Indie"])
    #expect(model.catalogNeedsRefresh)
    #expect(model.displayedCommunities.isEmpty)
    #expect(!model.isSearching)
    #expect(service.writes == 0)
  }

  @Test("Settings can dismiss setup, retry a failed reload and explicitly choose again")
  func settingsSolveMismatch() async throws {
    let service = Service()
    let model = SceneOnboardingViewModel(service: service, mode: .tuneExistingFeed, initialInterests: ["books"])
    await model.startEntry(.explorer)
    model.toggleCommunity(try #require(model.featuredCommunities.first))
    service.solveVersion = "new"
    await model.advanceFromExplorerToSetup()
    #expect(model.currentBeat == .lineup)
    #expect(model.catalogNeedsRefresh)
    #expect(model.setupOptions(for: "did:plc:synthviewer") == nil)
    service.lastSolveInput = nil
    await model.solveStartingLineup()
    #expect(service.lastSolveInput == nil)
    model.closeSetup()
    model.closeSetup()
    #expect(model.catalogNeedsRefresh)
    #expect(!model.canAdvanceFromExplorer)
    service.shouldThrowUnavailable = true
    await model.reloadInitialCatalog()
    model.closeSetup()
    #expect(model.errorBannerMessage != nil)
    #expect(model.catalogVersion.isEmpty)
    #expect(model.totalCommunitiesCount == 0)
    #expect(model.scenes.isEmpty && model.knownCommunitiesById.isEmpty)
    #expect(model.featuredCommunities.isEmpty && model.warmStartCommunities.isEmpty)
    #expect(model.selectedCount == 0)
    service.shouldThrowUnavailable = false
    await model.reloadInitialCatalog()
    #expect(model.catalogNeedsRefresh)
    #expect(model.catalogVersion.isEmpty)
    service.catalogVersion = "new"
    await model.reloadInitialCatalog()
    #expect(!model.catalogNeedsRefresh)
    #expect(model.currentBeat == .explorer)
    #expect(!model.canAdvanceFromExplorer)
    #expect(!model.hasInterestChanges)
    #expect(service.seedRequests.count == 1)
    #expect(service.lastSolveInput == nil)
    model.toggleCommunity(try #require(model.featuredCommunities.first))
    await model.advanceFromExplorerToSetup()
    #expect(model.setupOptions(for: "did:plc:synthviewer") != nil)
    #expect(service.writes == 0)
  }

  @Test("A late search and concurrent retries cannot replace the new catalog")
  func delayedSearch() async throws {
    let service = Service()
    let model = SceneOnboardingViewModel(service: service)
    await model.loadInitialCatalog(using: [])
    model.toggleCommunity(try #require(model.featuredCommunities.first))
    service.solveVersion = "next"
    service.searchStarted = { [weak model, weak service] _ in
      guard let model, let service else { return }
      // The Continue button runs independently of the search it cancels.
      // Hold the old response until both reload attempts have finished.
      await Task { @MainActor in
        await model.advanceFromExplorerToSetup()
        #expect(model.catalogNeedsRefresh)
        service.catalogVersion = "next"
        service.catalogStarted = { [weak model] in await model?.reloadInitialCatalog() }
        await model.reloadInitialCatalog()
      }.value
      #expect(Task.isCancelled)
      #expect(model.catalogVersion == "next")
    }
    await OnboardingIntelligenceTests.search(model, "Swift")
    #expect(service.searchQueries == ["Swift"])
    #expect(model.catalogVersion == "next")
    #expect(!model.catalogNeedsRefresh)
    #expect(!model.isSearching)
    #expect(!model.isLoadingCatalog)
    #expect(model.displayedCommunities.count == 2)
    #expect(service.catalogRequests.count == 2)
    #expect(service.seedRequests.isEmpty)
    #expect(service.writes == 0)
  }

  @Test("A viewer change before or during reload cannot install a catalog")
  func changedViewer() async throws {
    let service = Service()
    let model = SceneOnboardingViewModel(service: service)
    await model.loadInitialCatalog()
    service.searchVersion = "new"
    await OnboardingIntelligenceTests.search(model, "Swift")
    service.catalogVersion = "new"
    await model.reloadInitialCatalog { false }
    #expect(service.catalogRequests.count == 1)
    var current = true
    service.catalogStarted = { current = false }
    await model.reloadInitialCatalog { current }
    #expect(model.catalogVersion.isEmpty)
    #expect(model.catalogNeedsRefresh)
    #expect(model.displayedCommunities.isEmpty)
    #expect(service.catalogRequests.count == 2)
    #expect(service.writes == 0)
  }

  @Test("Transport failures keep the original choices and allow the same request to retry")
  func transientFailure() async throws {
    let service = Service()
    let model = SceneOnboardingViewModel(service: service)
    await model.loadInitialCatalog()
    model.toggleCommunity(try #require(model.featuredCommunities.first))
    service.failSearch = true
    await OnboardingIntelligenceTests.search(model, "Swift")
    #expect(!model.catalogNeedsRefresh)
    #expect(model.canAdvanceFromExplorer)
    service.failSolve = true
    await model.advanceFromExplorerToSetup()
    #expect(!model.catalogNeedsRefresh)
    #expect(model.selectedCount == 1)
    service.failSolve = false
    await model.solveStartingLineup()
    #expect(model.hasPreparedSetup)
    #expect(service.catalogRequests.count == 1)
    #expect(service.writes == 0)
  }
}
