#if DEBUG
import Foundation
import Petrel
import PetrelCatbird
import SwiftData
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Disposable, unauthenticated DEBUG presentation fixture for exercising the streamlined 3-step
/// `WelcomeOnboardingView` (Profile -> Unified Topics & Scenes -> Feeds-First + Compact Voices)
/// across Light, Dim, and True Black themes, either offline (`--intel-offline`) or against a
/// local `catbird-intel` XRPC server.
@MainActor
struct OnboardingIntelligenceUIFixture: View {
  static let launchArgument = "--onboarding-intel-ui-fixture"

  @State private var appState: AppState?
  @State private var sceneContext: SceneNavigationContext?
  @State private var container: ModelContainer?
  @State private var viewModel: SceneOnboardingViewModel?
  @State private var failure: String?

  private let arguments = ProcessInfo.processInfo.arguments

  private var useOfflineShowcase: Bool {
    arguments.contains("--intel-offline") || argumentValue(prefix: "--intel-origin=") == nil
  }

  private var intelOriginURL: URL {
    let raw = argumentValue(prefix: "--intel-origin=") ?? "http://127.0.0.1:3210"
    return URL(string: raw) ?? URL(string: "http://127.0.0.1:3210")!
  }

  private var debugViewerDIDArg: String? {
    argumentValue(prefix: "--intel-debug-viewer-did=").flatMap { $0.hasPrefix("did:") ? $0 : nil }
  }

  private var initialBeatArg: String {
    argumentValue(prefix: "--intel-initial-beat=") ?? "explorer"
  }

  private var themeModeArg: String {
    if arguments.contains("--intel-true-black") { return "black" }
    if arguments.contains("--intel-dark") { return "dim" }
    return argumentValue(prefix: "--intel-theme=") ?? "light"
  }

  private var searchArg: String? {
    argumentValue(prefix: "--intel-search=")
  }

  private var topicsArg: [String] {
    guard let raw = argumentValue(prefix: "--intel-topics="), !raw.isEmpty else {
      return []
    }
    return raw.split(separator: "|").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
  }

  private var openPeekArg: Int? {
    argumentValue(prefix: "--intel-open-peek=").flatMap(Int.init)
  }

  private var presetPicksArg: [(cid: Int, weight: Int)] {
    guard let raw = argumentValue(prefix: "--intel-preset-picks="), !raw.isEmpty else {
      return []
    }
    return raw.split(separator: ",").compactMap { token in
      let parts = token.split(separator: ":")
      guard let first = parts.first, let cid = Int(first) else { return nil }
      let weight = parts.count > 1 ? (Int(parts[1]) ?? 1) : 1
      return (cid, max(1, min(2, weight)))
    }
  }

  private var welcomeInitialStep: Int {
    switch initialBeatArg {
    case "avatar":
      return 0
    case "lineup", "setup":
      return 2
    default:
      return 1
    }
  }

  private var preferredScheme: ColorScheme {
    themeModeArg == "light" ? .light : .dark
  }

  var body: some View {
    Group {
      if let appState, let container, let sceneContext, let viewModel {
        WelcomeOnboardingView(
          isReplay: false,
          initialStep: welcomeInitialStep,
          preconfiguredSceneViewModel: viewModel,
          onDismissOverride: {}
        )
        .environment(appState)
        .environment(sceneContext)
        .environment(AppStateManager.shared)
        .applyAppStateEnvironment(appState)
        .applyTheme(appState.themeManager)
        .environment(\.fontManager, appState.fontManager)
        .modelContainer(container)
        .preferredColorScheme(preferredScheme)
      } else if let failure {
        CatbirdNotice(
          tone: .danger,
          title: Text(verbatim: "Onboarding Intelligence Fixture Failed"),
          message: Text(verbatim: failure)
        )
        .padding(Space.screenMargin)
        .accessibilityIdentifier("intel.fixture.failure")
      } else {
        VStack(spacing: Space.md) {
          BirdSpinner()
          Text(verbatim: "Preparing Onboarding Showcase…")
            .appFont(AppTextRole.subheadline)
        }
      }
    }
    .task { await prepare() }
    .onDisappear {
      sceneContext?.invalidate()
      appState?.cleanup()
    }
  }

  @MainActor
  private func prepare() async {
    guard appState == nil else { return }
    do {
      try Self.requireUnauthenticatedHost()
      PetrelCatbirdLexicons.register()

      let accountDID = "did:plc:intelfixture"
        + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(12)
      let suiteName = "intel.native.fixture.\(UUID().uuidString)"
      guard let defaults = UserDefaults(suiteName: suiteName) else {
        throw FixtureError.defaultsUnavailable
      }

      let modelContainer = try ModelContainer(
        for: AppSettingsModel.self, Preferences.self, DraftPost.self,
        configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
      )
      let settingsModel = AppSettingsModel(accountDID: accountDID)
      switch themeModeArg {
      case "black":
        settingsModel.theme = "dark"
        settingsModel.darkThemeMode = "black"
      case "dim":
        settingsModel.theme = "dark"
        settingsModel.darkThemeMode = "dim"
      default:
        settingsModel.theme = "light"
        settingsModel.darkThemeMode = "dim"
      }
      modelContainer.mainContext.insert(settingsModel)
      modelContainer.mainContext.insert(Preferences(accountDID: accountDID))
      try modelContainer.mainContext.save()

      let publicAppViewClient = await ATProtoClient(
        baseURL: URL(string: "https://public.api.bsky.app")!
      )
      let state = AppState(
        userDID: accountDID,
        client: publicAppViewClient,
        regulatoryChecker: NoAgePrompt()
      )
      state.composerDraftManager.configureForTesting(modelContext: modelContainer.mainContext)
      state.appSettings.initialize(with: modelContainer.mainContext, accountDID: accountDID)
      state.themeManager.applyTheme(
        theme: settingsModel.theme,
        darkThemeMode: settingsModel.darkThemeMode
      )

      let draftManager = ComposerDraftManager(
        accountDID: accountDID,
        modelContext: modelContainer.mainContext,
        defaults: defaults
      )
      let sceneID = UUID()
      let editingSession = SceneComposerEditingSession(
        manager: draftManager,
        accountDID: accountDID,
        sceneID: sceneID,
        defaults: defaults
      )
      let navContext = SceneNavigationContext(
        appState: state,
        sceneID: sceneID,
        composerEditingSession: editingSession
      )

      let service: any CatbirdIntelligenceServicing
      if useOfflineShowcase {
        service = OfflineShowcaseIntelligenceService()
      } else {
        service = LoopbackShowcaseIntelligenceService(
          intelOrigin: intelOriginURL,
          debugViewerDID: debugViewerDIDArg,
          publicAppViewClient: publicAppViewClient,
          appState: state
        )
      }

      let vm = SceneOnboardingViewModel(
        service: service,
        mode: .newAccountOnboarding,
        initialInterests: []
      )
      await vm.loadInitialCatalog()

      for topic in topicsArg {
        vm.addCustomTopic(topic)
      }

      for pick in presetPicksArg {
        let summary: BlueCatbirdIntelDefs.CommunitySummary?
        if let existing = vm.knownCommunitiesById[pick.cid] {
          summary = existing
        } else if let fetched = try? await service.getCommunity(communityId: pick.cid).community {
          summary = fetched
        } else {
          summary = nil
        }
        if let summary {
          if pick.weight >= 2 {
            vm.toggleHeartBoost(for: summary)
          } else {
            vm.toggleCommunity(summary)
          }
        }
      }

      if let query = searchArg, !query.isEmpty {
        vm.searchQuery = query
        await vm.performSearchNow()
      }

      if initialBeatArg == "lineup" || initialBeatArg == "setup" {
        await vm.advanceFromExplorerToSetup()
      } else if initialBeatArg == "calibration" {
        await vm.openOptionalTasteTuneSheet()
      }

      if let peekCid = openPeekArg {
        let summary: BlueCatbirdIntelDefs.CommunitySummary?
        if let existing = vm.knownCommunitiesById[peekCid] {
          summary = existing
        } else {
          summary = try? await service.getCommunity(communityId: peekCid).community
        }
        if let summary {
          await vm.openPeek(for: summary)
        }
      }

      self.container = modelContainer
      self.sceneContext = navContext
      self.appState = state
      self.viewModel = vm
    } catch {
      failure = error.localizedDescription
    }
  }

  private func argumentValue(prefix: String) -> String? {
    arguments.first(where: { $0.hasPrefix(prefix) })
      .map { String($0.dropFirst(prefix.count)) }
  }

  private static func requireUnauthenticatedHost() throws {
    let shared = AppStateManager.shared
    guard shared.authentication.client == nil,
          shared.authentication.state.userDID == nil,
          !shared.authentication.state.isAuthenticating,
          shared.lifecycle.appState == nil,
          shared.lifecycle.userDID == nil
    else {
      throw FixtureError.authenticatedHost
    }
  }

  private enum FixtureError: LocalizedError {
    case authenticatedHost
    case defaultsUnavailable

    var errorDescription: String? {
      switch self {
      case .authenticatedHost:
        "Use an unauthenticated simulator session when launching OnboardingIntelligenceUIFixture."
      case .defaultsUnavailable:
        "Failed to initialize isolated UserDefaults suite."
      }
    }
  }

  private struct NoAgePrompt: AgeRegulatoryChecking {
    func preflight() async -> PlatformAgeSignal {
      PlatformAgeSignal(requirement: .none, ageBand: nil, significantChangeConsentRequired: false)
    }
    #if os(iOS)
    @MainActor func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? {
      nil
    }
    #endif
  }
}

// MARK: - Deterministic Offline Showcase Service (Mom Topics + Live Scene Cards)

private struct OfflineShowcaseIntelligenceService: CatbirdIntelligenceServicing {
  private static let interiorCommunity: BlueCatbirdIntelDefs.CommunitySummary = {
    let dids = [
      "did:plc:showcasehome1", "did:plc:showcasehome2", "did:plc:showcasehome3",
    ].compactMap { try? DID(didString: $0) }
    let post = try! ATProtocolURI(uriString: "at://did:plc:showcasehome1/app.bsky.feed.post/home1")
    return BlueCatbirdIntelDefs.CommunitySummary(
      communityId: 4155,
      title: "Interior Design & Home Architecture",
      description: "Room makeovers, mid-century finds, paint palettes, renovations, and residential architecture.",
      sceneId: 41,
      sceneSlug: "interior_design",
      sceneTitle: "Home & Architecture",
      macroCategory: "cities_craft_food",
      symbolName: "lamp.table.fill",
      eligibleCount: 28,
      postCoherenceBps: 7800,
      socialCoherenceBps: 7200,
      curatedListTags: ["interiordesign", "homedecor", "architecture"],
      neighborCommunityIds: [6068, 2473],
      samplePostUris: [post],
      sampleAccountDids: dids,
      feedGeneratorUris: [],
      starterPackUris: [],
      alreadyFollowingCount: 0
    )
  }()

  private static let homesteadCommunity: BlueCatbirdIntelDefs.CommunitySummary = {
    let dids = [
      "did:plc:showcasehen1", "did:plc:showcasehen2", "did:plc:showcasehen3",
    ].compactMap { try? DID(didString: $0) }
    let post = try! ATProtocolURI(uriString: "at://did:plc:showcasehen1/app.bsky.feed.post/hen1")
    return BlueCatbirdIntelDefs.CommunitySummary(
      communityId: 6068,
      title: "Backyard Chickens, Beekeepers & Growers",
      description: "Flock updates, coop builds, laying hens, apiaries, heirloom kitchen gardens, and small homesteads.",
      sceneId: 60,
      sceneSlug: "homestead_growers",
      sceneTitle: "Nature & Homestead",
      macroCategory: "science_nature",
      symbolName: "bird.fill",
      eligibleCount: 24,
      postCoherenceBps: 8100,
      socialCoherenceBps: 7500,
      curatedListTags: ["backyardchickens", "beekeeping", "gardening"],
      neighborCommunityIds: [4155],
      samplePostUris: [post],
      sampleAccountDids: dids,
      feedGeneratorUris: [],
      starterPackUris: [],
      alreadyFollowingCount: 0
    )
  }()

  private static let streamingCommunity: BlueCatbirdIntelDefs.CommunitySummary = {
    let dids = [
      "did:plc:showcasetv1", "did:plc:showcasetv2", "did:plc:showcasetv3",
    ].compactMap { try? DID(didString: $0) }
    let post = try! ATProtocolURI(uriString: "at://did:plc:showcasetv1/app.bsky.feed.post/tv1")
    return BlueCatbirdIntelDefs.CommunitySummary(
      communityId: 1639,
      title: "Streaming Drama, Mysteries & Bridgerton",
      description: "Episode recaps, cozy mysteries, Severance theories, Bridgerton, and Netflix series chatter.",
      sceneId: 16,
      sceneSlug: "streaming_tv",
      sceneTitle: "Film & TV",
      macroCategory: "film_tv_anime",
      symbolName: "play.tv.fill",
      eligibleCount: 34,
      postCoherenceBps: 7600,
      socialCoherenceBps: 7400,
      curatedListTags: ["netflix", "bridgerton", "severance"],
      neighborCommunityIds: [1102],
      samplePostUris: [post],
      sampleAccountDids: dids,
      feedGeneratorUris: [],
      starterPackUris: [],
      alreadyFollowingCount: 0
    )
  }()

  private static let cozyTVCommunity: BlueCatbirdIntelDefs.CommunitySummary = {
    let dids = [
      "did:plc:showcasecozy1", "did:plc:showcasecozy2",
    ].compactMap { try? DID(didString: $0) }
    let post = try! ATProtocolURI(uriString: "at://did:plc:showcasecozy1/app.bsky.feed.post/cozy1")
    return BlueCatbirdIntelDefs.CommunitySummary(
      communityId: 1102,
      title: "Bake Off, Cozy British TV & Reality",
      description: "Tent bakes, Taskmaster, comfort mysteries, and friendly reality TV live-threads.",
      sceneId: 11,
      sceneSlug: "cozy_reality_tv",
      sceneTitle: "Film & TV",
      macroCategory: "film_tv_anime",
      symbolName: "tv.fill",
      eligibleCount: 29,
      postCoherenceBps: 7900,
      socialCoherenceBps: 7600,
      curatedListTags: ["gbbo", "bakeoff", "cozytv"],
      neighborCommunityIds: [1639],
      samplePostUris: [post],
      sampleAccountDids: dids,
      feedGeneratorUris: [],
      starterPackUris: [],
      alreadyFollowingCount: 0
    )
  }()

  private static var allCommunities: [BlueCatbirdIntelDefs.CommunitySummary] {
    [interiorCommunity, homesteadCommunity, streamingCommunity, cozyTVCommunity]
  }

  private static let profiles: [String: HydratedRecommendedProfile] = [
    "did:plc:showcasehome1": .init(
      did: "did:plc:showcasehome1",
      handle: "claireinteriors.bsky.social",
      displayName: "Claire Vance · Studio North",
      bio: "Residential interior designer sharing floorplans, warm woods, and vintage lighting.",
      followersCount: 4820
    ),
    "did:plc:showcasehome2": .init(
      did: "did:plc:showcasehome2",
      handle: "marcuscraft.bsky.social",
      displayName: "Marcus Bell",
      bio: "Restoring a 1928 bungalow one room at a time. Built-ins, tilework, and color swatches.",
      followersCount: 2910
    ),
    "did:plc:showcasehome3": .init(
      did: "did:plc:showcasehome3",
      handle: "atelierlinen.bsky.social",
      displayName: "Atelier Linen",
      bio: "Curating calm rooms, textiles, and architectural details.",
      followersCount: 6150
    ),
    "did:plc:showcasehen1": .init(
      did: "did:plc:showcasehen1",
      handle: "meadowcoop.bsky.social",
      displayName: "Hannah · Meadow Coop",
      bio: "Twelve heritage hens, two Langstroth hives, and seasonal kitchen garden notes.",
      followersCount: 3410
    ),
    "did:plc:showcasehen2": .init(
      did: "did:plc:showcasehen2",
      handle: "orchardflock.bsky.social",
      displayName: "Orchard Flock & Apiary",
      bio: "Practical coop ventilation, predatorproofing, and spring chick brooding.",
      followersCount: 2190
    ),
    "did:plc:showcasehen3": .init(
      did: "did:plc:showcasehen3",
      handle: "cloverhomestead.bsky.social",
      displayName: "Samira · Clover Patch",
      bio: "Speckled Sussex eggs, dahlias, and sourdough on a quarter acre.",
      followersCount: 1840
    ),
    "did:plc:showcasetv1": .init(
      did: "did:plc:showcasetv1",
      handle: "elenawatches.bsky.social",
      displayName: "Elena Park",
      bio: "Spoiler-tagged TV essays on Netflix dramas, Severance, and British mysteries.",
      followersCount: 7320
    ),
    "did:plc:showcasetv2": .init(
      did: "did:plc:showcasetv2",
      handle: "tonightsonscreen.bsky.social",
      displayName: "Screen & Sofa",
      bio: "What is actually worth streaming this week — zero outrage, pure show notes.",
      followersCount: 5140
    ),
    "did:plc:showcasetv3": .init(
      did: "did:plc:showcasetv3",
      handle: "ladywhistledownotes.bsky.social",
      displayName: " Costume & Period Drama Club",
      bio: "Costume breakdowns from Bridgerton, The Diplomat, and Masterpiece.",
      followersCount: 3890
    ),
  ]

  private static let postsByURI: [String: HydratedSamplePost] = [
    "at://did:plc:showcasehome1/app.bsky.feed.post/home1": .init(
      uri: "at://did:plc:showcasehome1/app.bsky.feed.post/home1",
      authorDID: "did:plc:showcasehome1",
      authorHandle: "claireinteriors.bsky.social",
      authorDisplayName: "Claire Vance · Studio North",
      text: "Swapped harsh recessed cans for two warm linen sconces and a brass picture light over the bookshelves — the whole living room finally exhales at night.",
      likeCount: 184,
      repostCount: 21,
      replyCount: 19,
      communityId: 4155,
      communityTitle: "Interior Design & Home Architecture",
      authorRole: .anchorCreator
    ),
    "at://did:plc:showcasehome2/app.bsky.feed.post/home2": .init(
      uri: "at://did:plc:showcasehome2/app.bsky.feed.post/home2",
      authorDID: "did:plc:showcasehome2",
      authorHandle: "marcuscraft.bsky.social",
      authorDisplayName: "Marcus Bell",
      text: " limewash test patches dried! Going with the warm putty tone next to the quarter-sawn oak trim.",
      likeCount: 96,
      repostCount: 8,
      replyCount: 14,
      communityId: 4155,
      communityTitle: "Interior Design & Home Architecture",
      authorRole: .visualMaker
    ),
    "at://did:plc:showcasehen1/app.bsky.feed.post/hen1": .init(
      uri: "at://did:plc:showcasehen1/app.bsky.feed.post/hen1",
      authorDID: "did:plc:showcasehen1",
      authorHandle: "meadowcoop.bsky.social",
      authorDisplayName: "Hannah · Meadow Coop",
      text: "Morning coop check: first olive-green egg from our Easter Egger pullets, and everyone loved the warm pumpkin mash after frost.",
      likeCount: 242,
      repostCount: 18,
      replyCount: 31,
      communityId: 6068,
      communityTitle: "Backyard Chickens, Beekeepers & Growers",
      authorRole: .anchorCreator
    ),
    "at://did:plc:showcasetv1/app.bsky.feed.post/tv1": .init(
      uri: "at://did:plc:showcasetv1/app.bsky.feed.post/tv1",
      authorDID: "did:plc:showcasetv1",
      authorHandle: "elenawatches.bsky.social",
      authorDisplayName: "Elena Park",
      text: "Finished episode 4 of The Diplomat on Netflix — the pacing in that embassy dinner scene is pure theater.",
      likeCount: 310,
      repostCount: 34,
      replyCount: 42,
      communityId: 1639,
      communityTitle: "Streaming Drama, Mysteries & Bridgerton",
      authorRole: .conversationalist
    ),
  ]

  func fetchSeedFollowDIDs(limit: Int) async -> [String] { [] }

  func getCatalog(
    seedFollowDIDs: [String],
    query: String?,
    macroCategory: String?,
    limit: Int
  ) async throws -> BlueCatbirdOnboardingGetCatalog.Output {
    BlueCatbirdOnboardingGetCatalog.Output(
      catalogVersion: "s17_showcase_20261201",
      totalCommunities: 1028,
      scenes: [],
      featuredCommunities: Self.allCommunities,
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
    let filtered = Self.allCommunities.filter { comm in
      if let macroCategory, comm.macroCategory != macroCategory { return false }
      guard let query, !query.isEmpty else { return true }
      let q = query.lowercased()
      if q.contains("interior") || q.contains("decor") || q.contains("home") {
        return comm.communityId == 4155
      }
      if q.contains("chicken") || q.contains("hen") || q.contains("homestead") || q.contains("garden") {
        return comm.communityId == 6068
      }
      if q.contains("netflix") || q.contains("bridgerton") || q.contains("severance") {
        return comm.communityId == 1639 || comm.communityId == 1102
      }
      if q.contains("bake") || q.contains("cozy") {
        return comm.communityId == 1102
      }
      return comm.title.localizedCaseInsensitiveContains(query)
        || comm.description.localizedCaseInsensitiveContains(query)
    }
    return BlueCatbirdIntelListCommunities.Output(
      catalogVersion: "s17_showcase_20261201",
      totalCount: filtered.count,
      cursor: nil,
      scenes: [],
      communities: filtered
    )
  }

  func getCommunity(communityId: Int) async throws -> BlueCatbirdIntelGetCommunity.Output {
    let comm = Self.allCommunities.first { $0.communityId == communityId } ?? Self.interiorCommunity
    let members: [BlueCatbirdIntelDefs.CommunityMemberRef] = comm.sampleAccountDids.enumerated().map { idx, did in
      BlueCatbirdIntelDefs.CommunityMemberRef(
        did: did,
        role: idx == 0 ? "anchor_creator" : (idx == 1 ? "visual_maker" : "scene_curator"),
        recommendedMode: idx == 2 ? "originals_only" : "follow_all",
        whyPicked: idx == 0 ? "Trusted original creator in \(comm.title)" : "Warm community contributor",
        rankScoreBps: 9400 - idx * 300,
        repostShareBps: idx == 2 ? 3200 : 600,
        mediaShareBps: 4500,
        estimatedPostsPerWeek: 8,
        samplePostUri: comm.samplePostUris.first,
        tier: idx == 0 ? "headliner" : "core"
      )
    }
    let posts: [BlueCatbirdIntelDefs.PostSkeletonItem] = comm.samplePostUris.map { uri in
      BlueCatbirdIntelDefs.PostSkeletonItem(
        post: uri,
        communityId: comm.communityId,
        communityTitle: comm.title,
        authorRole: "anchor_creator"
      )
    }
    let neighbors = Self.allCommunities.filter { $0.communityId != comm.communityId }
    return BlueCatbirdIntelGetCommunity.Output(
      catalogVersion: "s17_showcase_20261201",
      community: comm,
      members: members,
      samplePosts: posts,
      neighborCommunities: Array(neighbors.prefix(2)),
      defaultLineupCount: 3,
      boostedLineupCount: 6
    )
  }

  func getCalibrationSwipes(
    selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
    seedFollowDIDs: [String],
    maxSwipes: Int
  ) async throws -> BlueCatbirdOnboardingGetCalibrationSwipes.Output {
    BlueCatbirdOnboardingGetCalibrationSwipes.Output(
      catalogVersion: "s17_showcase_20261201",
      swipes: []
    )
  }

  func previewTimeline(
    selections: [BlueCatbirdOnboardingDefs.CommunitySelection],
    swipes: [BlueCatbirdOnboardingDefs.CalibrationSwipeAnswer],
    controls: BlueCatbirdOnboardingDefs.BundleControls,
    limit: Int
  ) async throws -> BlueCatbirdOnboardingPreviewTimeline.Output {
    BlueCatbirdOnboardingPreviewTimeline.Output(
      catalogVersion: "s17_showcase_20261201",
      items: [],
      estimatedDailyPosts: 8
    )
  }

  func solveBundle(
    input: BlueCatbirdOnboardingSolveBundle.Input
  ) async throws -> BlueCatbirdOnboardingSolveBundle.Output {
    var follows: [BlueCatbirdOnboardingDefs.RecommendedFollow] = []
    for sel in input.selections {
      let comm = Self.allCommunities.first { $0.communityId == sel.communityId } ?? Self.interiorCommunity
      for (idx, did) in comm.sampleAccountDids.enumerated() {
        let didStr = did.didString()
        let sampleURI: ATProtocolURI? = {
          if didStr == "did:plc:showcasehome1" {
            return try? ATProtocolURI(uriString: "at://did:plc:showcasehome1/app.bsky.feed.post/home1")
          }
          if didStr == "did:plc:showcasehen1" {
            return try? ATProtocolURI(uriString: "at://did:plc:showcasehen1/app.bsky.feed.post/hen1")
          }
          if didStr == "did:plc:showcasetv1" {
            return try? ATProtocolURI(uriString: "at://did:plc:showcasetv1/app.bsky.feed.post/tv1")
          }
          return nil
        }()
        follows.append(
          BlueCatbirdOnboardingDefs.RecommendedFollow(
            did: did,
            communityId: comm.communityId,
            communityTitle: comm.title,
            role: idx == 0 ? "anchor_creator" : (idx == 1 ? "visual_maker" : "scene_curator"),
            deliveryMode: idx == 2 ? "originals_only" : "follow_all",
            hideReposts: idx == 2,
            whyPicked: idx == 0
              ? "Original photos & practical threads"
              : (idx == 2 ? "Curates top finds (reposts muted)" : "Friendly community regular"),
            estimatedPostsPerWeek: 7,
            samplePostUri: sampleURI
          )
        )
      }
    }

    return BlueCatbirdOnboardingSolveBundle.Output(
      sessionId: "sess_showcase_1",
      catalogVersion: "s17_showcase_20261201",
      solveMs: 3,
      summary: .init(
        totalFollows: follows.count,
        anchorCount: 2,
        makerCount: 2,
        conversationalCount: 1,
        curatorCount: 1,
        originalsOnlyCount: follows.filter(\.hideReposts).count,
        estimatedDailyPosts: 7,
        coveredCommunities: input.selections.count
      ),
      follows: follows,
      feeds: [],
      starterPacks: [],
      harmoniousNeighbors: [Self.cozyTVCommunity],
      bench: nil,
      alreadyFollowingInScenes: 0
    )
  }

  func hydratePosts(
    uris: [ATProtocolURI],
    attributionByURI: [String: PostAttributionMetadata]
  ) async -> [HydratedSamplePost] {
    uris.compactMap { uri in
      let key = uri.uriString()
      guard let post = Self.postsByURI[key] else { return nil }
      if let attr = attributionByURI[key] {
        return post.withAttribution(
          communityId: attr.communityId,
          communityTitle: attr.communityTitle,
          authorRole: attr.authorRole
        )
      }
      return post
    }
  }

  func hydrateProfiles(dids: [DID]) async -> [String: HydratedRecommendedProfile] {
    var out: [String: HydratedRecommendedProfile] = [:]
    for did in dids {
      let key = did.didString()
      if let prof = Self.profiles[key] {
        out[key] = prof
      }
    }
    return out
  }

  func hydrateFeeds(
    recommended: [BlueCatbirdOnboardingDefs.RecommendedFeed]
  ) async -> [HydratedFeedOption] {
    recommended.compactMap { item in
      OnboardingTopicLensCatalog.builtInHydratedFeed(
        for: item.uri.uriString(),
        preferredCommunityTitle: item.communityTitle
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
    OnboardingCommitReceipt(
      followedCount: followDIDs.count,
      batchCount: followDIDs.isEmpty ? 0 : 1,
      originalsOnlyCount: originalsOnlyDIDs.count,
      pinnedFeedsCount: pinnedFeedURIs.count
    )
  }
}
#endif
