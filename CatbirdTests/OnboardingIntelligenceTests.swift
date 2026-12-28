import CryptoKit
import Foundation
import Observation
import Petrel
import PetrelCatbird
import SwiftData
import Synchronization
import Testing
@testable import Catbird

@Suite("Community Intelligence Onboarding & Per-Author Repost Tamer")
struct OnboardingIntelligenceTests {
  // MARK: - Synthetic Builders (Zero PII)

  private static func makeScene(
    id: Int = 10,
    slug: String = "swift_apple",
    title: String = "iOS & Apple Craft",
    category: String = "software_ai_tech"
  ) -> BlueCatbirdIntelDefs.SceneGroup {
    BlueCatbirdIntelDefs.SceneGroup(
      sceneId: id,
      sceneSlug: slug,
      sceneTitle: title,
      macroCategory: category,
      symbolName: "swift",
      cardCount: 2,
      totalEligibleAccounts: 80,
      topCommunityIds: [497, 2421]
    )
  }

  static func makeCommunity(
    id: Int,
    title: String,
    sceneSlug: String = "swift_apple",
    category: String = "software_ai_tech",
    alreadyFollowingCount: Int? = nil,
    sampleAccountDids: [String]? = nil,
    feedGeneratorUris: [String] = []
  ) throws -> BlueCatbirdIntelDefs.CommunitySummary {
    let postURI = try ATProtocolURI(uriString: "at://did:plc:synthauthor\(id)/app.bsky.feed.post/3lsynth\(id)")
    let sampleDIDs = try (sampleAccountDids ?? ["did:plc:synthauthor\(id)"]).map { try DID(didString: $0) }
    return BlueCatbirdIntelDefs.CommunitySummary(
      communityId: id,
      title: title,
      description: "Synthetic test community \(title).",
      sceneId: 10,
      sceneSlug: sceneSlug,
      sceneTitle: "iOS & Apple Craft",
      macroCategory: category,
      symbolName: "swift",
      eligibleCount: 42,
      postCoherenceBps: 7100,
      socialCoherenceBps: 6800,
      curatedListTags: ["swiftui", "indiedev"],
      neighborCommunityIds: [2421],
      samplePostUris: [postURI],
      sampleAccountDids: sampleDIDs,
      feedGeneratorUris: try feedGeneratorUris.map { try ATProtocolURI(uriString: $0) },
      starterPackUris: [],
      alreadyFollowingCount: alreadyFollowingCount
    )
  }

  static let chickensFeedURI = OnboardingFirstPartyFeeds.uri(forSlug: "topic-chickens-homestead")
  static let cozyTVFeedURI = OnboardingFirstPartyFeeds.uri(forSlug: "topic-cozy-tv")
  static let cookingFeedURI = OnboardingFirstPartyFeeds.uri(forSlug: "topic-home-cooking")

  /// Catalog groups for everyday interests, each carrying the topic feed the catalog attaches.
  static func everydayCommunities() throws -> [BlueCatbirdIntelDefs.CommunitySummary] {
    [
      try makeCommunity(
        id: 90004,
        title: "Backyard chickens and poultry keepers",
        sceneSlug: "home-garden-homestead",
        category: "cities_craft_food",
        feedGeneratorUris: [chickensFeedURI, OnboardingFirstPartyFeeds.discoverFeedURI]
      ),
      try makeCommunity(
        id: 90012,
        title: "Hallmark and holiday movie fans",
        sceneSlug: "cozy-tv-holiday-movies",
        category: "film_tv_anime",
        feedGeneratorUris: [cozyTVFeedURI]
      ),
      try makeCommunity(
        id: 90009,
        title: "Home cooks and family recipes",
        sceneSlug: "kitchen-crafts",
        category: "cities_craft_food",
        feedGeneratorUris: [cookingFeedURI, "at://did:plc:someoneelse/app.bsky.feed.generator/recipes"]
      )
    ]
  }

  /// A view model on the mock service that knows the everyday groups and never runs the
  /// on-device model.
  @MainActor
  static func everydayViewModel(
    _ service: MockIntelligenceService? = nil,
    mode: SceneOnboardingViewModel.ExperienceMode = .newAccountOnboarding
  ) throws -> SceneOnboardingViewModel {
    let mock = service ?? MockIntelligenceService()
    mock.extraCommunities = try everydayCommunities()
    let vm = SceneOnboardingViewModel(service: mock, mode: mode)
    vm.queryExpander = { _ in [] }
    return vm
  }

  @MainActor
  static func search(_ vm: SceneOnboardingViewModel, _ query: String) async {
    vm.searchQuery = query
    await vm.performSearchNow()
  }

  @MainActor
  final class MockIntelligenceService: @unchecked Sendable, CatbirdIntelligenceServicing {
    var shouldThrowUnavailable = false
    var failSearch = false
    var failSolve = false
    var solveVersion = "s17_rev6_synth"
    var catalogVersion = "s17_rev6_synth"
    var catalogTitle = "iOS & SwiftUI Builders"
    var catalogRequests: [[String]] = []
    var catalogStarted: (@MainActor () async -> Void)?
    var searchVersion: String?
    var searchStarted: (@MainActor (String?) async -> Void)?
    var solveStarted: (@MainActor () -> Void)?
    var detailStarted: (@MainActor () async -> Void)?
    var seedRequests: [Int] = []
    var missingDIDs: Set<String> = []
    var omitFeeds = false
    var comparisonRequests = 0
    var previewRequests = 0
    var writes = 0
    /// More groups listCommunities can return, after the two built-in ones.
    var extraCommunities: [BlueCatbirdIntelDefs.CommunitySummary] = []
    /// Every listCommunities query, in order.
    var searchQueries: [String] = []
    /// Answers like a live server that personalizes communities for the viewer.
    var liveMode = false
    /// Accounts hydrateProfiles reports as already followed by the viewer.
    var followedDIDs: Set<String> = []
    /// Accounts hydrateProfiles reports as blocked or muted.
    var blockedDIDs: Set<String> = []
    /// Scene per follow DID; a follow not listed here belongs to scene 497.
    var sceneByFollowDID: [String: (id: Int, title: String)] = [:]
    /// Alternates the solve returns in its bench, in order.
    var benchFollows: [(did: String, communityId: Int, title: String)] = []
    /// What the solve reports for followed accounts in the chosen scenes; nil leaves the field out.
    var alreadyFollowingInScenes: Int?
    var seedFollows: [String] = ["did:plc:synthseed1"]
    var lastSearchQuery: String?
    var lastMacroCategory: String?
    var lastSolveInput: BlueCatbirdOnboardingSolveBundle.Input?
    var committedFollows: [String] = []
    var committedOriginalsOnly: Set<String> = []
    var committedPinnedFeeds: [String] = []
    /// The ordered members getCommunity returns, with their tiers; empty returns one member.
    var peekMembers: [(did: String, tier: String?)] = []
    /// The sample accounts getCommunity puts on the community it returns; nil keeps the default.
    var peekSampleAccountDids: [String]?
    /// Every hydrateProfiles call, in order, as the DIDs it asked for.
    var hydrateCalls: [[String]] = []

    func fetchSeedFollowDIDs(limit: Int) async -> [String] {
      seedRequests.append(limit)
      return seedFollows
    }

    func getCatalog(
      seedFollowDIDs: [String],
      query: String?,
      macroCategory: String?,
      limit: Int
    ) async throws -> BlueCatbirdOnboardingGetCatalog.Output {
      catalogRequests.append(seedFollowDIDs)
      await catalogStarted?()
      if shouldThrowUnavailable {
        throw CatbirdIntelligenceError.serviceUnavailable
      }
      let c1 = try OnboardingIntelligenceTests.makeCommunity(
        id: 497,
        title: catalogTitle,
        alreadyFollowingCount: liveMode ? 2 : nil
      )
      let c2 = try OnboardingIntelligenceTests.makeCommunity(
        id: 2421,
        title: "Indie Game Makers",
        sceneSlug: "indie_games",
        category: "games_interactive",
        alreadyFollowingCount: liveMode ? 0 : nil
      )
      let warm = seedFollowDIDs.isEmpty ? [] : [c1]
      return BlueCatbirdOnboardingGetCatalog.Output(
        catalogVersion: catalogVersion,
        totalCommunities: 1016,
        scenes: [OnboardingIntelligenceTests.makeScene()],
        featuredCommunities: [c1, c2],
        warmStartCommunities: warm
      )
    }

    func listCommunities(
      query: String?,
      macroCategory: String?,
      sceneSlug: String?,
      limit: Int,
      cursor: String?
    ) async throws -> BlueCatbirdIntelListCommunities.Output {
      if failSearch { throw CatbirdIntelligenceError.serviceUnavailable }
      let version = searchVersion ?? catalogVersion
      await searchStarted?(query)
      lastSearchQuery = query
      if let query { searchQueries.append(query) }
      lastMacroCategory = macroCategory
      let c1 = try OnboardingIntelligenceTests.makeCommunity(
        id: 497,
        title: "iOS & SwiftUI Builders",
        alreadyFollowingCount: liveMode ? 2 : nil
      )
      let c2 = try OnboardingIntelligenceTests.makeCommunity(
        id: 2421,
        title: "Indie Game Makers",
        sceneSlug: "indie_games",
        category: "games_interactive",
        alreadyFollowingCount: liveMode ? 0 : nil
      )
      let filtered = ([c1, c2] + extraCommunities).filter { item in
        if let macroCategory, item.macroCategory != macroCategory { return false }
        if let query, !query.isEmpty {
          return item.title.localizedCaseInsensitiveContains(query)
        }
        return true
      }
      return BlueCatbirdIntelListCommunities.Output(
        catalogVersion: version,
        totalCount: filtered.count,
        cursor: nil,
        scenes: [OnboardingIntelligenceTests.makeScene()],
        communities: filtered
      )
    }

    func getCommunity(communityId: Int) async throws -> BlueCatbirdIntelGetCommunity.Output {
      await detailStarted?()
      let comm = try OnboardingIntelligenceTests.makeCommunity(
        id: communityId,
        title: "iOS & SwiftUI Builders",
        alreadyFollowingCount: liveMode ? 2 : nil,
        sampleAccountDids: peekSampleAccountDids
      )
      let memberDID = try DID(didString: "did:plc:synthmember1")
      let postURI = try ATProtocolURI(uriString: "at://did:plc:synthmember1/app.bsky.feed.post/3lpeek1")
      let members: [BlueCatbirdIntelDefs.CommunityMemberRef]
      if peekMembers.isEmpty {
        members = [
          BlueCatbirdIntelDefs.CommunityMemberRef(
            did: memberDID,
            role: "anchor_creator",
            recommendedMode: "follow_all",
            whyPicked: "Trusted voice in iOS & SwiftUI Builders",
            rankScoreBps: 9200,
            repostShareBps: 800,
            mediaShareBps: 3000,
            estimatedPostsPerWeek: 10,
            samplePostUri: postURI
          )
        ]
      } else {
        members = try peekMembers.map { member in
          BlueCatbirdIntelDefs.CommunityMemberRef(
            did: try DID(didString: member.did),
            role: "community_member",
            recommendedMode: "follow_all",
            whyPicked: "Posts often in iOS & SwiftUI Builders",
            rankScoreBps: 5000,
            repostShareBps: 1000,
            mediaShareBps: 2000,
            estimatedPostsPerWeek: 5,
            tier: member.tier
          )
        }
      }
      return BlueCatbirdIntelGetCommunity.Output(
        catalogVersion: "s17_rev6_synth",
        community: comm,
        members: members,
        samplePosts: [
          BlueCatbirdIntelDefs.PostSkeletonItem(
            post: postURI,
            communityId: communityId,
            communityTitle: comm.title,
            authorRole: "anchor_creator"
          )
        ],
        neighborCommunities: [],
        defaultLineupCount: liveMode ? 6 : nil,
        boostedLineupCount: liveMode ? 12 : nil
      )
    }

    func getCalibrationSwipes(
      selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
      seedFollowDIDs: [String], maxSwipes: Int
    ) async throws -> BlueCatbirdOnboardingGetCalibrationSwipes.Output {
      comparisonRequests += 1
      let uriA = try ATProtocolURI(uriString: "at://did:plc:synthduela/app.bsky.feed.post/3lduela")
      let uriB = try ATProtocolURI(uriString: "at://did:plc:synthduelb/app.bsky.feed.post/3lduelb")
      let card = BlueCatbirdOnboardingDefs.CalibrationSwipeCard(
        swipeId: "duel_swift_497_vs_0",
        step: 1,
        kind: "ambiguity_split",
        prompt: "Which kind of Swift posts belong in your daily feed?",
        optionA: .init(
          communityId: 497,
          title: "iOS & SwiftUI Builders",
          subtitle: "Apple platform code, Xcode tips, and native UI craft.",
          sceneTitle: "iOS & Apple Craft",
          samplePostUris: [uriA]
        ),
        optionB: .init(
          communityId: 900,
          title: "Pop Tour & Lyric Fandom",
          subtitle: "Concert livestreams and album release threads.",
          sceneTitle: "Pop Fandom",
          samplePostUris: [uriB]
        )
      )
      return BlueCatbirdOnboardingGetCalibrationSwipes.Output(catalogVersion: "s17_rev6_synth", swipes: [card])
    }

    func previewTimeline(
      selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
      swipes: [BlueCatbirdOnboardingDefs.CalibrationSwipeAnswer],
      controls: BlueCatbirdOnboardingDefs.BundleControls,
      limit: Int
    ) async throws -> BlueCatbirdOnboardingPreviewTimeline.Output {
      previewRequests += 1
      let uri = try ATProtocolURI(uriString: "at://did:plc:synthpreview1/app.bsky.feed.post/3lprev1")
      let daily = controls.pace == .value_calm ? 22 : (controls.pace == .value_lively ? 88 : 46)
      return BlueCatbirdOnboardingPreviewTimeline.Output(
        catalogVersion: "s17_rev6_synth",
        items: [
          BlueCatbirdIntelDefs.PostSkeletonItem(
            post: uri,
            communityId: 497,
            communityTitle: "iOS & SwiftUI Builders",
            authorRole: "visual_maker"
          )
        ],
        estimatedDailyPosts: daily
      )
    }

    func solveBundle(
      input: BlueCatbirdOnboardingSolveBundle.Input
    ) async throws -> BlueCatbirdOnboardingSolveBundle.Output {
      lastSolveInput = input
      solveStarted?()
      if failSolve { throw CatbirdIntelligenceError.serviceUnavailable }
      let excludedSet = Set((input.excludedDids ?? []).map { $0.didString() })

      let candidates: [(String, String, String, Bool, Int)] = [
        ("did:plc:synthanchor1", "anchor_creator", "follow_all", false, 10),
        ("did:plc:synthmaker1", "visual_maker", "follow_all", false, 14),
        ("did:plc:synthconvo1", "conversationalist", "follow_all", false, 18),
        ("did:plc:synthcurator1", "scene_curator", "originals_only", true, 28),
        ("did:plc:synthbackup1", "visual_maker", "follow_all", false, 12)
      ]

      var follows: [BlueCatbirdOnboardingDefs.RecommendedFollow] = []
      for (didStr, role, mode, hideRT, perWeek) in candidates where !excludedSet.contains(didStr) {
        let did = try DID(didString: didStr)
        let effectiveHideRT = (input.controls?.originalsOnlyForHeavyReposters ?? true) && hideRT
        let scene = sceneByFollowDID[didStr]
        follows.append(
          BlueCatbirdOnboardingDefs.RecommendedFollow(
            did: did,
            communityId: scene?.id ?? 497,
            communityTitle: scene?.title ?? "iOS & SwiftUI Builders",
            role: role,
            deliveryMode: effectiveHideRT ? "originals_only" : mode,
            hideReposts: effectiveHideRT,
            whyPicked: "Selected for \(role) balance",
            estimatedPostsPerWeek: perWeek,
            samplePostUri: nil
          )
        )
      }

      let bench = try benchFollows.map { entry in
        try BlueCatbirdOnboardingDefs.RecommendedFollow(
          did: DID(didString: entry.did),
          communityId: entry.communityId,
          communityTitle: entry.title,
          role: "visual_maker",
          deliveryMode: "follow_all",
          hideReposts: false,
          whyPicked: "Next in line for this scene",
          estimatedPostsPerWeek: 9,
          samplePostUri: nil
        )
      }

      let feedURI = try ATProtocolURI(uriString: "at://did:plc:synthfeedgen/app.bsky.feed.generator/swiftui")
      let neighbor = try OnboardingIntelligenceTests.makeCommunity(
        id: 3109,
        title: "macOS App Craft"
      )
      return BlueCatbirdOnboardingSolveBundle.Output(
        sessionId: "sess_synth_1",
        catalogVersion: solveVersion,
        solveMs: 4,
        summary: .init(
          totalFollows: follows.count,
          anchorCount: 1,
          makerCount: 2,
          conversationalCount: 1,
          curatorCount: 1,
          originalsOnlyCount: follows.filter(\.hideReposts).count,
          estimatedDailyPosts: 11,
          coveredCommunities: 1
        ),
        follows: follows,
        feeds: [
          .init(uri: feedURI, communityId: 497, communityTitle: "iOS & SwiftUI Builders")
        ],
        starterPacks: [],
        harmoniousNeighbors: [neighbor],
        bench: bench.isEmpty ? nil : bench,
        alreadyFollowingInScenes: alreadyFollowingInScenes
      )
    }

    func hydratePosts(
      uris: [ATProtocolURI],
      attributionByURI: [String: PostAttributionMetadata]
    ) async -> [HydratedSamplePost] {
      uris.map { uri in
        let key = uri.uriString()
        let attr = attributionByURI[key]
        return HydratedSamplePost(
          uri: key,
          authorDID: "did:plc:synthpreview1",
          authorHandle: "synthmaker.example",
          authorDisplayName: "Synth Maker",
          text: "Shipped a smooth Liquid Glass sheet transition in SwiftUI today.",
          likeCount: 48,
          repostCount: 6,
          replyCount: 5,
          communityId: attr?.communityId,
          communityTitle: attr?.communityTitle,
          authorRole: attr?.authorRole
        )
      }
    }

    func hydrateProfiles(dids: [DID]) async -> [String: HydratedRecommendedProfile] {
      hydrateCalls.append(dids.map { $0.didString() })
      var out: [String: HydratedRecommendedProfile] = [:]
      for did in dids {
        let key = did.didString()
        guard !missingDIDs.contains(key) else { continue }
        out[key] = HydratedRecommendedProfile(
          did: key,
          handle: "\(key.suffix(8)).example",
          displayName: "Creator \(key.suffix(6))",
          bio: "Building thoughtful apps and sharing notes.",
          alreadyFollowing: followedDIDs.contains(key),
          isBlockedOrMuted: blockedDIDs.contains(key)
        )
      }
      return out
    }

    func hydrateFeeds(
      recommended: [BlueCatbirdOnboardingDefs.RecommendedFeed]
    ) async -> [HydratedFeedOption] {
      if omitFeeds { return [] }
      return recommended.map { item in
        if let builtIn = OnboardingFirstPartyFeeds.builtInHydratedFeed(
          for: item.uri.uriString(),
          preferredCommunityTitle: item.communityTitle
        ) {
          return builtIn
        }
        return HydratedFeedOption(
          uri: item.uri.uriString(),
          displayName: "SwiftUI Craft Feed",
          creatorHandle: "synthfeed.example",
          description: "Curated SwiftUI posts.",
          likeCount: 320,
          communityTitle: item.communityTitle
        )
      }
    }

    func hydrateStarterPacks(
      recommended: [BlueCatbirdOnboardingDefs.RecommendedStarterPack]
    ) async -> [HydratedStarterPackOption] {
      []
    }

    func commitLineup(
      followDIDs: [String],
      originalsOnlyDIDs: Set<String>,
      pinnedFeedURIs: [String]
    ) async throws -> OnboardingCommitReceipt {
      writes += 1
      committedFollows = followDIDs
      committedOriginalsOnly = originalsOnlyDIDs
      committedPinnedFeeds = pinnedFeedURIs
      let batches = followDIDs.isEmpty ? 0 : (followDIDs.count + 24) / 25
      return OnboardingCommitReceipt(
        followedCount: followDIDs.count,
        batchCount: batches,
        originalsOnlyCount: originalsOnlyDIDs.count,
        pinnedFeedsCount: pinnedFeedURIs.count
      )
    }
  }

  // MARK: - Tests

  @Test("Unavailable communities allow retry without any account changes")
  @MainActor
  func graceful503FallbackInNewAccountOnboarding() async {
    let mock = MockIntelligenceService()
    mock.shouldThrowUnavailable = true
    let model = SceneOnboardingViewModel(service: mock)
    await model.loadInitialCatalog()
    #expect(model.errorBannerMessage != nil)
    #expect(model.displayedCommunities.isEmpty)
    #expect(!model.canAdvanceFromExplorer)
    mock.shouldThrowUnavailable = false
    await model.reloadInitialCatalog()
    #expect(model.errorBannerMessage == nil)
    #expect(!model.displayedCommunities.isEmpty)
    #expect(mock.lastSolveInput == nil)
    #expect(mock.writes == 0)
  }

  @Test("Explorer loads warm-start orbit, supports 1x pick / 2x heart-boost, and runs hybrid search")
  @MainActor
  func explorerWarmStartPickBoostAndSearch() async throws {
    let mock = MockIntelligenceService()
    let vm = SceneOnboardingViewModel(service: mock, mode: .newAccountOnboarding)
    // Keep the search deterministic: the default expander uses the on-device model when
    // available, whose rewrites would overwrite `mock.lastSearchQuery`.
    vm.queryExpander = { _ in [] }

    await vm.loadInitialCatalog()
    #expect(vm.totalCommunitiesCount == 1016)
    #expect(vm.warmStartCommunities.count == 1)
    #expect(vm.featuredCommunities.count == 2)

    let swiftComm = try #require(vm.featuredCommunities.first)
    vm.toggleCommunity(swiftComm)
    #expect(vm.selectedCount == 1)
    #expect(vm.boostedCount == 0)
    #expect(vm.selectionWeight(for: swiftComm.communityId) == 1)

    vm.toggleHeartBoost(for: swiftComm)
    #expect(vm.boostedCount == 1)
    #expect(vm.selectionWeight(for: swiftComm.communityId) == 2)

    vm.searchQuery = "Indie"
    await vm.performSearchNow()
    #expect(mock.lastSearchQuery == "Indie")
    #expect(vm.displayedCommunities.count == 1)
    #expect(vm.displayedCommunities.first?.communityId == 2421)
  }

  @Test("Peek sheet hydrates sample posts & members, and full 5-beat flow solves, swaps, and commits lineup")
  @MainActor
  func fullFiveBeatFlowSolveSwapAndCommit() async throws {
    let mock = MockIntelligenceService()
    let vm = SceneOnboardingViewModel(service: mock, mode: .newAccountOnboarding)
    await vm.loadInitialCatalog()

    let comm = try #require(vm.featuredCommunities.first)
    await vm.openPeek(for: comm)
    #expect(vm.activePeek?.isLoading == false)
    #expect(vm.activePeek?.posts.count == 1)
    #expect(vm.activePeek?.members.count == 1)
    vm.closePeek()

    // Beat 1 -> Beat 2 (Calibration Duels)
    vm.toggleHeartBoost(for: comm)
    await vm.advanceFromExplorerToCalibration()
    #expect(vm.currentBeat == .calibration)
    #expect(vm.calibrationCards.count == 1)
    #expect(!vm.duelPostsByURI.isEmpty)

    // Answer duel -> automatically advances to Beat 3 (Live Future Timeline Preview)
    await vm.answerCurrentDuel(.value_a)
    #expect(vm.currentBeat == .preview)
    #expect(vm.swipeAnswers.count == 1)
    #expect(vm.previewPosts.count == 1)
    #expect(vm.previewEstimatedDailyPosts == 46)

    // Pin preview post author & adjust pace to Calm
    vm.togglePinAuthor(did: "did:plc:synthpreview1")
    #expect(vm.isAccountSelected("did:plc:synthpreview1"))
    await vm.updatePace(.value_calm)
    #expect(vm.previewEstimatedDailyPosts == 22)

    // Advance to Beat 4 (Starting Lineup — strictly opt-in: 0 auto-follows unless explicitly selected/pinned)
    await vm.advanceToStartingLineup()
    #expect(vm.currentBeat == .lineup)
    #expect(vm.lineupSceneSections.map(\.communityId) == [497])
    #expect(vm.lineupFollows.count == 5)
    #expect(vm.activeFollowCount == 0)
    #expect(vm.originalsOnlyDIDs.contains("did:plc:synthcurator1"))

    // Opt in to top 3 accounts in group + explicitly tick the curator in Originals Only mode
    vm.toggleSelectTopAccounts(inScene: 497)
    #expect(vm.activeFollowCount == 3)
    vm.toggleFollowAccount("did:plc:synthcurator1")
    #expect(vm.activeFollowCount == 4)
    #expect(vm.activeOriginalsOnlyCount == 1)

    // Swap out one account -> re-solves cleanly excluding that DID while preserving explicit selections
    await vm.excludeAndSwapAccount("did:plc:synthconvo1")
    #expect(vm.excludedDIDs.contains("did:plc:synthconvo1"))
    #expect(vm.activeFollowCount == 3)
    #expect(vm.enabledFollowDIDs.contains("did:plc:synthcurator1"))
    #expect(
      mock.lastSolveInput?.pinnedDids?.map { $0.didString() } == ["did:plc:synthpreview1"]
    )

    // The draft contains only explicitly chosen accounts, with no automatic pins.
    let payload = vm.makeCommitPayload(userDID: "did:plc:synthviewer")
    #expect(payload.didsToFollow.count == 3)
    #expect(payload.originalsOnlyDIDs == Set(["did:plc:synthcurator1"]))
    #expect(payload.pinnedFeedURIs.isEmpty)
    #expect(mock.writes == 0)
  }

  @Test("FeedFilterSettings MutedRepostAuthorProcessor persists per-author Originals-Only DIDs")
  func perAuthorRepostTamerPersistsScopedSettings() throws {
    let suiteName = "test.repost.tamer.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let settings = FeedFilterSettings(accountDID: "did:plc:synthviewer", defaults: defaults)
    #expect(settings.mutedRepostAuthorDIDs.isEmpty)

    settings.mergeMutedRepostAuthors(["did:plc:synthcurator1", "did:plc:synthcurator2"])
    #expect(settings.isRepostMuted(for: "did:plc:synthcurator1"))
    #expect(settings.activeFilters.contains(where: { $0.name == "Content Filter" }))

    // Reload from same UserDefaults suite to verify persistence
    let reloaded = FeedFilterSettings(accountDID: "did:plc:synthviewer", defaults: defaults)
    #expect(reloaded.isRepostMuted(for: "did:plc:synthcurator1"))
    #expect(reloaded.isRepostMuted(for: "did:plc:synthcurator2"))

    reloaded.setRepostMuted(false, for: "did:plc:synthcurator1")
    #expect(!reloaded.isRepostMuted(for: "did:plc:synthcurator1"))
    #expect(reloaded.isRepostMuted(for: "did:plc:synthcurator2"))

    // Unscoped empty accountDID must never read or write global UserDefaults keys
    let unscoped = FeedFilterSettings(accountDID: "", defaults: defaults)
    unscoped.mergeMutedRepostAuthors(["did:plc:synthcurator99"])
    #expect(unscoped.mutedRepostAuthorDIDs.isEmpty)
    #expect(defaults.stringArray(forKey: "MutedRepostAuthorDIDs") == nil)
  }

  @Test("Selection, pin, and exclusion caps match BlueCatbirdOnboarding lexicon array limits")
  @MainActor
  func selectionPinAndExclusionCapsMatchLexiconLimits() async throws {
    let mock = MockIntelligenceService()
    let vm = SceneOnboardingViewModel(service: mock, mode: .newAccountOnboarding)
    await vm.loadInitialCatalog()

    for idx in 1...SceneOnboardingViewModel.maxSelectedCommunities {
      let comm = try Self.makeCommunity(id: 1000 + idx, title: "Scene \(idx)")
      vm.toggleCommunity(comm)
    }
    #expect(vm.selectedCount == 24)
    #expect(vm.errorBannerMessage == nil)

    // 25th community is rejected cleanly without exceeding lexicon maxLength=24
    let overflowComm = try Self.makeCommunity(id: 9999, title: "Scene 25 Overflow")
    vm.toggleCommunity(overflowComm)
    #expect(vm.selectedCount == 24)
    #expect(vm.selectionWeight(for: 9999) == 0)
    #expect(vm.errorBannerMessage != nil)

    // Boosting an already-selected community among the 24 still works
    let firstPicked = try Self.makeCommunity(id: 1001, title: "Scene 1")
    vm.toggleHeartBoost(for: firstPicked)
    #expect(vm.selectionWeight(for: 1001) == 2)
    #expect(vm.currentSelectionsPayload.count == 24)

    // Unpicking one clears the limit banner and opens room again
    vm.toggleCommunity(firstPicked)
    #expect(vm.selectedCount == 23)
    #expect(vm.errorBannerMessage == nil)

    // Pin cap = 200 (the solveBundle pinnedDids limit)
    for idx in 1...SceneOnboardingViewModel.maxPinnedAuthors {
      vm.togglePinAuthor(did: "did:plc:synthpin\(idx)")
    }
    #expect(vm.pinnedDIDs.count == 200)
    vm.togglePinAuthor(did: "did:plc:synthpin201")
    #expect(vm.pinnedDIDs.count == 200)
    #expect(!vm.isAccountSelected("did:plc:synthpin201"))

    // Exclusion cap = 500 (FIFO eviction preserves bounded payload)
    for idx in 1...505 {
      await vm.excludeAndSwapAccount("did:plc:synthexcl\(idx)")
    }
    #expect(vm.excludedDIDs.count == 500)
    #expect(mock.lastSolveInput?.excludedDids?.count == 500)
    #expect(!vm.excludedDIDs.contains("did:plc:synthexcl1"))
    #expect(vm.excludedDIDs.contains("did:plc:synthexcl505"))
  }

  @Test("Solve request leaves out targetSize only when the server personalizes communities")
  @MainActor
  func solveSizingFollowsEngine() async throws {
    let staticMock = MockIntelligenceService()
    let staticVM = SceneOnboardingViewModel(service: staticMock)
    await staticVM.startEntry(.lineup)
    staticVM.toggleCommunity(try #require(staticVM.featuredCommunities.first))
    await staticVM.advanceFromExplorerToSetup()
    #expect(!staticVM.isLiveEngine)
    #expect(staticVM.currentBeat == .lineup)
    #expect(staticMock.lastSolveInput?.targetSize == staticVM.targetBundleSize)
    #expect(staticMock.lastSolveInput?.targetSize == 25)

    let liveMock = MockIntelligenceService()
    liveMock.liveMode = true
    let liveVM = SceneOnboardingViewModel(service: liveMock)
    await liveVM.startEntry(.lineup)
    liveVM.toggleCommunity(try #require(liveVM.featuredCommunities.first))
    await liveVM.advanceFromExplorerToSetup()
    #expect(liveVM.isLiveEngine)
    #expect(liveVM.currentBeat == .lineup)
    #expect(liveMock.lastSolveInput != nil)
    #expect(liveMock.lastSolveInput?.targetSize == nil)
  }

  @Test("Opening a scene from a live server switches the solve to per-scene sizing")
  @MainActor
  func peekDetectsLiveEngine() async throws {
    let mock = MockIntelligenceService()
    let vm = SceneOnboardingViewModel(service: mock)
    await vm.loadInitialCatalog()
    let community = try #require(vm.featuredCommunities.first)
    #expect(!vm.isLiveEngine)

    mock.liveMode = true
    await vm.openPeek(for: community)
    #expect(vm.isLiveEngine)

    vm.toggleCommunity(community)
    await vm.advanceToStartingLineup()
    #expect(mock.lastSolveInput != nil)
    #expect(mock.lastSolveInput?.targetSize == nil)
  }

  @Test("Lineup groups accounts by scene in the order the scenes were picked")
  @MainActor
  func lineupGroupsBySceneInSelectionOrder() async throws {
    let mock = MockIntelligenceService()
    mock.sceneByFollowDID = [
      "did:plc:synthmaker1": (2421, "Indie Game Makers"),
      "did:plc:synthbackup1": (2421, "Indie Game Makers")
    ]
    let vm = SceneOnboardingViewModel(service: mock)
    await vm.loadInitialCatalog()
    let swiftScene = try #require(vm.featuredCommunities.first { $0.communityId == 497 })
    let gameScene = try #require(vm.featuredCommunities.first { $0.communityId == 2421 })

    vm.toggleCommunity(gameScene)
    vm.toggleCommunity(swiftScene)
    await vm.advanceToStartingLineup()

    let sections = vm.lineupSceneSections
    #expect(sections.map(\.communityId) == [2421, 497])
    #expect(sections.map(\.title) == ["Indie Game Makers", "iOS & SwiftUI Builders"])
    #expect(
      sections.first?.items.map { $0.did.didString() } == ["did:plc:synthmaker1", "did:plc:synthbackup1"]
    )
    #expect(
      sections.last?.items.map { $0.did.didString() }
        == ["did:plc:synthanchor1", "did:plc:synthconvo1", "did:plc:synthcurator1"]
    )
    #expect(vm.activeFollowCount == 0)
    vm.toggleSelectTopAccounts(inScene: 2421)
    vm.toggleSelectTopAccounts(inScene: 497)
    #expect(vm.activeFollowCount == 5)
  }

  @Test("Accounts the viewer already follows are neither listed nor counted nor followed again")
  @MainActor
  func lineupLeavesOutAlreadyFollowedAccounts() async throws {
    let mock = MockIntelligenceService()
    mock.followedDIDs = ["did:plc:synthanchor1", "did:plc:synthconvo1"]
    let vm = SceneOnboardingViewModel(service: mock)
    await vm.loadInitialCatalog()
    let scene = try #require(vm.featuredCommunities.first { $0.communityId == 497 })
    vm.toggleCommunity(scene)
    await vm.advanceToStartingLineup()

    let listed = vm.lineupSceneSections.flatMap(\.items).map { $0.did.didString() }
    #expect(listed == ["did:plc:synthmaker1", "did:plc:synthcurator1", "did:plc:synthbackup1"])
    #expect(vm.activeFollowCount == 0)
    #expect(!vm.enabledFollowDIDs.contains("did:plc:synthanchor1"))

    vm.toggleSelectTopAccounts(inScene: 497)
    #expect(vm.activeFollowCount == 3)
    #expect(!vm.enabledFollowDIDs.contains("did:plc:synthanchor1"))

    let payload = vm.makeCommitPayload(userDID: "did:plc:synthviewer")
    #expect(payload.didsToFollow.contains("did:plc:synthanchor1") == false)
    #expect(payload.didsToFollow.contains("did:plc:synthconvo1") == false)
    #expect(payload.didsToFollow.count == 3)
  }

  @Test("A blocked or muted pick is replaced by the first usable bench account from its own scene")
  @MainActor
  func lineupReplacesBlockedPickFromBench() async throws {
    let mock = MockIntelligenceService()
    mock.blockedDIDs = ["did:plc:synthmaker1"]
    mock.followedDIDs = ["did:plc:benchswift1"]
    mock.benchFollows = [
      ("did:plc:benchgame1", 2421, "Indie Game Makers"),
      ("did:plc:benchswift1", 497, "iOS & SwiftUI Builders"),
      ("did:plc:benchswift2", 497, "iOS & SwiftUI Builders"),
      ("did:plc:benchswift3", 497, "iOS & SwiftUI Builders")
    ]
    let vm = SceneOnboardingViewModel(service: mock)
    await vm.loadInitialCatalog()
    let scene = try #require(vm.featuredCommunities.first { $0.communityId == 497 })
    vm.toggleCommunity(scene)
    await vm.advanceToStartingLineup()

    let listed = vm.lineupSceneSections.flatMap(\.items).map { $0.did.didString() }
    #expect(
      listed == [
        "did:plc:synthanchor1",
        "did:plc:benchswift2",
        "did:plc:synthconvo1",
        "did:plc:synthcurator1",
        "did:plc:synthbackup1"
      ]
    )
    #expect(vm.activeFollowCount == 0)
    vm.toggleSelectTopAccounts(inScene: 497)
    #expect(vm.activeFollowCount == 3)
    #expect(vm.enabledFollowDIDs.contains("did:plc:benchswift2"))
    #expect(vm.lineupProfilesByDID["did:plc:benchswift2"] != nil)
  }

  @Test("A blocked or muted pick is dropped when its scene has no usable bench account")
  @MainActor
  func lineupDropsBlockedPickWithoutBench() async throws {
    let mock = MockIntelligenceService()
    mock.blockedDIDs = ["did:plc:synthmaker1"]
    mock.benchFollows = [("did:plc:benchgame1", 2421, "Indie Game Makers")]
    let vm = SceneOnboardingViewModel(service: mock)
    await vm.loadInitialCatalog()
    let scene = try #require(vm.featuredCommunities.first { $0.communityId == 497 })
    vm.toggleCommunity(scene)
    await vm.advanceToStartingLineup()

    let listed = vm.lineupSceneSections.flatMap(\.items).map { $0.did.didString() }
    #expect(!listed.contains("did:plc:synthmaker1"))
    #expect(!listed.contains("did:plc:benchgame1"))
    #expect(listed.count == 4)
    #expect(vm.activeFollowCount == 0)

    vm.toggleSelectTopAccounts(inScene: 497)
    #expect(vm.activeFollowCount == 3)

    let payload = vm.makeCommitPayload(userDID: "did:plc:synthviewer")
    #expect(payload.didsToFollow.contains("did:plc:synthmaker1") == false)
    #expect(payload.didsToFollow.count == 3)
  }

  @Test("Account counts read as singular for one account and plural otherwise")
  func accountCountWording() {
    #expect(SceneOnboardingViewModel.accountCount(0) == "0 accounts")
    #expect(SceneOnboardingViewModel.accountCount(1) == "1 account")
    #expect(SceneOnboardingViewModel.accountCount(12) == "12 accounts")
  }

  @Test("Lineup headline, summary and scene and role tallies follow the accounts switched on")
  @MainActor
  func lineupHeadlineAndTallyFollowSwitchedOnAccounts() async throws {
    let mock = MockIntelligenceService()
    mock.sceneByFollowDID = [
      "did:plc:synthmaker1": (2421, "Indie Game Makers"),
      "did:plc:synthbackup1": (2421, "Indie Game Makers")
    ]
    let vm = SceneOnboardingViewModel(service: mock)
    await vm.loadInitialCatalog()
    let swiftScene = try #require(vm.featuredCommunities.first { $0.communityId == 497 })
    let gameScene = try #require(vm.featuredCommunities.first { $0.communityId == 2421 })
    vm.toggleCommunity(swiftScene)
    vm.toggleCommunity(gameScene)
    await vm.advanceToStartingLineup()

    #expect(vm.lineupHeadline == "0 accounts")
    #expect(
      vm.lineupSummaryLine
        == "No accounts selected. Accounts are optional — check any account below to follow."
    )
    #expect(vm.activeLineupTally.sceneCount == 0)

    vm.toggleSelectTopAccounts(inScene: 497)
    vm.toggleSelectTopAccounts(inScene: 2421)

    #expect(vm.lineupHeadline == "5 accounts")
    #expect(vm.lineupSummaryLine == "Selected from 2 groups, in the order you chose them.")
    var tally = vm.activeLineupTally
    #expect(tally.sceneCount == 2)
    #expect(tally.count(for: .anchorCreator) == 1)
    #expect(tally.count(for: .visualMaker) == 2)
    #expect(tally.count(for: .conversationalist) == 1)
    #expect(tally.count(for: .sceneCurator) == 1)
    #expect(tally.count(for: .projectOrStudio) == 0)

    vm.toggleFollowAccount("did:plc:synthmaker1")
    vm.toggleFollowAccount("did:plc:synthbackup1")
    tally = vm.activeLineupTally
    #expect(vm.lineupHeadline == "3 accounts")
    #expect(vm.lineupSummaryLine == "Selected from 1 group.")
    #expect(tally.sceneCount == 1)
    #expect(tally.count(for: .visualMaker) == 0)

    vm.toggleFollowAccount("did:plc:synthanchor1")
    vm.toggleFollowAccount("did:plc:synthconvo1")
    #expect(vm.lineupHeadline == "1 account")

    vm.toggleFollowAccount("did:plc:synthcurator1")
    #expect(vm.lineupHeadline == "0 accounts")
    #expect(
      vm.lineupSummaryLine
        == "No accounts selected. Accounts are optional — check any account below to follow."
    )
    #expect(vm.activeLineupTally.sceneCount == 0)
  }

  @Test("Without a server count, the summary states how many solved picks were left out as followed")
  @MainActor
  func lineupSummaryCountsSkippedFollowsWithoutServerField() async throws {
    let mock = MockIntelligenceService()
    mock.followedDIDs = ["did:plc:synthanchor1", "did:plc:synthconvo1"]
    let vm = SceneOnboardingViewModel(service: mock)
    await vm.loadInitialCatalog()
    let scene = try #require(vm.featuredCommunities.first { $0.communityId == 497 })
    vm.toggleCommunity(scene)
    await vm.advanceToStartingLineup()

    #expect(vm.alreadyFollowedInLineupScenes == 2)
    #expect(
      vm.lineupSummaryLine
        == "No accounts selected. 2 accounts you already follow there are left out."
    )

    vm.toggleSelectTopAccounts(inScene: 497)
    #expect(
      vm.lineupSummaryLine
        == "Selected from 1 group. 2 accounts you already follow there are left out."
    )
  }

  @Test("Only verified visible relationships count toward overlap")
  @MainActor
  func confirmedOverlapOnly() async throws {
    let mock = MockIntelligenceService()
    mock.followedDIDs = ["did:plc:synthanchor1", "did:plc:synthconvo1"]
    mock.alreadyFollowingInScenes = 1
    let vm = SceneOnboardingViewModel(service: mock)
    await vm.loadInitialCatalog()
    let scene = try #require(vm.featuredCommunities.first { $0.communityId == 497 })
    vm.toggleCommunity(scene)
    await vm.advanceToStartingLineup()

    #expect(vm.alreadyFollowedInLineupScenes == 2)
    #expect(
      vm.lineupSummaryLine
        == "No accounts selected. 2 accounts you already follow there are left out."
    )

    vm.toggleSelectTopAccounts(inScene: 497)
    #expect(
      vm.lineupSummaryLine
        == "Selected from 1 group. 2 accounts you already follow there are left out."
    )

    await vm.resetSession()
    #expect(vm.alreadyFollowedInLineupScenes == 0)
  }

  @Test("Out-of-order listCommunities responses cannot overwrite newer search queries or resets")
  @MainActor
  func staleOutOfOrderSearchResponsesAreDiscarded() async throws {
    @MainActor
    final class ControlledSearchService: @unchecked Sendable, CatbirdIntelligenceServicing {
      var slowSearchContinuation: CheckedContinuation<Void, Never>?

      func fetchSeedFollowDIDs(limit: Int) async -> [String] { [] }

      func getCatalog(
        seedFollowDIDs: [String],
        query: String?,
        macroCategory: String?,
        limit: Int
      ) async throws -> BlueCatbirdOnboardingGetCatalog.Output {
        let featured = try OnboardingIntelligenceTests.makeCommunity(id: 497, title: "Featured Swift")
        return .init(
          catalogVersion: "s17_rev6_synth",
          totalCommunities: 1,
          scenes: [],
          featuredCommunities: [featured],
          warmStartCommunities: []
        )
      }

      func listCommunities(
        query: String?,
        macroCategory: String?,
        sceneSlug: String?,
        limit: Int,
        cursor: String?
      ) async throws -> BlueCatbirdIntelListCommunities.Output {
        if query == "SlowStale" {
          await withCheckedContinuation { cont in
            self.slowSearchContinuation = cont
          }
          let stale = try OnboardingIntelligenceTests.makeCommunity(id: 777, title: "Stale Result")
          return .init(
            catalogVersion: "s17_rev6_synth",
            totalCount: 1,
            cursor: nil,
            scenes: [],
            communities: [stale]
          )
        }
        let fresh = try OnboardingIntelligenceTests.makeCommunity(id: 2421, title: "Fresh Indie Result")
        return .init(
          catalogVersion: "s17_rev6_synth",
          totalCount: 1,
          cursor: nil,
          scenes: [],
          communities: [fresh]
        )
      }

      func getCommunity(communityId: Int) async throws -> BlueCatbirdIntelGetCommunity.Output {
        throw CatbirdIntelligenceError.serviceUnavailable
      }
      func getCalibrationSwipes(
        selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
        seedFollowDIDs: [String],
        maxSwipes: Int
      ) async throws -> BlueCatbirdOnboardingGetCalibrationSwipes.Output {
        throw CatbirdIntelligenceError.serviceUnavailable
      }
      func previewTimeline(
        selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
        swipes: [BlueCatbirdOnboardingDefs.CalibrationSwipeAnswer],
        controls: BlueCatbirdOnboardingDefs.BundleControls,
        limit: Int
      ) async throws -> BlueCatbirdOnboardingPreviewTimeline.Output {
        throw CatbirdIntelligenceError.serviceUnavailable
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
      func hydrateFeeds(recommended: [BlueCatbirdOnboardingDefs.RecommendedFeed]) async -> [HydratedFeedOption] { [] }
      func hydrateStarterPacks(recommended: [BlueCatbirdOnboardingDefs.RecommendedStarterPack]) async -> [HydratedStarterPackOption] { [] }
      func commitLineup(
        followDIDs: [String],
        originalsOnlyDIDs: Set<String>,
        pinnedFeedURIs: [String]
      ) async throws -> OnboardingCommitReceipt {
        .init(followedCount: 0, batchCount: 0, originalsOnlyCount: 0, pinnedFeedsCount: 0)
      }
    }

    let svc = ControlledSearchService()
    let vm = SceneOnboardingViewModel(service: svc, mode: .newAccountOnboarding)
    await vm.loadInitialCatalog()

    vm.searchQuery = "SlowStale"
    let staleTask = Task { @MainActor in
      await vm.performSearchNow()
    }
    while svc.slowSearchContinuation == nil {
      await Task.yield()
    }

    // Newer search completes while SlowStale is still suspended
    vm.searchQuery = "FreshIndie"
    await vm.performSearchNow()
    #expect(vm.displayedCommunities.map(\.communityId) == [2421])
    #expect(vm.isSearching == false)

    // Now release the stale response and ensure it is discarded
    svc.slowSearchContinuation?.resume()
    await staleTask.value
    #expect(vm.displayedCommunities.map(\.communityId) == [2421])
    #expect(vm.isSearching == false)
  }

  @Test("Account context guard fails closed across account switches")
  func accountContextGuardAndCollisionTrapCopy() {
    #expect(
      LiveCatbirdIntelligenceService.isAccountContextActive(
        expectedDID: "did:plc:synthacct1",
        activeUserDID: "did:plc:synthacct1",
        isAccountSwitchSuspended: false,
        isSameClient: true,
        clientDID: "did:plc:synthacct1"
      ) == true
    )
    #expect(
      LiveCatbirdIntelligenceService.isAccountContextActive(
        expectedDID: "",
        activeUserDID: "",
        isAccountSwitchSuspended: false,
        isSameClient: true,
        clientDID: ""
      ) == false
    )
    #expect(
      LiveCatbirdIntelligenceService.isAccountContextActive(
        expectedDID: "did:plc:synthacct1",
        activeUserDID: "did:plc:synthacct1",
        isAccountSwitchSuspended: true,
        isSameClient: true,
        clientDID: "did:plc:synthacct1"
      ) == false
    )
    #expect(
      LiveCatbirdIntelligenceService.isAccountContextActive(
        expectedDID: "did:plc:synthacct1",
        activeUserDID: "did:plc:synthacct2",
        isAccountSwitchSuspended: false,
        isSameClient: true,
        clientDID: "did:plc:synthacct1"
      ) == false
    )
    #expect(
      LiveCatbirdIntelligenceService.isAccountContextActive(
        expectedDID: "did:plc:synthacct1",
        activeUserDID: "did:plc:synthacct1",
        isAccountSwitchSuspended: false,
        isSameClient: false,
        clientDID: "did:plc:synthacct1"
      ) == false
    )
    #expect(
      LiveCatbirdIntelligenceService.isAccountContextActive(
        expectedDID: "did:plc:synthacct1",
        activeUserDID: "did:plc:synthacct1",
        isAccountSwitchSuspended: false,
        isSameClient: true,
        clientDID: "did:plc:synthacct2"
      ) == false
    )
  }

  @Test("Intel service DID carries #catbird_intel fragment accepted by Nest proxy validation")
  func intelServiceDIDHasFragment() {
    let intelDID = CatbirdGatewayConfiguration.current.intelServiceDID
    #expect(intelDID == "did:web:intel.catbird.blue#catbird_intel")
    let parts = intelDID.split(separator: "#")
    #expect(parts.count == 2)
    #expect(parts[0].hasPrefix("did:web:"))
    #expect(parts[1] == "catbird_intel")
  }

  @Test("Reruns start without choices or a solve")
  @MainActor
  func quickRerunEntryPointsAndResetSession() async throws {
    for entry in SceneOnboardingViewModel.EntryPoint.allCases {
      let service = MockIntelligenceService()
      let model = SceneOnboardingViewModel(
        service: service, mode: .tuneExistingFeed, initialInterests: ["nature", "books"]
      )
      await model.startEntry(entry)
      #expect(model.currentBeat == .explorer)
      #expect(!model.canAdvanceFromExplorer)
      #expect(model.selectionWeights.isEmpty)
      #expect(service.lastSolveInput == nil)
      model.toggleCommunity(try #require(model.featuredCommunities.first))
      await model.resetSession()
      #expect(model.orderedSelectedCommunityIds.isEmpty)
      #expect(model.calibrationCards.isEmpty)
      #expect(model.solvedBundle == nil)
      #expect(!model.displayedCommunities.isEmpty)
      #expect(service.writes == 0)
    }
  }

  @Test("clearMutedRepostAuthors removes all Originals-Only entries for the active account")
  @MainActor
  func clearMutedRepostAuthorsResetsState() {
    let suite = "blue.catbird.intel-originals-clear.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    let settings = FeedFilterSettings(accountDID: "did:plc:synthacct1", defaults: defaults)
    settings.mergeMutedRepostAuthors(["did:plc:loud1", "did:plc:loud2"])
    #expect(settings.mutedRepostAuthorDIDs.count == 2)

    settings.clearMutedRepostAuthors()
    #expect(settings.mutedRepostAuthorDIDs.isEmpty)
    #expect(!settings.isRepostMuted(for: "did:plc:loud1"))
  }

  @Test("Everyday topics suggest matching feeds without pinning or following")
  @MainActor
  func everydayTopicsPinCatalogTopicFeeds() async throws {
    let mock = MockIntelligenceService()
    let vm = try Self.everydayViewModel(mock, mode: .newAccountOnboarding)
    await vm.loadInitialCatalog()
    #expect(!vm.canAdvanceFromExplorer)

    await Self.search(vm, "chickens")
    #expect(vm.displayedCommunities.map(\.communityId) == [90004])
    // Only Catbird topic feeds are offered: Discover is general, not a topic
    #expect(vm.matchedSearchTopicFeeds.map(\.uri) == [Self.chickensFeedURI])
    vm.addCurrentSearchAsTopic()

    await Self.search(vm, "holiday movie")
    vm.addCurrentSearchAsTopic()

    #expect(vm.canAdvanceFromExplorer)
    #expect(vm.activeTopicFeedURIs == [Self.chickensFeedURI, Self.cozyTVFeedURI])
    #expect(vm.interestsToPersist.contains("chickens"))
    #expect(vm.interestsToPersist.contains("holiday movie"))
    #expect(vm.interestsToPersist.contains("food"))
    #expect(vm.interestsToPersist.contains("movies"))

    await vm.advanceFromExplorerToSetup()
    #expect(vm.currentBeat == .lineup)
    #expect(vm.activeFollowCount == 0)
    #expect(
      vm.hydratedFeeds.map(\.uri) == [
        Self.chickensFeedURI,
        Self.cozyTVFeedURI
      ]
    )

    let payload = vm.makeCommitPayload(userDID: "did:plc:synthviewer")
    #expect(payload.didsToFollow.isEmpty)
    #expect(payload.pinnedFeedURIs.isEmpty)
    #expect(mock.writes == 0)
  }

  @Test("Topic feeds come only from Catbird generators attached to groups, once each")
  func topicFeedsCollectOnlyCatbirdTopicGenerators() throws {
    let communities = try Self.everydayCommunities()
    let feeds = OnboardingTopicFeed.collect(from: communities + communities, names: [:])
    #expect(feeds.map(\.uri) == [Self.chickensFeedURI, Self.cozyTVFeedURI, Self.cookingFeedURI])
    #expect(feeds.first?.title == "Backyard chickens and poultry keepers")
    #expect(feeds.first?.slug == "topic-chickens-homestead")

    let named = OnboardingTopicFeed.collect(
      from: communities,
      names: [Self.cozyTVFeedURI: "Cozy TV"],
      limit: 2
    )
    #expect(named.map(\.title) == ["Backyard chickens and poultry keepers", "Cozy TV"])
    #expect(OnboardingFirstPartyFeeds.slug(for: "at://did:plc:someoneelse/app.bsky.feed.generator/x") == nil)
    #expect(!OnboardingFirstPartyFeeds.isTopicFeed(OnboardingFirstPartyFeeds.forYouFeedURI))

    let withExternal = OnboardingTopicFeed.collect(
      from: communities,
      names: [:],
      includeExternalGenerators: true
    )
    #expect(withExternal.map(\.uri).contains("at://did:plc:someoneelse/app.bsky.feed.generator/recipes"))
  }

  @Test("Dynamic quick search suggestions derive from loaded communities without hardcoded showcase terms")
  @MainActor
  func dynamicQuickSearchSuggestionsFromCatalog() async throws {
    let mock = MockIntelligenceService()
    let viewModel = SceneOnboardingViewModel(service: mock, mode: .newAccountOnboarding)
    await viewModel.loadInitialCatalog()

    #expect(!viewModel.quickSearchSuggestions.isEmpty)
    #expect(!viewModel.quickSearchSuggestions.contains("chicken news"))
    #expect(!viewModel.quickSearchSuggestions.contains("Bake Off"))
  }

  @Test("Offline hydration covers Discover and For You; topic feeds fall back to their group")
  @MainActor
  func offlineHydrationCoversGeneralFeedsAndTopicFeedsFallBackToGroups() async throws {
    let fallbackSvc = UnavailableCatbirdIntelligenceService()
    let recommended: [BlueCatbirdOnboardingDefs.RecommendedFeed] = [
      .init(
        uri: try ATProtocolURI(uriString: OnboardingFirstPartyFeeds.discoverFeedURI),
        communityId: 0,
        communityTitle: "Catbird Discovery"
      ),
      .init(
        uri: try ATProtocolURI(uriString: OnboardingFirstPartyFeeds.forYouFeedURI),
        communityId: 0,
        communityTitle: "Catbird Personal"
      )
    ]
    let hydrated = await fallbackSvc.hydrateFeeds(recommended: recommended)
    #expect(hydrated.count == 2)
    #expect(hydrated.allSatisfy { $0.creatorHandle == "catbird.blue" && !$0.description.isEmpty })
    #expect(OnboardingFirstPartyFeeds.builtInHydratedFeed(for: Self.cozyTVFeedURI) == nil)
  }

  @Test("Group search widens with on-device phrases when the catalog finds little")
  @MainActor
  func groupSearchWidensWithOnDevicePhrases() async throws {
    let mock = MockIntelligenceService()
    let vm = try Self.everydayViewModel(mock)
    vm.queryExpander = { _ in ["chickens", "holiday movie"] }

    await Self.search(vm, "my mom's hens and cozy christmas films")
    #expect(Set(mock.searchQueries.suffix(2)) == ["chickens", "holiday movie"])
    #expect(vm.displayedCommunities.map(\.communityId) == [90004, 90012])

    // Enough direct results: no expansion
    mock.searchQueries.removeAll()
    await Self.search(vm, "a")
    #expect(mock.searchQueries == ["a"])
  }

  @Test("On-device phrases are short, distinct, and never the query itself")
  func queryExpansionNormalizesPhrases() {
    let phrases = OnboardingQueryExpander.normalized(
      ["Backyard Chickens.", "backyard chickens", "chickens", "x", "  Hallmark movies ", "quilting", "more"],
      excluding: "Chickens"
    )
    #expect(phrases == ["backyard chickens", "hallmark movies", "quilting"])
  }

  @Test("Suggested accounts default to 0 auto-follows, with explicit pins and per-group Select top 3 opt-in")
  @MainActor
  func suggestedAccountsDefaultToZeroAutoFollowsWithPerGroupSelectTopThree() async throws {
    var bigLineup: [BlueCatbirdOnboardingDefs.RecommendedFollow] = []
    for sceneIdx in 1...8 {
      for memberIdx in 1...6 {
        let did = try DID(didString: "did:plc:capscene\(sceneIdx)m\(memberIdx)")
        bigLineup.append(
          BlueCatbirdOnboardingDefs.RecommendedFollow(
            did: did,
            communityId: 5000 + sceneIdx,
            communityTitle: "Group \(sceneIdx)",
            role: "visual_maker",
            deliveryMode: "follow_all",
            hideReposts: false,
            whyPicked: "Frequent poster",
            estimatedPostsPerWeek: 7
          )
        )
      }
    }

    // Strictly opt-in: 0 auto-follows by default
    let defaultEnabled = SceneOnboardingViewModel.computeDefaultEnabledFollows(
      lineup: bigLineup,
      pinnedDIDs: []
    )
    #expect(defaultEnabled.isEmpty)

    // Pinned and explicitly checked DIDs are respected unless explicitly disabled
    let pinnedDID = "did:plc:capscene1m1"
    let extraDID = "did:plc:capscene1m4"
    let expanded = SceneOnboardingViewModel.computeDefaultEnabledFollows(
      lineup: bigLineup,
      pinnedDIDs: [pinnedDID],
      explicitlyEnabledDIDs: [extraDID]
    )
    #expect(expanded == Set([pinnedDID, extraDID]))

    // Per-group "Select top 3" toggles top 3 on first tap, then unchecks them on second tap
    let mock = MockIntelligenceService()
    let vm = SceneOnboardingViewModel(service: mock)
    await vm.loadInitialCatalog()
    let scene = try #require(vm.featuredCommunities.first { $0.communityId == 497 })
    vm.toggleCommunity(scene)
    await vm.advanceToStartingLineup()

    #expect(vm.activeFollowCount == 0)
    #expect(!vm.hasSelectedTopAccounts(inScene: 497, limit: 3))

    vm.toggleSelectTopAccounts(inScene: 497, limit: 3)
    #expect(vm.activeFollowCount == 3)
    #expect(vm.hasSelectedTopAccounts(inScene: 497, limit: 3))

    vm.toggleSelectTopAccounts(inScene: 497, limit: 3)
    #expect(vm.activeFollowCount == 0)
    #expect(!vm.hasSelectedTopAccounts(inScene: 497, limit: 3))
  }

  @Test("Removing custom topics clears their feeds and interests while preserving explicit picks")
  @MainActor
  func removingCustomTopicClearsInferredSelections() async throws {
    let vm = try Self.everydayViewModel()

    await Self.search(vm, "chickens")
    vm.addCurrentSearchAsTopic()
    let cooking = try #require(OnboardingTopicFeed.collect(from: try Self.everydayCommunities(), names: [:]).last)
    #expect(vm.activeTopicFeedURIs == [Self.chickensFeedURI])
    #expect(vm.interestsToPersist == ["food", "art", "chickens"])

    vm.removeCustomTopic("Chickens")
    #expect(vm.activeTopicFeedURIs.isEmpty)
    #expect(vm.interestsToPersist.isEmpty)
    #expect(!vm.canAdvanceFromExplorer)

    // Explicit picks stay when a topic that matched them goes away
    vm.toggleTopicFeed(cooking)
    await Self.search(vm, "home cooks")
    vm.addCurrentSearchAsTopic()
    vm.removeCustomTopic("home cooks")
    #expect(vm.activeTopicFeedURIs == [Self.cookingFeedURI])
    #expect(vm.selectedTopicFeeds.map(\.uri) == [Self.cookingFeedURI])
  }

  @Test("Suggestions never select pins and only explicit choices survive a refresh")
  @MainActor
  func explicitlyDeselectedFeedsRemainOffAcrossRefreshes() async throws {
    let model = try Self.everydayViewModel()
    await model.loadInitialCatalog()
    await Self.search(model, "holiday movie")
    model.addCurrentSearchAsTopic()
    await model.advanceFromExplorerToSetup()
    #expect(model.selectedFeedURIs.isEmpty)
    model.togglePinnedFeed(Self.cozyTVFeedURI)
    #expect(model.selectedFeedURIs == [Self.cozyTVFeedURI])
    let cooking = try #require(OnboardingTopicFeed.collect(from: try Self.everydayCommunities(), names: [:]).last)
    model.toggleTopicFeed(cooking)
    await model.solveStartingLineup()
    #expect(model.selectedFeedURIs == [Self.cozyTVFeedURI])
    model.togglePinnedFeed(Self.cozyTVFeedURI)
    model.toggleCommunity(try #require(model.featuredCommunities.first))
    await model.solveStartingLineup()
    #expect(model.selectedFeedURIs.isEmpty)
    #expect(!model.hydratedFeeds.isEmpty)
  }

  @Test("Clearing selected accounts also clears Peek-pinned DIDs so refreshes never re-enable them")
  @MainActor
  func clearingSelectedAccountsClearsPinnedSelectionsAcrossRefreshes() async throws {
    let mock = MockIntelligenceService()
    let vm = SceneOnboardingViewModel(service: mock)
    await vm.loadInitialCatalog()

    let scene = try #require(vm.featuredCommunities.first { $0.communityId == 497 })
    vm.toggleCommunity(scene)
    vm.togglePinAuthor(did: "did:plc:synthanchor1")
    #expect(vm.isAccountSelected("did:plc:synthanchor1"))

    await vm.advanceFromExplorerToSetup()
    #expect(vm.enabledFollowDIDs == ["did:plc:synthanchor1"])

    // Tap "Clear Selected Accounts" -> clears both enabled follows and pinned DIDs
    vm.setFeedsOnlyMode(true)
    #expect(vm.enabledFollowDIDs.isEmpty)
    #expect(vm.pinnedDIDs.isEmpty)
    #expect(!vm.isAccountSelected("did:plc:synthanchor1"))

    // Select a different account (exiting feeds-only mode) and re-solve the lineup
    vm.toggleFollowAccount("did:plc:synthconvo1")
    await vm.solveStartingLineup()
    #expect(vm.enabledFollowDIDs == ["did:plc:synthconvo1"])
    #expect(!vm.enabledFollowDIDs.contains("did:plc:synthanchor1"))
    #expect((mock.lastSolveInput?.pinnedDids ?? []).isEmpty)
  }

  @Test("Selecting an account from Peek after clearing selected accounts restores follows")
  @MainActor
  func selectingPeekAccountExitsFeedsOnlyMode() async throws {
    let service = MockIntelligenceService()
    let model = SceneOnboardingViewModel(service: service)
    await model.loadInitialCatalog()

    let community = try #require(model.featuredCommunities.first { $0.communityId == 497 })
    model.toggleCommunity(community)
    await model.advanceFromExplorerToSetup()

    model.setFeedsOnlyMode(true)
    #expect(model.isFeedsOnlyMode)
    model.togglePinAuthor(did: "did:plc:synthanchor1")
    await model.advanceFromExplorerToSetup()

    #expect(!model.isFeedsOnlyMode)
    #expect(model.enabledFollowDIDs == ["did:plc:synthanchor1"])
  }

  @Test("Resuming setup preserves removal of an existing saved interest")
  @MainActor
  func explorerSnapshotPreservesSavedInterestRemoval() async {
    let existingInterests = ["nature", "animals"]
    let original = SceneOnboardingViewModel(service: MockIntelligenceService(), initialInterests: existingInterests)
    original.toggleBlueskyInterest("nature")
    let snapshot = original.exportExplorerSnapshot()

    let resumed = SceneOnboardingViewModel(service: MockIntelligenceService(), initialInterests: existingInterests)
    await resumed.restoreExplorerSnapshot(snapshot)

    #expect(resumed.selectedBlueskyInterests == ["animals"])
    #expect(resumed.interestsToPersist == ["animals"])
  }

  @Test("A sole Peek-selected account advances to setup and survives commit")
  @MainActor
  func topicOnlySetupKeepsPeekAccount() async throws {
    let service = MockIntelligenceService()
    let model = SceneOnboardingViewModel(service: service)
    await model.loadInitialCatalog()

    let community = try #require(model.featuredCommunities.first { $0.communityId == 497 })
    await model.openPeek(for: community)
    let pickedDID = "did:plc:synthanchor1"
    model.togglePinAuthor(did: pickedDID)
    #expect(model.canAdvanceFromExplorer)
    await model.advanceFromExplorerToSetup()

    #expect(model.currentSelectionsPayload.isEmpty)
    #expect(model.enabledFollowDIDs == [pickedDID])
    #expect(model.lineupFollows.map { $0.did.didString() } == [pickedDID])

    let payload = model.makeCommitPayload(userDID: "did:plc:synthviewer")
    #expect(payload.didsToFollow == [pickedDID])
  }

  @Test("A failed seed read never invents affinities, counts, or draft choices", arguments: [true, false])
  @MainActor
  func unavailableFollowSeeds(firstLookupFailed: Bool) async {
    let service = MockIntelligenceService()
    let model = SceneOnboardingViewModel(service: service)
    if firstLookupFailed {
      // An empty initial lookup must not be followed by a second, personalized one.
      await model.loadInitialCatalog(using: [])
      #expect(service.seedRequests.isEmpty)
    } else {
      service.seedFollows = (0..<12).map { "did:plc:testseed\($0)" }
      let initial = await service.fetchSeedFollowDIDs(limit: 24)
      service.seedFollows = []
      await model.prefetchWarmStartIfEligible(userDID: "did:plc:viewer", followsCount: initial.count)
      #expect(service.seedRequests == [24, 50])
    }
    #expect(!model.featuredCommunities.isEmpty)
    #expect(model.warmStartCommunities.isEmpty)
    #expect(model.detectedOrbitClusters.isEmpty)
    #expect(model.alreadyFollowedInLineupScenes == 0)
    #expect(model.currentSelectionsPayload.isEmpty)
    #expect(model.selectedFeedURIs.isEmpty)
    #expect(model.enabledFollowDIDs.isEmpty)
    #expect(service.lastSolveInput == nil)
    #expect(service.writes == 0)
  }

  @Test("Only hydrated eligible people and feeds reach the chooser")
  @MainActor
  func eligibleSetupOptions() async throws {
    let service = MockIntelligenceService()
    service.missingDIDs = ["did:plc:synthmaker1", "did:plc:missingbench"]
    service.benchFollows = [("did:plc:missingbench", 497, "Missing")]
    service.blockedDIDs = ["did:plc:synthconvo1"]
    service.followedDIDs = ["did:plc:synthcurator1"]
    let model = SceneOnboardingViewModel(service: service)
    await model.loadInitialCatalog()
    let community = try #require(model.featuredCommunities.first)
    await model.openPeek(for: community)
    model.closePeek()
    #expect(service.lastSolveInput == nil)
    #expect(!model.canAdvanceFromExplorer)
    model.toggleCommunity(community)
    await model.advanceFromExplorerToSetup()
    let viewer = "did:plc:synthanchor1"
    let options = try #require(model.setupOptions(for: viewer))
    #expect(options.people.map(\.did) == ["did:plc:synthbackup1"])
    #expect(options.followSources == ["did:plc:synthbackup1": 497])
    #expect(options.feeds.map(\.displayName) == ["SwiftUI Craft Feed"])
    #expect(model.selectedFeedURIs.isEmpty)
    #expect(model.enabledFollowDIDs.isEmpty)
    model.closeSetup()
    #expect(model.setupOptions(for: viewer) == nil)
    #expect(model.orderedSelectedCommunityIds == [497])
    #expect(service.writes == 0)
  }

  @Test("Unknown or changed catalog generations never restore an old draft")
  @MainActor
  func catalogVersionsScopeSetup() async throws {
    let service = MockIntelligenceService()
    let model = SceneOnboardingViewModel(service: service)
    await model.loadInitialCatalog()
    model.toggleCommunity(try #require(model.featuredCommunities.first))
    var draft = model.exportExplorerSnapshot()
    await model.resetSession()
    draft.catalogVersion = nil
    await model.restoreExplorerSnapshot(draft)
    #expect(!model.canAdvanceFromExplorer)
    draft.catalogVersion = "superseded"
    await model.restoreExplorerSnapshot(draft)
    #expect(!model.canAdvanceFromExplorer)
    #expect(service.writes == 0)
  }

  @Test("Deselecting a final-step account in Peek removes it from the next solve and commit")
  @MainActor
  func deselectingFinalStepAccountInPeekClearsFollow() async throws {
    let service = MockIntelligenceService()
    let model = SceneOnboardingViewModel(service: service)
    let pickedDID = "did:plc:synthanchor1"
    await model.loadInitialCatalog()
    let community = try #require(model.featuredCommunities.first { $0.communityId == 497 })
    model.toggleCommunity(community)
    await model.advanceFromExplorerToSetup()
    model.toggleFollowAccount(pickedDID)
    model.goBackOneBeat()
    await model.openPeek(for: community)
    #expect(model.isAccountSelected(pickedDID))

    model.togglePinAuthor(did: pickedDID)
    #expect(!model.isAccountSelected(pickedDID))
    model.closePeek()
    await model.advanceFromExplorerToSetup()
    #expect(!model.enabledFollowDIDs.contains(pickedDID))
    let payload = model.makeCommitPayload(userDID: "did:plc:synthviewer")
    #expect(payload.didsToFollow.isEmpty)
  }

  @Test("Failed or stale recommendations disappear, and retry is read-only")
  @MainActor
  func retryAndDismissSetup() async throws {
    let service = MockIntelligenceService()
    let model = SceneOnboardingViewModel(service: service)
    await model.loadInitialCatalog()
    let viewer = "did:plc:testviewer"
    model.toggleCommunity(try #require(model.featuredCommunities.first))
    await model.advanceFromExplorerToSetup()
    #expect(model.setupOptions(for: viewer) != nil)
    service.failSolve = true
    await model.solveStartingLineup()
    #expect(model.errorBannerMessage != nil)
    #expect(model.setupOptions(for: viewer) == nil)
    service.failSolve = false
    service.solveVersion = "new-catalog"
    await model.solveStartingLineup()
    #expect(model.errorBannerMessage != nil)
    #expect(model.setupOptions(for: viewer) == nil)
    #expect(model.catalogNeedsRefresh)
    service.catalogVersion = service.solveVersion
    await model.reloadInitialCatalog()
    #expect(!model.canAdvanceFromExplorer)
    service.omitFeeds = true
    model.toggleCommunity(try #require(model.featuredCommunities.first))
    await model.advanceFromExplorerToSetup()
    #expect(model.errorBannerMessage == nil)
    let options = try #require(model.setupOptions(for: viewer))
    #expect(options.feeds.isEmpty)
    service.solveStarted = { [weak model] in model?.closeSetup() }
    await model.solveStartingLineup()
    #expect(model.setupOptions(for: viewer) == nil)
    #expect(!model.isSolvingBundle)
    #expect(!model.hasPreparedSetup)
    #expect(model.lineupFollows.isEmpty)
    #expect(service.writes == 0)
  }

  @Test("A debounced search reaches the catalog and a failed search cannot leave a stale choice")
  @MainActor
  func debouncedCommunitySearch() async throws {
    let service = MockIntelligenceService()
    let model = try Self.everydayViewModel(service)
    await model.loadInitialCatalog()
    model.updateSearchQuery("Indie")
    model.updateSearchQuery("chickens")
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while model.isSearching, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(15))
    }
    #expect(!model.isSearching)
    #expect(service.searchQueries == ["chickens"])
    #expect(model.displayedCommunities.map(\.communityId) == [90004])
    service.failSearch = true
    await Self.search(model, "Indie")
    #expect(model.searchErrorMessage != nil)
    #expect(model.displayedCommunities.isEmpty)
    service.failSearch = false
    await model.performSearchNow()
    #expect(model.searchErrorMessage == nil)
    #expect(model.displayedCommunities.map(\.communityId) == [2421])
    #expect(service.writes == 0)
  }

  @Test("Resumed setup retains the final-step choices to uncheck, select, and clear accounts")
  @MainActor
  func explorerSnapshotKeepsFinalStepAccountChoices() async throws {
    let original = SceneOnboardingViewModel(service: MockIntelligenceService())
    await original.loadInitialCatalog()
    let community = try #require(original.featuredCommunities.first { $0.communityId == 497 })
    original.toggleCommunity(community)
    original.togglePinAuthor(did: "did:plc:synthanchor1")
    await original.advanceFromExplorerToSetup()
    original.toggleFollowAccount("did:plc:synthanchor1")
    original.toggleFollowAccount("did:plc:synthconvo1")

    let resumed = SceneOnboardingViewModel(service: MockIntelligenceService())
    await resumed.loadInitialCatalog()
    await resumed.restoreExplorerSnapshot(original.exportExplorerSnapshot())
    await resumed.advanceFromExplorerToSetup()
    #expect(resumed.enabledFollowDIDs == ["did:plc:synthconvo1"])

    original.setFeedsOnlyMode(true)
    let cleared = SceneOnboardingViewModel(service: MockIntelligenceService())
    await cleared.loadInitialCatalog()
    await cleared.restoreExplorerSnapshot(original.exportExplorerSnapshot())
    await cleared.advanceFromExplorerToSetup()
    #expect(cleared.isFeedsOnlyMode)
    #expect(cleared.enabledFollowDIDs.isEmpty)
  }

  @Test("Individual follow edits notify the setup draft observer")
  @MainActor
  func editingFollowNotifiesExplorerSnapshotObserver() {
    let model = SceneOnboardingViewModel(service: MockIntelligenceService())
    let changed = Mutex(false)
    withObservationTracking { _ = model.exportExplorerSnapshot() } onChange: {
      changed.withLock { $0 = true }
    }

    model.toggleFollowAccount("did:plc:synthanchor1")

    #expect(changed.withLock { $0 })
  }

  @Test("Manual repost choices and account swaps survive a second solve and resume")
  @MainActor
  func explorerSnapshotKeepsRepostChoicesAndSwaps() async throws {
    let original = SceneOnboardingViewModel(service: MockIntelligenceService())
    await original.loadInitialCatalog()
    let community = try #require(original.featuredCommunities.first { $0.communityId == 497 })
    let anchor = "did:plc:synthanchor1"
    let curator = "did:plc:synthcurator1"
    let replaced = "did:plc:synthconvo1"
    original.toggleCommunity(community)
    await original.advanceFromExplorerToSetup()
    #expect(!original.originalsOnlyDIDs.contains(anchor))
    #expect(original.originalsOnlyDIDs.contains(curator))

    original.toggleFollowAccount(anchor)
    original.toggleFollowAccount(curator)
    original.toggleOriginalsOnly(for: anchor)
    original.toggleOriginalsOnly(for: curator)
    await original.excludeAndSwapAccount(replaced)
    #expect(original.originalsOnlyDIDs == [anchor])

    let resumedService = MockIntelligenceService()
    let resumed = SceneOnboardingViewModel(service: resumedService)
    await resumed.loadInitialCatalog()
    await resumed.restoreExplorerSnapshot(original.exportExplorerSnapshot())
    await resumed.advanceFromExplorerToSetup()
    #expect(resumedService.lastSolveInput?.excludedDids?.map { $0.didString() } == [replaced])
    #expect(resumed.originalsOnlyDIDs == [anchor])
    let payload = resumed.makeCommitPayload(userDID: "did:plc:synthviewer")
    #expect(payload.originalsOnlyDIDs == [anchor])
  }

  @Test("A manual repost choice survives resuming account-only setup")
  @MainActor
  func explorerSnapshotKeepsAccountOnlyRepostChoice() async {
    let original = SceneOnboardingViewModel(service: MockIntelligenceService())
    let pickedDID = "did:plc:synthanchor1"
    original.togglePinAuthor(did: pickedDID)
    await original.advanceFromExplorerToSetup()
    original.toggleOriginalsOnly(for: pickedDID)

    let resumed = SceneOnboardingViewModel(service: MockIntelligenceService())
    await resumed.restoreExplorerSnapshot(original.exportExplorerSnapshot())
    await resumed.advanceFromExplorerToSetup()
    #expect(resumed.activeOriginalsOnlyCount == 1)
    #expect(resumed.originalsOnlyDIDs == [pickedDID])
  }

  @Test("Resumed setup restores only an explicit feed choice")
  @MainActor
  func explorerSnapshotKeepsFeedChoices() async throws {
    let original = try Self.everydayViewModel()
    await Self.search(original, "holiday movie")
    original.addCurrentSearchAsTopic()
    await original.advanceFromExplorerToSetup()
    original.togglePinnedFeed(Self.cozyTVFeedURI)
    #expect(!original.selectedFeedURIs.contains(OnboardingFirstPartyFeeds.discoverFeedURI))

    let resumed = try Self.everydayViewModel()
    await resumed.restoreExplorerSnapshot(original.exportExplorerSnapshot())
    await resumed.advanceFromExplorerToSetup()
    #expect(!resumed.selectedFeedURIs.contains(OnboardingFirstPartyFeeds.discoverFeedURI))
    #expect(resumed.selectedFeedURIs.contains(Self.cozyTVFeedURI))
  }

  @Test("Resumed setup solves using the saved pace and global repost filter")
  @MainActor
  func explorerSnapshotKeepsTasteControls() async throws {
    let original = SceneOnboardingViewModel(service: MockIntelligenceService())
    await original.loadInitialCatalog()
    let community = try #require(original.featuredCommunities.first { $0.communityId == 497 })
    original.toggleCommunity(community)
    await original.advanceFromExplorerToSetup()
    await original.updatePace(.value_lively)
    await original.setSmartRepostTamer(false)

    let encoded = try JSONEncoder().encode(original.exportExplorerSnapshot())
    let snapshot = try JSONDecoder().decode(OnboardingManager.ExplorerSelectionSnapshot.self, from: encoded)
    let resumedService = MockIntelligenceService()
    let resumed = SceneOnboardingViewModel(service: resumedService)
    await resumed.loadInitialCatalog()
    await resumed.restoreExplorerSnapshot(snapshot)
    await resumed.advanceFromExplorerToSetup()
    #expect(resumedService.lastSolveInput?.controls?.pace == .value_lively)
    #expect(resumedService.lastSolveInput?.controls?.originalsOnlyForHeavyReposters == false)
  }

  @Test("Explorer snapshot persists and restores chosen groups, lenses, topics, and pins when resuming Step 2")
  @MainActor
  func explorerSnapshotPersistsAndRestoresForResumedSetup() async throws {
    let suiteName = "blue.catbird.test.explorer.snapshot.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let onboardingManager = OnboardingManager(userDefaults: defaults)
    let did = "did:plc:resumedviewer"

    let vm1 = try Self.everydayViewModel()
    await vm1.loadInitialCatalog()

    let swiftScene = try #require(vm1.featuredCommunities.first { $0.communityId == 497 })
    let gameScene = try #require(vm1.featuredCommunities.first { $0.communityId == 2421 })
    vm1.toggleCommunity(swiftScene)
    vm1.toggleHeartBoost(for: gameScene)
    let cooking = try #require(OnboardingTopicFeed.collect(from: try Self.everydayCommunities(), names: [:]).last)
    vm1.toggleTopicFeed(cooking)
    await Self.search(vm1, "holiday movie")
    vm1.addCurrentSearchAsTopic()
    vm1.togglePinAuthor(did: "did:plc:synthanchor1")

    onboardingManager.saveExplorerSnapshot(vm1.exportExplorerSnapshot(), for: did)
    onboardingManager.saveStep(2, for: did)

    // Simulate app restart resuming onboarding at Step 2 with a fresh ViewModel
    let mock2 = MockIntelligenceService()
    let vm2 = try Self.everydayViewModel(mock2)
    await vm2.loadInitialCatalog()
    let saved = try #require(onboardingManager.savedExplorerSnapshot(for: did))
    await vm2.restoreExplorerSnapshot(saved)
    await vm2.advanceFromExplorerToSetup()

    #expect(vm2.orderedSelectedCommunityIds == [497, 2421])
    #expect(vm2.selectionWeight(for: 497) == 1)
    #expect(vm2.selectionWeight(for: 2421) == 2)
    #expect(vm2.selectedTopicFeedURIs == [Self.cookingFeedURI])
    #expect(vm2.activeTopicFeedURIs == [Self.cookingFeedURI, Self.cozyTVFeedURI])
    #expect(vm2.enabledFollowDIDs == ["did:plc:synthanchor1"])
    #expect(!vm2.lineupFollows.isEmpty)
    #expect(mock2.lastSolveInput?.selections.map(\.communityId) == [497, 2421])

    onboardingManager.completeWelcomeOnboarding(for: did)
    #expect(onboardingManager.savedExplorerSnapshot(for: did) == nil)
  }

  // MARK: - Bounded Concurrency, Batch Cache Lookups & Atomic Commit Tests

  @Test("hydratePostsWithClient runs up to 4 concurrent chunks, preserves order, and uses O(1) cache hops")
  @MainActor
  func hydratePostsRunsBoundedConcurrentChunksPreservesOrderAndUsesO1CacheHops() async throws {
    let server = OnboardingHydrationStubProtocol.makeServer(delaySeconds: 0.04)
    defer { OnboardingHydrationStubProtocol.release(server) }
    let client = try await ModerationStateNetworkHook.withProtocol(OnboardingHydrationStubProtocol.self) {
      await ATProtoClient(baseURL: server.baseURL)
    }

    let uris = try (0..<125).map { idx in
      try ATProtocolURI(uriString: "at://did:plc:hydratepost\(idx)/app.bsky.feed.post/3lpost\(idx)")
    }
    let cache = OnboardingHydrationCache()

    let first = await LiveCatbirdIntelligenceService.hydratePostsWithClient(
      client: client,
      cache: cache,
      currentUserDID: "did:plc:viewer",
      uris: uris,
      attributionByURI: [:],
      interBatchDelayMs: 0
    )

    #expect(first.count == 125)
    #expect(first.map(\.uri) == uris.map { $0.uriString() })
    #expect(server.requestCount(for: "/xrpc/app.bsky.feed.getPosts") == 5)
    #expect(server.maxInFlight(for: "/xrpc/app.bsky.feed.getPosts") > 1)
    #expect(server.maxInFlight(for: "/xrpc/app.bsky.feed.getPosts") <= LiveCatbirdIntelligenceService.maxConcurrentHydrationBatches)
    #expect(await cache.lookupCount == 1)
    #expect(await cache.storeCount == 1)

    let second = await LiveCatbirdIntelligenceService.hydratePostsWithClient(
      client: client,
      cache: cache,
      currentUserDID: "did:plc:viewer",
      uris: uris,
      attributionByURI: [:],
      interBatchDelayMs: 0
    )

    #expect(second.map(\.uri) == uris.map { $0.uriString() })
    #expect(server.requestCount(for: "/xrpc/app.bsky.feed.getPosts") == 5)
    #expect(await cache.lookupCount == 2)
    #expect(await cache.storeCount == 1)
  }

  @Test("hydrateProfilesWithClient runs up to 4 concurrent chunks and uses O(1) cache hops")
  @MainActor
  func hydrateProfilesRunsBoundedConcurrentChunksAndUsesO1CacheHops() async throws {
    let server = OnboardingHydrationStubProtocol.makeServer(delaySeconds: 0.04)
    defer { OnboardingHydrationStubProtocol.release(server) }
    let client = try await ModerationStateNetworkHook.withProtocol(OnboardingHydrationStubProtocol.self) {
      await ATProtoClient(baseURL: server.baseURL)
    }

    let dids = try (0..<125).map { try DID(didString: "did:plc:hydrateprof\($0)") }
    let cache = OnboardingHydrationCache()

    let hydrated = await LiveCatbirdIntelligenceService.hydrateProfilesWithClient(
      client: client,
      cache: cache,
      currentUserDID: "did:plc:viewer",
      dids: dids,
      interBatchDelayMs: 0
    )

    #expect(hydrated.count == 125)
    for did in dids {
      #expect(hydrated[did.didString()] != nil)
    }
    #expect(server.requestCount(for: "/xrpc/app.bsky.actor.getProfiles") == 5)
    #expect(server.maxInFlight(for: "/xrpc/app.bsky.actor.getProfiles") > 1)
    #expect(server.maxInFlight(for: "/xrpc/app.bsky.actor.getProfiles") <= LiveCatbirdIntelligenceService.maxConcurrentHydrationBatches)
    #expect(await cache.lookupCount == 1)
    #expect(await cache.storeCount == 1)
  }

  @Test("hydrateFeedsWithClient runs up to 4 concurrent chunks, preserves order, and uses O(1) cache hops")
  @MainActor
  func hydrateFeedsRunsBoundedConcurrentChunksPreservesOrderAndUsesO1CacheHops() async throws {
    let server = OnboardingHydrationStubProtocol.makeServer(delaySeconds: 0.04)
    defer { OnboardingHydrationStubProtocol.release(server) }
    let client = try await ModerationStateNetworkHook.withProtocol(OnboardingHydrationStubProtocol.self) {
      await ATProtoClient(baseURL: server.baseURL)
    }

    let recommended = try (0..<125).map { idx in
      BlueCatbirdOnboardingDefs.RecommendedFeed(
        uri: try ATProtocolURI(uriString: "at://did:plc:feedcreator\(idx)/app.bsky.feed.generator/feed\(idx)"),
        communityId: idx + 1,
        communityTitle: "Community \(idx)"
      )
    }
    let cache = OnboardingHydrationCache()

    let hydrated = await LiveCatbirdIntelligenceService.hydrateFeedsWithClient(
      client: client,
      cache: cache,
      recommended: recommended,
      interBatchDelayMs: 0
    )

    #expect(hydrated.count == 125)
    #expect(hydrated.map(\.uri) == recommended.map { $0.uri.uriString() })
    #expect(server.requestCount(for: "/xrpc/app.bsky.feed.getFeedGenerators") == 5)
    #expect(server.maxInFlight(for: "/xrpc/app.bsky.feed.getFeedGenerators") > 1)
    #expect(server.maxInFlight(for: "/xrpc/app.bsky.feed.getFeedGenerators") <= LiveCatbirdIntelligenceService.maxConcurrentHydrationBatches)
    #expect(await cache.lookupCount == 1)
    #expect(await cache.storeCount == 1)
  }

  @Test("hydrateStarterPacksWithClient runs up to 4 concurrent chunks, preserves order, and uses O(1) cache hops")
  @MainActor
  func hydrateStarterPacksRunsBoundedConcurrentChunksPreservesOrderAndUsesO1CacheHops() async throws {
    let server = OnboardingHydrationStubProtocol.makeServer(delaySeconds: 0.04)
    defer { OnboardingHydrationStubProtocol.release(server) }
    let client = try await ModerationStateNetworkHook.withProtocol(OnboardingHydrationStubProtocol.self) {
      await ATProtoClient(baseURL: server.baseURL)
    }

    let recommended = try (0..<125).map { idx in
      BlueCatbirdOnboardingDefs.RecommendedStarterPack(
        uri: try ATProtocolURI(uriString: "at://did:plc:packcreator\(idx)/app.bsky.graph.starterpack/pack\(idx)"),
        communityId: idx + 1,
        communityTitle: "Pack Community \(idx)"
      )
    }
    let cache = OnboardingHydrationCache()

    let hydrated = await LiveCatbirdIntelligenceService.hydrateStarterPacksWithClient(
      client: client,
      cache: cache,
      recommended: recommended,
      interBatchDelayMs: 0
    )

    #expect(hydrated.count == 125)
    #expect(hydrated.map(\.uri) == recommended.map { $0.uri.uriString() })
    #expect(server.requestCount(for: "/xrpc/app.bsky.graph.getStarterPacks") == 5)
    #expect(server.maxInFlight(for: "/xrpc/app.bsky.graph.getStarterPacks") > 1)
    #expect(server.maxInFlight(for: "/xrpc/app.bsky.graph.getStarterPacks") <= LiveCatbirdIntelligenceService.maxConcurrentHydrationBatches)
    #expect(await cache.lookupCount == 1)
    #expect(await cache.storeCount == 1)
  }

  @Test("hydratePostsWithClient aborts without caching when viewer context invalidates mid-flight")
  @MainActor
  func hydratePostsAbortsCleanlyWhenViewerContextInvalidatesMidFlight() async throws {
    let server = OnboardingHydrationStubProtocol.makeServer(delaySeconds: 0.02)
    defer { OnboardingHydrationStubProtocol.release(server) }
    let client = try await ModerationStateNetworkHook.withProtocol(OnboardingHydrationStubProtocol.self) {
      await ATProtoClient(baseURL: server.baseURL)
    }

    let uris = try (0..<60).map { idx in
      try ATProtocolURI(uriString: "at://did:plc:abortpost\(idx)/app.bsky.feed.post/3labort\(idx)")
    }
    let cache = OnboardingHydrationCache()
    let calls = Mutex(0)

    let hydrated = await LiveCatbirdIntelligenceService.hydratePostsWithClient(
      client: client,
      cache: cache,
      currentUserDID: "did:plc:viewer",
      uris: uris,
      attributionByURI: [:],
      interBatchDelayMs: 0,
      validateViewerContext: {
        calls.withLock { count in
          count += 1
          return count <= 2
        }
      }
    )

    #expect(hydrated.isEmpty)
    #expect(await cache.storeCount == 0)
  }

  @Test("commitLineup pins multiple feeds using one getPreferences and one putPreferences round-trip")
  @MainActor
  func commitLineupPinsMultipleFeedsInSingleServerPreferencesRoundTrip() async throws {
    let did = "did:plc:commitlineuptest"
    let namespace = "blue.catbird.test.commitlineup.\(UUID().uuidString)"
    let storage = KeychainStorage(namespace: namespace)
    let server = ModerationStateProtocol.makeServer()
    let pendingStore = FeedLibraryPendingStore()
    pendingStore.clear(accountDID: did)

    let account = Account(did: did, handle: "commit.test", pdsURL: server.baseURL)
    let session = Session(
      accessToken: "fixture-commit",
      refreshToken: "refresh-commit",
      createdAt: Date(),
      expiresIn: 7200,
      tokenType: .dpop,
      did: did
    )
    try await storage.saveDPoPKey(P256.Signing.PrivateKey(), for: did)
    try await storage.saveAccount(account, for: did)
    try await storage.saveSession(session, for: did)
    try await storage.saveCurrentDID(did)

    let clientResult = try await ModerationStateNetworkHook.withProtocol(ModerationStateProtocol.self) {
      do {
        let client = try await ATProtoClient(
          baseURL: server.baseURL,
          oauthConfig: OAuthConfig(
            clientId: "test-client",
            redirectUri: "http://127.0.0.1/callback",
            scope: "atproto"
          ),
          namespace: namespace,
          authMode: .publicOAuth
        )
        return Result<ATProtoClient, Error>.success(client)
      } catch {
        return .failure(error)
      }
    }
    let client = try clientResult.get()

    let container = try ModelContainer(
      for: AppSettingsModel.self, Preferences.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    )
    TestSettingsStores.retain(container)
    container.mainContext.insert(AppSettingsModel(accountDID: did))
    try container.mainContext.save()

    let appState = AppState(userDID: did, client: client, regulatoryChecker: ModerationStateNoAgePrompt())
    appState.initializePreferencesManager(with: container.mainContext)
    appState.preferencesManager.updateClient(client)
    defer {
      appState.cleanup()
      ModerationStateProtocol.release(server)
      pendingStore.clear(accountDID: did)
    }

    let feedURIs = (0..<4).map { "at://did:plc:feedcreator\($0)/app.bsky.feed.generator/pinned\($0)" }
    let service = LiveCatbirdIntelligenceService(appState: appState, client: client)

    let receipt = try await service.commitLineup(
      followDIDs: [],
      originalsOnlyDIDs: [],
      pinnedFeedURIs: feedURIs
    )

    try? await storage.deleteSession(for: did)
    try? await storage.deleteAccount(for: did)
    try? await storage.deleteDPoPKey(for: did)
    try? await storage.saveCurrentDID("")

    #expect(receipt.pinnedFeedsCount == 4)
    #expect(server.requests(forPath: "app.bsky.actor.getPreferences").count == 1)
    #expect(server.requests(forPath: "app.bsky.actor.putPreferences").count == 1)
    for uri in feedURIs {
      #expect(appState.feedLibraryActions.pinnedFeeds.contains(uri))
    }
  }

  @Test("restoreExplorerSnapshot fetches uncached communities concurrently up to 6, tolerates failures, and preserves order")
  @MainActor
  func restoreExplorerSnapshotFetchesUncachedCommunitiesConcurrentlyWithCapAndOrder() async throws {
    let failingIds: Set<Int> = [1004, 1009]
    let tracker = ConcurrentCommunityFetchTracker(failingIds: failingIds, delayMilliseconds: 35)
    let service = ConcurrentRestoreIntelligenceService(tracker: tracker)
    let vm = SceneOnboardingViewModel(service: service)
    await vm.loadInitialCatalog()

    // 497 and 2421 are already cached by loadInitialCatalog(); 1001...1012 are uncached (12 total, 2 fail).
    let expectedOrder = [497, 1001, 1002, 1003, 1004, 1005, 1006, 2421, 1007, 1008, 1009, 1010, 1011, 1012]
    let picks = expectedOrder.enumerated().map { idx, cid in
      OnboardingManager.ExplorerSelectionSnapshot.PickedCommunity(
        communityId: cid,
        weight: idx.isMultiple(of: 2) ? 2 : 1
      )
    }
    var snapshot = OnboardingManager.ExplorerSelectionSnapshot(
      communities: picks,
      topicLensSlugs: [],
      customTopics: [],
      pinnedDIDs: []
    )

    snapshot.catalogVersion = vm.catalogVersion
    await vm.restoreExplorerSnapshot(snapshot)

    let stats = await tracker.stats()
    #expect(stats.requestedIds.count == 12)
    #expect(!stats.requestedIds.contains(497))
    #expect(!stats.requestedIds.contains(2421))
    #expect(stats.maxInFlight > 1)
    #expect(stats.maxInFlight <= SceneOnboardingViewModel.maxConcurrentRestoreCommunityFetches)
    #expect(vm.orderedSelectedCommunityIds == expectedOrder.filter { !failingIds.contains($0) })

    for cid in expectedOrder where !failingIds.contains(cid) {
      #expect(vm.knownCommunitiesById[cid] != nil)
    }
    for cid in failingIds {
      #expect(vm.knownCommunitiesById[cid] == nil)
    }
  }
}

// MARK: - Concurrency Test Doubles

private actor ConcurrentCommunityFetchTracker {
  struct Stats: Sendable {
    let requestedIds: [Int]
    let maxInFlight: Int
  }

  private let failingIds: Set<Int>
  private let delayMilliseconds: UInt64
  private var inFlight = 0
  private var maxInFlight = 0
  private var requestedIds: [Int] = []

  init(failingIds: Set<Int>, delayMilliseconds: UInt64) {
    self.failingIds = failingIds
    self.delayMilliseconds = delayMilliseconds
  }

  func beginFetch(communityId: Int) -> Bool {
    requestedIds.append(communityId)
    inFlight += 1
    if inFlight > maxInFlight {
      maxInFlight = inFlight
    }
    return failingIds.contains(communityId)
  }

  func endFetch() {
    inFlight -= 1
  }

  func delay() -> UInt64 { delayMilliseconds }

  func stats() -> Stats {
    Stats(requestedIds: requestedIds, maxInFlight: maxInFlight)
  }
}

private final class ConcurrentRestoreIntelligenceService: CatbirdIntelligenceServicing {
  private let tracker: ConcurrentCommunityFetchTracker

  init(tracker: ConcurrentCommunityFetchTracker) {
    self.tracker = tracker
  }

  func fetchSeedFollowDIDs(limit: Int) async -> [String] { [] }

  func getCatalog(
    seedFollowDIDs: [String],
    query: String?,
    macroCategory: String?,
    limit: Int
  ) async throws -> BlueCatbirdOnboardingGetCatalog.Output {
    let c1 = try OnboardingIntelligenceTests.makeCommunity(id: 497, title: "Cached One")
    let c2 = try OnboardingIntelligenceTests.makeCommunity(id: 2421, title: "Cached Two")
    return BlueCatbirdOnboardingGetCatalog.Output(
      catalogVersion: "s17_rev6_synth",
      totalCommunities: 20,
      scenes: [],
      featuredCommunities: [c1, c2],
      warmStartCommunities: []
    )
  }

  func listCommunities(
    query: String?,
    macroCategory: String?,
    sceneSlug: String?,
    limit: Int,
    cursor: String?
  ) async throws -> BlueCatbirdIntelListCommunities.Output {
    BlueCatbirdIntelListCommunities.Output(
      catalogVersion: "s17_rev6_synth",
      totalCount: 0,
      cursor: nil,
      scenes: [],
      communities: []
    )
  }

  func getCommunity(communityId: Int) async throws -> BlueCatbirdIntelGetCommunity.Output {
    let shouldFail = await tracker.beginFetch(communityId: communityId)
    let delayMs = await tracker.delay()
    try? await Task.sleep(for: .milliseconds(delayMs))
    await tracker.endFetch()
    if shouldFail {
      throw CatbirdIntelligenceError.serviceUnavailable
    }
    let community = try OnboardingIntelligenceTests.makeCommunity(
      id: communityId,
      title: "Restored Community \(communityId)"
    )
    return BlueCatbirdIntelGetCommunity.Output(
      catalogVersion: "s17_rev6_synth",
      community: community,
      members: [],
      samplePosts: [],
      neighborCommunities: [],
      defaultLineupCount: nil,
      boostedLineupCount: nil
    )
  }

  func getCalibrationSwipes(
    selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
    seedFollowDIDs: [String],
    maxSwipes: Int
  ) async throws -> BlueCatbirdOnboardingGetCalibrationSwipes.Output {
    throw CatbirdIntelligenceError.serviceUnavailable
  }

  func previewTimeline(
    selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
    swipes: [BlueCatbirdOnboardingDefs.CalibrationSwipeAnswer],
    controls: BlueCatbirdOnboardingDefs.BundleControls,
    limit: Int
  ) async throws -> BlueCatbirdOnboardingPreviewTimeline.Output {
    throw CatbirdIntelligenceError.serviceUnavailable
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

  @MainActor
  func commitLineup(
    followDIDs: [String],
    originalsOnlyDIDs: Set<String>,
    pinnedFeedURIs: [String]
  ) async throws -> OnboardingCommitReceipt {
    OnboardingCommitReceipt(followedCount: 0, batchCount: 0, originalsOnlyCount: 0, pinnedFeedsCount: 0)
  }
}

private final class OnboardingHydrationStubServer: Sendable {
  private struct Metrics {
    var inFlightByPath: [String: Int] = [:]
    var maxInFlightByPath: [String: Int] = [:]
    var requestCountByPath: [String: Int] = [:]
  }

  let port: Int
  let baseURL: URL
  let delaySeconds: TimeInterval

  private let metrics = Mutex(Metrics())

  init(port: Int, delaySeconds: TimeInterval) {
    self.port = port
    self.baseURL = URL(string: "http://127.0.0.1:\(port)")!
    self.delaySeconds = delaySeconds
  }

  func beginRequest(path: String) {
    metrics.withLock { state in
      state.requestCountByPath[path, default: 0] += 1
      let active = state.inFlightByPath[path, default: 0] + 1
      state.inFlightByPath[path] = active
      if active > state.maxInFlightByPath[path, default: 0] {
        state.maxInFlightByPath[path] = active
      }
    }
  }

  func endRequest(path: String) {
    metrics.withLock { state in
      state.inFlightByPath[path] = max(0, state.inFlightByPath[path, default: 1] - 1)
    }
  }

  func requestCount(for path: String) -> Int {
    metrics.withLock { $0.requestCountByPath[path, default: 0] }
  }

  func maxInFlight(for path: String) -> Int {
    metrics.withLock { $0.maxInFlightByPath[path, default: 0] }
  }

  func buildResponse(path: String, queryItems: [URLQueryItem]) -> (Int, Data) {
    switch path {
    case "/xrpc/app.bsky.feed.getPosts":
      let uris = queryItems.filter { $0.name == "uris" }.compactMap(\.value).reversed()
      let posts: [[String: Any]] = uris.map { uri in
        let authorDID = uri.split(separator: "/").dropFirst().first.map(String.init) ?? "did:plc:author"
        return [
          "uri": uri,
          "cid": CID.fromDAGCBOR(Data(uri.utf8)).string,
          "author": ["did": authorDID, "handle": "author.test"],
          "record": [
            "$type": "app.bsky.feed.post",
            "text": "Hydrated sample \(uri)",
            "createdAt": "2026-01-01T00:00:00.000Z"
          ],
          "indexedAt": "2026-01-01T00:00:00.000Z"
        ]
      }
      return (200, (try? JSONSerialization.data(withJSONObject: ["posts": posts])) ?? Data())

    case "/xrpc/app.bsky.actor.getProfiles":
      let actors = queryItems.filter { $0.name == "actors" }.compactMap(\.value).reversed()
      let profiles: [[String: Any]] = actors.map { did in
        [
          "did": did,
          "handle": "user.test",
          "displayName": "User \(did)"
        ]
      }
      return (200, (try? JSONSerialization.data(withJSONObject: ["profiles": profiles])) ?? Data())

    case "/xrpc/app.bsky.feed.getFeedGenerators":
      let feedURIs = queryItems.filter { $0.name == "feeds" }.compactMap(\.value).reversed()
      let feeds: [[String: Any]] = feedURIs.map { uri in
        let creatorDID = uri.split(separator: "/").dropFirst().first.map(String.init) ?? "did:plc:creator"
        return [
          "uri": uri,
          "cid": CID.fromDAGCBOR(Data(uri.utf8)).string,
          "did": creatorDID,
          "creator": ["did": creatorDID, "handle": "creator.test"],
          "displayName": "Feed \(uri)",
          "description": "Synthetic feed description",
          "likeCount": 10,
          "indexedAt": "2026-01-01T00:00:00.000Z"
        ]
      }
      return (200, (try? JSONSerialization.data(withJSONObject: ["feeds": feeds])) ?? Data())

    case "/xrpc/app.bsky.graph.getStarterPacks":
      let packURIs = queryItems.filter { $0.name == "uris" }.compactMap(\.value).reversed()
      let packs: [[String: Any]] = packURIs.map { uri in
        let creatorDID = uri.split(separator: "/").dropFirst().first.map(String.init) ?? "did:plc:creator"
        return [
          "uri": uri,
          "cid": CID.fromDAGCBOR(Data(uri.utf8)).string,
          "record": [
            "$type": "app.bsky.graph.starterpack",
            "name": "Pack \(uri)",
            "list": "at://\(creatorDID)/app.bsky.graph.list/packlist",
            "createdAt": "2026-01-01T00:00:00.000Z"
          ],
          "creator": ["did": creatorDID, "handle": "creator.test"],
          "joinedAllTimeCount": 42,
          "indexedAt": "2026-01-01T00:00:00.000Z"
        ]
      }
      return (200, (try? JSONSerialization.data(withJSONObject: ["starterPacks": packs])) ?? Data())

    default:
      return (404, Data(#"{"error":"NotFound"}"#.utf8))
    }
  }
}

private final class OnboardingHydrationStubProtocol: URLProtocol, @unchecked Sendable {
  private static let lock = NSLock()
  nonisolated(unsafe) private static var servers: [Int: OnboardingHydrationStubServer] = [:]
  nonisolated(unsafe) private static var nextPort = 42_000

  static func makeServer(delaySeconds: TimeInterval = 0.03) -> OnboardingHydrationStubServer {
    lock.withLock {
      nextPort += 1
      let server = OnboardingHydrationStubServer(port: nextPort, delaySeconds: delaySeconds)
      servers[nextPort] = server
      return server
    }
  }

  static func release(_ server: OnboardingHydrationStubServer) {
    lock.withLock { _ = servers.removeValue(forKey: server.port) }
  }

  override class func canInit(with request: URLRequest) -> Bool {
    ["http", "https"].contains(request.url?.scheme?.lowercased() ?? "")
  }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  private let deliveryLock = NSLock()
  private var isCompleted = false
  private var activeServer: OnboardingHydrationStubServer?
  private var activePath: String?

  override func startLoading() {
    guard let url = request.url, url.host == "127.0.0.1", let port = url.port,
          let server = Self.lock.withLock({ Self.servers[port] }) else {
      client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
      return
    }
    let path = url.path
    let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    deliveryLock.withLock {
      activeServer = server
      activePath = path
    }
    server.beginRequest(path: path)

    let deliver: @Sendable () -> Void = { [weak self] in
      guard let self else { return }
      let shouldDeliver = self.deliveryLock.withLock { () -> Bool in
        guard !self.isCompleted else { return false }
        self.isCompleted = true
        return true
      }
      guard shouldDeliver else { return }
      let (status, data) = server.buildResponse(path: path, queryItems: queryItems)
      server.endRequest(path: path)
      guard let response = HTTPURLResponse(
        url: url,
        statusCode: status,
        httpVersion: nil,
        headerFields: ["Content-Type": "application/json"]
      ) else {
        self.client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
        return
      }
      self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      self.client?.urlProtocol(self, didLoad: data)
      self.client?.urlProtocolDidFinishLoading(self)
    }

    DispatchQueue.global(qos: .userInitiated).asyncAfter(
      deadline: .now() + server.delaySeconds,
      execute: deliver
    )
  }

  override func stopLoading() {
    let cleanup: (OnboardingHydrationStubServer, String)? = deliveryLock.withLock {
      guard !isCompleted else { return nil }
      isCompleted = true
      guard let server = activeServer, let path = activePath else { return nil }
      return (server, path)
    }
    if let (server, path) = cleanup {
      server.endRequest(path: path)
    }
  }
}
