import Foundation
import Testing

@testable import Catbird

@Suite("Setup previews and restored drafts use one catalog")
@MainActor
struct CommunitySetupCatalogTests {
  private typealias Service = OnboardingIntelligenceTests.MockIntelligenceService
  private let viewer = "did:plc:setupviewer"

  private func draft() -> OnboardingManager.ExplorerSelectionSnapshot {
    var snapshot = OnboardingManager.ExplorerSelectionSnapshot(
      communities: [.init(communityId: 497, weight: 2), .init(communityId: 3109, weight: 1)],
      topicLensSlugs: ["topic-chickens-homestead"], customTopics: ["Birds"],
      pinnedDIDs: ["did:plc:synthmember"])
    snapshot.catalogVersion = "old"
    return snapshot
  }

  @Test("A directly opened or related preview invalidates an old selection and requires a fresh choice")
  func stalePreview() async throws {
    for target in [2421, 3109] {
      let service = Service()
      service.catalogVersion = "old"
      let model = SceneOnboardingViewModel(service: service)
      await model.loadInitialCatalog()
      model.toggleCommunity(try #require(model.featuredCommunities.first))
      let id = CommunityIdentity(viewerDID: viewer, catalogVersion: "old", communityID: target)
      let detail = CommunityDetailModel(id: id, service: service)
      model.rejectStalePreview(id, viewerDID: "did:plc:different")
      #expect(model.canAdvanceFromExplorer)
      await detail.load { model.rejectStalePreview($0, viewerDID: viewer) }
      #expect(detail.phase == .stale)
      #expect(model.catalogNeedsRefresh)
      #expect(model.orderedSelectedCommunityIds.isEmpty)
      #expect(model.displayedCommunities.isEmpty)
      #expect(!model.canAdvanceFromExplorer)
      await model.advanceFromExplorerToSetup()
      #expect(service.lastSolveInput == nil)

      service.catalogVersion = service.solveVersion
      await model.reloadInitialCatalog()
      #expect(!model.catalogNeedsRefresh)
      #expect(!model.canAdvanceFromExplorer)
      model.toggleCommunity(try #require(model.featuredCommunities.first))
      model.rejectStalePreview(id, viewerDID: viewer)
      #expect(model.canAdvanceFromExplorer)
      #expect(service.writes == 0)
    }
  }

  @Test("A missing preview leaves the current selection intact")
  func missingPreview() async throws {
    let model = SceneOnboardingViewModel(service: Service())
    await model.loadInitialCatalog()
    model.toggleCommunity(try #require(model.featuredCommunities.first))
    let id = CommunityIdentity(viewerDID: viewer, catalogVersion: model.catalogVersion, communityID: 3109)
    let detail = CommunityDetailModel(
      id: id, store: .init(), fetch: { _ in throw CommunityResolutionError.notFound })
    await detail.load { model.rejectStalePreview($0, viewerDID: viewer) }
    #expect(detail.phase == .missing)
    #expect(model.canAdvanceFromExplorer)
  }

  @Test("An uncached pick from a new generation prevents the cached pick and pins from being restored")
  func staleRestoration() async {
    let service = Service()
    service.catalogVersion = "old"
    let model = SceneOnboardingViewModel(service: service)
    await model.loadInitialCatalog()
    #expect(model.knownCommunitiesById[497] != nil)
    await model.restoreExplorerSnapshot(draft())
    #expect(model.catalogNeedsRefresh)
    #expect(model.knownCommunitiesById[3109] == nil)
    #expect(model.orderedSelectedCommunityIds.isEmpty)
    #expect(model.pinnedDIDs.isEmpty)
    #expect(model.selectedTopicFeedURIs.isEmpty)
    #expect(model.customTopics.isEmpty)
    #expect(!model.canAdvanceFromExplorer)
    await model.advanceFromExplorerToSetup()
    #expect(service.lastSolveInput == nil)
    #expect(service.writes == 0)
  }

  @Test("A response after the draft was reset cannot invalidate the new session")
  func resetWhileRestoring() async {
    let service = Service()
    service.catalogVersion = "old"
    let model = SceneOnboardingViewModel(service: service)
    await model.loadInitialCatalog()
    service.detailStarted = { [weak model] in await model?.resetSession() }
    await model.restoreExplorerSnapshot(draft())
    #expect(!model.catalogNeedsRefresh)
    #expect(model.errorBannerMessage == nil)
    #expect(!model.displayedCommunities.isEmpty)
    #expect(!model.canAdvanceFromExplorer)
    #expect(service.writes == 0)
  }
}
