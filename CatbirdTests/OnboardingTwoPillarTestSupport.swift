import Foundation
import Petrel
import PetrelCatbird

@testable import Catbird

@MainActor
final class StubWarmIntelService: @unchecked Sendable, CatbirdIntelligenceServicing {
  func fetchSeedFollowDIDs(limit: Int) async -> [String] {
    (0..<24).map { "did:plc:synthseed\($0)" }
  }

  func getCatalog(
    seedFollowDIDs: [String],
    query: String?,
    macroCategory: String?,
    limit: Int
  ) async throws -> BlueCatbirdOnboardingGetCatalog.Output {
    let postURI = try ATProtocolURI(uriString: "at://did:plc:synth1/app.bsky.feed.post/3l1")
    let did = try DID(didString: "did:plc:synth1")
    let swiftCommunity = BlueCatbirdIntelDefs.CommunitySummary(
      communityId: 101,
      title: "Swift & Apple Craft",
      description: "Native iOS & macOS engineering.",
      sceneId: 1,
      sceneSlug: "swift_apple",
      sceneTitle: "Apple Craft",
      macroCategory: "software_ai_tech",
      symbolName: "swift",
      eligibleCount: 50,
      postCoherenceBps: 8200,
      socialCoherenceBps: 7900,
      curatedListTags: ["swiftui"],
      neighborCommunityIds: [202],
      samplePostUris: [postURI],
      sampleAccountDids: [did],
      feedGeneratorUris: [],
      starterPackUris: []
    )
    let newsCommunity = BlueCatbirdIntelDefs.CommunitySummary(
      communityId: 202,
      title: "Cable News & Dunks",
      description: "Hot takes and quote piles.",
      sceneId: 2,
      sceneSlug: "news_dunks",
      sceneTitle: "News & Dunks",
      macroCategory: "news_politics",
      symbolName: "newspaper",
      eligibleCount: 40,
      postCoherenceBps: 6100,
      socialCoherenceBps: 5900,
      curatedListTags: [],
      neighborCommunityIds: [101],
      samplePostUris: [postURI],
      sampleAccountDids: [did],
      feedGeneratorUris: [],
      starterPackUris: []
    )
    return .init(
      catalogVersion: "v4_synth",
      totalCommunities: 1016,
      scenes: [],
      featuredCommunities: [swiftCommunity, newsCommunity],
      warmStartCommunities: [swiftCommunity, newsCommunity]
    )
  }

  func listCommunities(
    query: String?,
    macroCategory: String?,
    sceneSlug: String?,
    limit: Int,
    cursor: String?
  ) async throws -> BlueCatbirdIntelListCommunities.Output {
    .init(catalogVersion: "v4_synth", totalCount: 0, cursor: nil, scenes: [], communities: [])
  }

  func getCommunity(communityId: Int) async throws -> BlueCatbirdIntelGetCommunity.Output {
    throw CatbirdIntelligenceError.serviceUnavailable
  }

  func getCalibrationSwipes(
    selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
    seedFollowDIDs: [String],
    maxSwipes: Int
  ) async throws -> BlueCatbirdOnboardingGetCalibrationSwipes.Output {
    let uriA = try ATProtocolURI(uriString: "at://did:plc:syntha/app.bsky.feed.post/3la")
    let uriB = try ATProtocolURI(uriString: "at://did:plc:synthb/app.bsky.feed.post/3lb")
    let cards = (0..<5).map { idx in
      BlueCatbirdOnboardingDefs.CalibrationSwipeCard(
        swipeId: "duel_\(idx)",
        step: idx + 1,
        kind: "subscene_split",
        prompt: "Comparison \(idx)",
        optionA: .init(communityId: 101, title: "A", subtitle: "Sub A", sceneTitle: "S", samplePostUris: [uriA]),
        optionB: .init(communityId: 202, title: "B", subtitle: "Sub B", sceneTitle: "S", samplePostUris: [uriB])
      )
    }
    return .init(catalogVersion: "v4_synth", swipes: cards)
  }

  func previewTimeline(
    selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
    swipes: [BlueCatbirdOnboardingDefs.CalibrationSwipeAnswer],
    controls: BlueCatbirdOnboardingDefs.BundleControls,
    limit: Int
  ) async throws -> BlueCatbirdOnboardingPreviewTimeline.Output {
    .init(catalogVersion: "v4_synth", items: [], estimatedDailyPosts: 54)
  }

  func solveBundle(
    input: BlueCatbirdOnboardingSolveBundle.Input
  ) async throws -> BlueCatbirdOnboardingSolveBundle.Output {
    throw CatbirdIntelligenceError.serviceUnavailable
  }

  func hydratePosts(
    uris: [ATProtocolURI],
    attributionByURI: [String: PostAttributionMetadata]
  ) async -> [HydratedSamplePost] { [] }

  func hydrateProfiles(dids: [DID]) async -> [String: HydratedRecommendedProfile] { [:] }

  func hydrateFeeds(
    recommended: [BlueCatbirdOnboardingDefs.RecommendedFeed]
  ) async -> [HydratedFeedOption] { [] }

  func hydrateStarterPacks(
    recommended: [BlueCatbirdOnboardingDefs.RecommendedStarterPack]
  ) async -> [HydratedStarterPackOption] { [] }

  func commitLineup(
    followDIDs: [String],
    originalsOnlyDIDs: Set<String>,
    pinnedFeedURIs: [String]
  ) async throws -> OnboardingCommitReceipt {
    .init(
      followedCount: followDIDs.count,
      batchCount: 1,
      originalsOnlyCount: originalsOnlyDIDs.count,
      pinnedFeedsCount: 0
    )
  }
}
