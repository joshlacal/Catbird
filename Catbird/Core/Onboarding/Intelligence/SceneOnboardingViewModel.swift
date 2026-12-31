import Accelerate
import Foundation
import Observation
import OSLog
import Petrel
import PetrelCatbird

public enum OrbitClusterDisposition: Int, CaseIterable, Sendable {
  case quiet = 0  // 0x weight -> writes negative SmartFilterRule locally
  case keep = 1   // 1x weight -> preserves normal affinity
  case boost = 2  // 2x weight -> 2x in EphemeralFeedRecipe + surfaces 1-2 hop discoveries

  public var title: String {
    switch self {
    case .quiet: "Quiet 0×"
    case .keep: "Keep 1×"
    case .boost: "Boost 2×"
    }
  }
}

public struct DetectedOrbitCluster: Identifiable, Equatable, Sendable {
  public let id: String               // cand5 cluster ID
  public let communityId: Int?
  public let title: String            // e.g., "Swift & Apple Craft"
  public let followedMemberCount: Int
  public let discoveryAnchorCount: Int
  public let cosineAffinity: Float    // computed via Accelerate.vDSP
  public var disposition: OrbitClusterDisposition

  public init(
    id: String,
    communityId: Int? = nil,
    title: String,
    followedMemberCount: Int,
    discoveryAnchorCount: Int,
    cosineAffinity: Float,
    disposition: OrbitClusterDisposition = .keep
  ) {
    self.id = id
    self.communityId = communityId
    self.title = title
    self.followedMemberCount = followedMemberCount
    self.discoveryAnchorCount = discoveryAnchorCount
    self.cosineAffinity = cosineAffinity
    self.disposition = disposition
  }
}

public extension BlueCatbirdOnboardingDefs.BundleControlsPace {
  static var calm: Self { .value_calm }
  static var balanced: Self { .value_balanced }
  static var lively: Self { .value_lively }
}
/// Local, dependency-free preview ranking and vector decoding used by the on-device lens re-rank.
/// (Main has no agent compute-tools layer, so the two small pieces the onboarding preview needs live here.)
enum OnboardingPreviewRanker {
  struct Candidate: Hashable, Sendable {
    let id: String
    let authorDID: String
    let semanticSimilarity: Double
    let socialAffinity: Double
    let quality: Double
    let recency: Double
    let rageBaitPermille: Int
  }

  struct Ranked: Equatable, Sendable {
    let id: String
    let authorDID: String
    let score: Double
  }

  static func rank(
    _ candidates: [Candidate],
    semanticWeight: Double,
    socialWeight: Double,
    qualityWeight: Double,
    recencyWeight: Double,
    rageBaitPenalty: Double,
    perAuthorCap: Int,
    limit: Int
  ) -> [Ranked] {
    let scored = candidates.map { candidate in
      Ranked(
        id: candidate.id,
        authorDID: candidate.authorDID,
        score: semanticWeight * candidate.semanticSimilarity
          + socialWeight * candidate.socialAffinity
          + qualityWeight * candidate.quality
          + recencyWeight * candidate.recency
          - rageBaitPenalty * Double(max(candidate.rageBaitPermille, 0)) / 1_000
      )
    }.sorted {
      if $0.score != $1.score { return $0.score > $1.score }
      if $0.authorDID != $1.authorDID { return $0.authorDID < $1.authorDID }
      return $0.id < $1.id
    }
    var authorCounts: [String: Int] = [:]
    var result: [Ranked] = []
    result.reserveCapacity(min(max(limit, 0), scored.count))
    for candidate in scored {
      guard result.count < max(limit, 0) else { break }
      let count = authorCounts[candidate.authorDID, default: 0]
      guard count < max(perAuthorCap, 1) else { continue }
      result.append(candidate)
      authorCounts[candidate.authorDID] = count + 1
    }
    return result
  }
}

@MainActor
@Observable
public final class SceneOnboardingViewModel {
  public enum ExperienceMode: Sendable {
    case newAccountOnboarding
    case tuneExistingFeed
  }

  public enum EntryPoint: String, CaseIterable, Identifiable, Sendable {
    case explorer
    case quickCalibrate
    case lineup

    public var id: String { rawValue }
  }

  public enum Beat: Int, CaseIterable, Identifiable, Sendable {
    case explorer = 0
    case calibration = 1
    case preview = 2
    case lineup = 3

    public var id: Int { rawValue }

    public var title: String {
      switch self {
      case .explorer: String(localized: "Choose Topics", comment: "Onboarding step title for topic and group picker.")
      case .calibration: String(localized: "Feed Pace", comment: "Onboarding optional feed pace title.")
      case .preview: String(localized: "Sample Posts", comment: "Onboarding sample post preview title.")
      case .lineup: String(localized: "Feeds & Accounts", comment: "Onboarding feeds and optional accounts setup title.")
      }
    }

    public var shortNumberLabel: String {
      String(
        localized: "Step \(rawValue + 1) of \(Self.allCases.count)",
        comment: "Progress step indicator in scene onboarding — %1$lld is current step number, %2$lld is total steps."
      )
    }
  }

  public struct LineupRoleSection: Identifiable, Sendable {
    public var id: CommunityRole { role }
    public let role: CommunityRole
    public let items: [BlueCatbirdOnboardingDefs.RecommendedFollow]
  }

  public struct PeekSheetState: Identifiable, Sendable {
    public var id: Int { community.communityId }
    public let community: BlueCatbirdIntelDefs.CommunitySummary
    /// The scene's members in the server's order. A live server puts the accounts a pick follows
    /// first; their profiles live in `sceneProfiles`.
    public var members: [BlueCatbirdIntelDefs.CommunityMemberRef]
    public var posts: [HydratedSamplePost]
    public var neighbors: [BlueCatbirdIntelDefs.CommunitySummary]
    /// How many members picking the scene follows, and how many when it is hearted. Nil when the
    /// server does not size lineups per scene.
    public var defaultLineupCount: Int?
    public var boostedLineupCount: Int?
    public var isLoading: Bool
  }

  /// One picked scene in the starting lineup, holding the accounts that will be followed from it.
  public struct LineupSceneSection: Identifiable, Sendable {
    public var id: Int { communityId }
    public let communityId: Int
    public let title: String
    public let items: [BlueCatbirdOnboardingDefs.RecommendedFollow]
  }

  /// How many scenes and roles the switched-on lineup accounts cover.
  public struct LineupTally: Equatable, Sendable {
    public var sceneCount: Int = 0
    public var roleCounts: [CommunityRole: Int] = [:]

    public func count(for role: CommunityRole) -> Int {
      roleCounts[role] ?? 0
    }
  }

  // MARK: - Constants & Dependencies

  public static let maxSelectedCommunities = 24
  public static let maxConcurrentRestoreCommunityFetches = 6
  public static let maxPinnedAuthors = 200
  public static let maxExcludedAuthors = 500
  public static let maxSeedFollows = 100
  /// Per-group quick-select chip size (`"Select top 3"`). Default auto-follows = 0.
  public nonisolated static let quickSelectPerScene = 3

  public static let maxTasteDuels: Int = 3
  public static let warmStartFollowThreshold: Int = 10
  public let mode: ExperienceMode
  public let initialInterests: [String]
  @ObservationIgnored let service: any CatbirdIntelligenceServicing
  @ObservationIgnored private let logger = Logger(subsystem: "blue.catbird", category: "SceneOnboardingVM")
  @ObservationIgnored private var searchDebounceTask: Task<Void, Never>?
  @ObservationIgnored private var searchGeneration: UInt64 = 0
  /// Rewrites a weak search into catalog phrases on device; replaceable in tests.
  @ObservationIgnored var queryExpander: @Sendable (String) async -> [String] = { query in
    await OnboardingQueryExpander.expand(query)
  }
  /// A newer restore, solve or dismissal invalidates outstanding setup lookups.
  @ObservationIgnored private var solveGeneration: UInt64 = 0
  private var orderedPinnedDIDs: [String] = []
  private var orderedExcludedDIDs: [String] = []
  private var explicitlyEnabledDIDs: Set<String> = []
  private var explicitlyDisabledDIDs: Set<String> = []
  private var originalsOnlyOverrides: [String: Bool] = [:]
  @ObservationIgnored private var explicitlyDeselectedFeedURIs: Set<String> = []
  @ObservationIgnored private var visitedIntermediateBeat: Bool = false

  // MARK: - Navigation & Service Availability

  public var currentBeat: Beat = .explorer
  public private(set) var isLoadingCatalog: Bool = false
  public private(set) var searchErrorMessage: String?
  public var errorBannerMessage: String?

  // MARK: - Step 1: Unified Topic, Lens & Scene Explorer State

  public private(set) var catalogVersion: String = ""
  private var expiredCatalogVersion: String?
  var catalogNeedsRefresh: Bool { expiredCatalogVersion != nil }
  private var canEditChoices: Bool { !catalogNeedsRefresh && !isLoadingCatalog }
  let setupPages = CommunitySetupPagination()
  public private(set) var totalCommunitiesCount: Int = 0
  public private(set) var scenes: [BlueCatbirdIntelDefs.SceneGroup] = []
  public private(set) var featuredCommunities: [BlueCatbirdIntelDefs.CommunitySummary] = []
  public private(set) var warmStartCommunities: [BlueCatbirdIntelDefs.CommunitySummary] = []
  public private(set) var displayedCommunities: [BlueCatbirdIntelDefs.CommunitySummary] = []
  public private(set) var seedFollowDIDs: [String] = []

  public var searchQuery: String = ""
  public var selectedMacroCategory: OnboardingMacroCategory = .all
  public var selectedSceneSlug: String?
  public private(set) var isSearching: Bool = false

  /// Catbird topic feeds the user picked, by URI. The feeds themselves come from the catalog.
  public private(set) var selectedTopicFeedURIs: Set<String> = []
  /// Topic feeds that matched a free-text topic when it was added, keyed by the lowercased topic.
  private var customTopicFeedURIs: [String: [String]] = [:]
  /// Bluesky interest IDs inferred for each custom topic from the groups its search matched.
  private var customTopicInterestIDs: [String: [String]] = [:]
  /// Topic feed metadata seen in any catalog response, by URI, so picks keep their names.
  private var knownTopicFeedsByURI: [String: OnboardingTopicFeed] = [:]
  /// Feed names from `app.bsky.feed.getFeedGenerators`, by URI.
  private var topicFeedNames: [String: String] = [:]
  /// Dynamic popular topic feeds returned from AppView search for typed queries.
  private var searchedPopularFeedsByQuery: [String: [OnboardingTopicFeed]] = [:]
  /// Dynamic topic suggestions fetched from AppView trending/declared topics.
  public private(set) var dynamicTopicSuggestions: [String] = []
  /// Free-text topics added by the user.
  public private(set) var customTopics: [String] = []
  /// Explicit canonical Bluesky interests, including selections restored from preferences.
  public private(set) var selectedBlueskyInterests: Set<String> = []

  /// Ordered community IDs in the order the user picked them
  public private(set) var orderedSelectedCommunityIds: [Int] = []
  /// Weight per community (`1` = picked, `2` = heart-boosted)
  public private(set) var selectionWeights: [Int: Int] = [:]
  public private(set) var knownCommunitiesById: [Int: BlueCatbirdIntelDefs.CommunitySummary] = [:]

  /// True once the server has shown it personalizes communities for this viewer
  /// (`alreadyFollowingCount` on a community, or lineup counts on a community detail).
  public private(set) var isLiveEngine: Bool = false

  /// Peek sheet state
  public var activePeek: PeekSheetState?

  /// Profiles for the accounts shown on scene cards and in the scene sheet.
  public let sceneProfiles: SceneProfileStore

  // MARK: - Optional Taste Calibration & Rhythm Controls

  public private(set) var isLoadingSwipes: Bool = false
  public private(set) var calibrationCards: [BlueCatbirdOnboardingDefs.CalibrationSwipeCard] = []
  public private(set) var activeDuelIndex: Int = 0
  public private(set) var swipeAnswers: [BlueCatbirdOnboardingDefs.CalibrationSwipeAnswer] = []
  public private(set) var duelPostsByURI: [String: HydratedSamplePost] = [:]

  public var pace: BlueCatbirdOnboardingDefs.BundleControlsPace = .value_balanced
  public var originalsOnlyForHeavyReposters: Bool = true

  // MARK: - Two-Pillar Warm-Start Orbit & Local vDSP Calibration State

  public private(set) var cohortBranch: OnboardingCohortBranch = .coldStart(cameFromStarterPack: false)
  public private(set) var detectedOrbitClusters: [DetectedOrbitCluster] = []
  public private(set) var heavyReposterDIDs: [String] = []
  public var selectedTemperature: DiscourseTemperature = .warm
  public var isPresentingPrivacyReceipt: Bool = false
  public private(set) var lastVDSPRerankDurationMs: Double = 0.0
  @ObservationIgnored private var rawHydratedPreviewPosts: [HydratedSamplePost] = []
  @ObservationIgnored private var baseEstimatedDailyPosts: Int = 48
  @ObservationIgnored private var basePreviewPace: BlueCatbirdOnboardingDefs.BundleControlsPace = .value_balanced
  @ObservationIgnored private var basePreviewRepostTamer: Bool = true

  public var tameHeavyRepostersEnabled: Bool {
    get { originalsOnlyForHeavyReposters }
    set { originalsOnlyForHeavyReposters = newValue }
  }

  public var selectedPace: BlueCatbirdOnboardingDefs.BundleControlsPace {
    get { pace }
    set { pace = newValue }
  }

  public var hasUnsavedCalibrationChanges: Bool {
    !orderedSelectedCommunityIds.isEmpty || activeFollowCount > 0 || activePinnedFeedCount > 0
  }

  // MARK: - Optional Live Future Timeline Preview

  public private(set) var isLoadingPreview: Bool = false
  public private(set) var previewPosts: [HydratedSamplePost] = []
  public private(set) var previewEstimatedDailyPosts: Int = 0

  // MARK: - Step 2: Feeds & Optional Suggested Accounts Setup

  public private(set) var isSolvingBundle: Bool = false
  public private(set) var hasPreparedSetup: Bool = false
  public private(set) var solvedBundle: BlueCatbirdOnboardingSolveBundle.Output?
  /// The accounts the lineup offers, in solve order: accounts already followed are left out, and a
  /// blocked or muted pick is replaced by the next bench account from the same scene.
  public private(set) var lineupFollows: [BlueCatbirdOnboardingDefs.RecommendedFollow] = []
  public private(set) var lineupProfilesByDID: [String: HydratedRecommendedProfile] = [:]
  public private(set) var lineupSamplePostsByDID: [String: HydratedSamplePost] = [:]
  /// Accounts in the lineup's scenes that the viewer already follows.
  public private(set) var alreadyFollowedInLineupScenes: Int = 0
  public private(set) var hydratedFeeds: [HydratedFeedOption] = []
  private var lineupFeedSources: [String: Int] = [:]
  public private(set) var hydratedStarterPacks: [HydratedStarterPackOption] = []

  public private(set) var pinnedDIDs: Set<String> = []
  public private(set) var excludedDIDs: Set<String> = []
  public private(set) var enabledFollowDIDs: Set<String> = []
  public private(set) var originalsOnlyDIDs: Set<String> = []
  public private(set) var selectedFeedURIs: Set<String> = []
  public private(set) var isFeedsOnlyMode: Bool = false

  // MARK: - Init

  public init(
    service: any CatbirdIntelligenceServicing,
    mode: ExperienceMode = .newAccountOnboarding,
    initialInterests: [String] = []
  ) {
    self.service = service
    self.mode = mode
    self.initialInterests = initialInterests
    self.sceneProfiles = SceneProfileStore { [service] dids in
      await service.hydrateProfiles(dids: dids)
    }
    seedInitialInterests(initialInterests)
  }

  private func seedInitialInterests(_ rawInterests: [String]) {
    for item in rawInterests {
      let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { continue }
      if let normalized = BlueskyInterests.normalizedID(trimmed) {
        selectedBlueskyInterests.insert(normalized)
      } else if !customTopics.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
        customTopics.append(trimmed)
      }
    }
  }

  // MARK: - Computed Properties

  public var selectedCount: Int {
    orderedSelectedCommunityIds.count
  }

  public var totalPickedItemsCount: Int {
    orderedSelectedCommunityIds.count + selectedTopicFeedURIs.count + customTopics.count
  }

  public var boostedCount: Int {
    selectionWeights.values.filter { $0 >= 2 }.count
  }

  var individuallySelectedAccountCount: Int {
    pinnedDIDs.union(explicitlyEnabledDIDs).subtracting(explicitlyDisabledDIDs).count
  }

  public var canAdvanceFromExplorer: Bool {
    guard canEditChoices else { return false }
    return !orderedSelectedCommunityIds.isEmpty || !selectedTopicFeedURIs.isEmpty
      || individuallySelectedAccountCount > 0 || hasInterestChanges
  }

  /// Topic feeds matching the current search: catalog-linked feeds followed by dynamic popular feeds.
  public var matchedSearchTopicFeeds: [OnboardingTopicFeed] {
    guard !trimmedSearchQuery.isEmpty else { return [] }
    let catalogFeeds = OnboardingTopicFeed.collect(
      from: Array(displayedCommunities.prefix(6)),
      names: topicFeedNames,
      includeExternalGenerators: true,
      limit: 3
    )
    let dynamicFeeds = searchedPopularFeedsByQuery[trimmedSearchQuery.lowercased()] ?? []
    var combined = catalogFeeds
    var seen = Set(combined.map(\.uri))
    for feed in dynamicFeeds where seen.insert(feed.uri).inserted {
      combined.append(feed)
      if combined.count >= 6 { break }
    }
    return combined
  }

  /// Dynamic search suggestion chips derived from live Bluesky topics and diverse loaded catalog scenes.
  public var quickSearchSuggestions: [String] {
    var suggestions: [String] = []
    var seen = Set<String>()
    let maxSuggestions = 6

    func appendSuggestion(_ raw: String) {
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      let key = trimmed.lowercased()
      guard trimmed.count >= 2, trimmed.count <= 32, seen.insert(key).inserted else { return }
      suggestions.append(trimmed)
    }

    for topic in dynamicTopicSuggestions {
      appendSuggestion(topic)
      if suggestions.count >= maxSuggestions { return suggestions }
    }

    var seenMacroCategories = Set<String>()
    for community in warmStartCommunities + featuredCommunities {
      guard seenMacroCategories.insert(community.macroCategory).inserted else { continue }
      let label = community.curatedListTags.first?.trimmingCharacters(in: .whitespacesAndNewlines)
      if let label, !label.isEmpty {
        appendSuggestion(label)
      } else {
        appendSuggestion(community.sceneTitle)
      }
      if suggestions.count >= maxSuggestions { return suggestions }
    }
    return suggestions
  }

  /// Topic feeds offered before any search: those attached to the featured and related groups.
  public var suggestedTopicFeeds: [OnboardingTopicFeed] {
    OnboardingTopicFeed.collect(
      from: warmStartCommunities + featuredCommunities,
      names: topicFeedNames,
      includeExternalGenerators: true,
      limit: 10
    )
  }

  /// Picked topic feeds in a stable order, with their names.
  public var selectedTopicFeeds: [OnboardingTopicFeed] {
    selectedTopicFeedURIs.sorted().compactMap { topicFeed(for: $0) }
  }

  func topicFeed(for uri: String) -> OnboardingTopicFeed? {
    guard let known = knownTopicFeedsByURI[uri] else { return nil }
    guard let name = topicFeedNames[uri], name != known.title else { return known }
    return OnboardingTopicFeed(
      uri: known.uri,
      title: name,
      symbolName: known.symbolName,
      communityTitle: known.communityTitle
    )
  }

  public var trimmedSearchQuery: String {
    searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public var canAddCurrentSearchAsTopic: Bool {
    let trimmed = trimmedSearchQuery
    guard trimmed.count >= 2 else { return false }
    return !customTopics.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
  }

  private var independentTopicFeedURIs: [String] {
    selectedTopicFeedURIs.sorted() + customTopics.flatMap { customTopicFeedURIs[$0.lowercased()] ?? [] }
  }

  /// Topic feed suggestions: explicit picks, feeds that matched an added topic, then feeds of
  /// picked groups, each once and in that order.
  public var activeTopicFeedURIs: [String] {
    var ordered: [String] = []
    var seen = Set<String>()
    func append(_ uri: String) {
      if seen.insert(uri).inserted { ordered.append(uri) }
    }
    for uri in independentTopicFeedURIs { append(uri) }
    for feed in OnboardingTopicFeed.collect(from: selectedCommunities, names: topicFeedNames) {
      append(feed.uri)
    }
    return ordered
  }

  /// Canonical Bluesky interest IDs + custom topic strings to save into `PreferencesManager`.
  public var interestsToPersist: [String] {
    var ordered: [String] = []
    var seen = Set<String>()
    func append(_ raw: String) {
      let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard !key.isEmpty, seen.insert(key).inserted else { return }
      ordered.append(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    for id in selectedBlueskyInterests.sorted() {
      append(id)
    }
    for community in selectedCommunities {
      for id in OnboardingInterestBridge.blueskyInterestIDs(forMacroCategory: community.macroCategory) {
        append(id)
      }
    }
    for topic in customTopics {
      for id in customTopicInterestIDs[topic.lowercased()] ?? [] {
        append(id)
      }
      append(BlueskyInterests.normalizedID(topic) ?? topic)
    }
    return ordered
  }

  var hasInterestChanges: Bool {
    let initialKeys = initialInterests.compactMap { raw -> String? in
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return nil }
      return (BlueskyInterests.normalizedID(trimmed) ?? trimmed).lowercased()
    }
    return Set(interestsToPersist.map { $0.lowercased() }) != Set(initialKeys)
  }

  public var selectedCommunities: [BlueCatbirdIntelDefs.CommunitySummary] {
    orderedSelectedCommunityIds.compactMap { knownCommunitiesById[$0] }
  }

  public var currentSelectionsPayload: [BlueCatbirdOnboardingDefs.CommunitySelection] {
    orderedSelectedCommunityIds
      .prefix(Self.maxSelectedCommunities)
      .compactMap { cid in
        guard let w = selectionWeights[cid], w > 0 else { return nil }
        return BlueCatbirdOnboardingDefs.CommunitySelection(communityId: cid, weight: w)
      }
  }

  public var currentBundleControls: BlueCatbirdOnboardingDefs.BundleControls {
    BlueCatbirdOnboardingDefs.BundleControls(
      pace: pace,
      originalsOnlyForHeavyReposters: originalsOnlyForHeavyReposters
    )
  }

  public var targetBundleSize: Int {
    switch pace {
    case .value_calm: 18
    case .value_balanced, .unknown: 25
    case .value_lively: 34
    }
  }

  public var activeDuelCard: BlueCatbirdOnboardingDefs.CalibrationSwipeCard? {
    guard calibrationCards.indices.contains(activeDuelIndex) else { return nil }
    return calibrationCards[activeDuelIndex]
  }

  static let individuallySelectedCommunityID = 0

  /// Lineup accounts grouped by scene: picked scenes first, in the order they were picked, then any
  /// other scene (a pinned account's or an added neighbor's) in the order it first appears.
  public var lineupSceneSections: [LineupSceneSection] {
    var grouped: [Int: [BlueCatbirdOnboardingDefs.RecommendedFollow]] = [:]
    var titles: [Int: String] = [:]
    var appearanceOrder: [Int] = []
    for follow in lineupFollows {
      if grouped[follow.communityId] == nil {
        appearanceOrder.append(follow.communityId)
        titles[follow.communityId] = follow.communityTitle
      }
      grouped[follow.communityId, default: []].append(follow)
    }
    let selected = orderedSelectedCommunityIds.filter { grouped[$0] != nil }
    let selectedSet = Set(selected)
    let order = selected + appearanceOrder.filter { !selectedSet.contains($0) }
    return order.compactMap { communityId in
      guard let items = grouped[communityId] else { return nil }
      let title = knownCommunitiesById[communityId]?.title ?? titles[communityId] ?? ""
      return LineupSceneSection(communityId: communityId, title: title, items: items)
    }
  }

  /// The lineup grouped by community role (used by the unified focus surface's drawer).
  public var lineupRoleSections: [LineupRoleSection] {
    var grouped: [CommunityRole: [BlueCatbirdOnboardingDefs.RecommendedFollow]] = [:]
    for follow in lineupFollows {
      grouped[CommunityRole(rawRole: follow.role), default: []].append(follow)
    }
    return CommunityRole.allCases.compactMap { role in
      guard let items = grouped[role], !items.isEmpty else { return nil }
      return LineupRoleSection(role: role, items: items)
    }
  }

  public func isAuthorPinned(_ did: String) -> Bool {
    pinnedDIDs.contains(did)
  }

  public var activeFollowCount: Int {
    lineupFollows.filter { enabledFollowDIDs.contains($0.did.didString()) }.count
  }

  public var activePinnedFeedCount: Int {
    hydratedFeeds.filter { selectedFeedURIs.contains($0.uri) }.count
  }

  public var activeLineupTally: LineupTally {
    var tally = LineupTally()
    var scenes = Set<Int>()
    for follow in lineupFollows where follow.communityId != Self.individuallySelectedCommunityID && enabledFollowDIDs.contains(follow.did.didString()) {
      scenes.insert(follow.communityId)
      tally.roleCounts[CommunityRole(rawRole: follow.role), default: 0] += 1
    }
    tally.sceneCount = scenes.count
    return tally
  }

  /// Plain factual count above the account list, such as "0 accounts" or "12 accounts".
  public var lineupHeadline: String {
    Self.accountCount(activeFollowCount)
  }

  /// Plain factual summary under the headline: states whether optional accounts are selected and
  /// how many already-followed accounts were omitted.
  public var lineupSummaryLine: String {
    let scenes = activeLineupTally.sceneCount
    if scenes == 0, activeFollowCount > 0 {
      return String(
        localized: "You selected these accounts individually.",
        comment: "Summary for accounts selected individually without picking a group."
      )
    }
    if alreadyFollowedInLineupScenes <= 0 {
      switch scenes {
      case 0:
        return String(
          localized: "No accounts selected. Accounts are optional — check any account below to follow.",
          comment: "Summary above onboarding account list when zero optional accounts are selected."
        )
      case 1:
        return String(
          localized: "Selected from 1 group.",
          comment: "Summary above onboarding account list when accounts come from 1 group."
        )
      default:
        return String(
          localized: "Selected from \(scenes) groups, in the order you chose them.",
          comment: "Summary above onboarding account list when accounts come from multiple groups — variable is group count."
        )
      }
    } else if alreadyFollowedInLineupScenes == 1 {
      switch scenes {
      case 0:
        return String(
          localized: "No accounts selected. 1 account you already follow there is left out.",
          comment: "Summary when zero accounts are selected and 1 already-followed account was omitted."
        )
      case 1:
        return String(
          localized: "Selected from 1 group. 1 account you already follow there is left out.",
          comment: "Summary for 1 group with 1 already-followed account omitted."
        )
      default:
        return String(
          localized: "Selected from \(scenes) groups, in the order you chose them. 1 account you already follow there is left out.",
          comment: "Summary for multiple groups with 1 already-followed account omitted."
        )
      }
    } else {
      switch scenes {
      case 0:
        return String(
          localized: "No accounts selected. \(alreadyFollowedInLineupScenes) accounts you already follow there are left out.",
          comment: "Summary when zero accounts are selected and multiple already-followed accounts were omitted."
        )
      case 1:
        return String(
          localized: "Selected from 1 group. \(alreadyFollowedInLineupScenes) accounts you already follow there are left out.",
          comment: "Summary for 1 group with multiple already-followed accounts omitted."
        )
      default:
        return String(
          localized: "Selected from \(scenes) groups, in the order you chose them. \(alreadyFollowedInLineupScenes) accounts you already follow there are left out.",
          comment: "Summary for multiple groups with multiple already-followed accounts omitted."
        )
      }
    }
  }

  /// Plain factual count: "1 account" or "N accounts".
  public nonisolated static func accountCount(_ count: Int) -> String {
    if count == 1 {
      return String(localized: "1 account", comment: "Singular count of 1 account.")
    }
    return String(
      localized: "\(count) accounts",
      comment: "Plural count of accounts — variable is account count."
    )
  }

  private static var maxScenesBannerMessage: String {
    String(
      localized: "You can pick up to \(maxSelectedCommunities) groups at once.",
      comment: "Validation banner when user reaches maximum selected groups in onboarding."
    )
  }

  private static var maxPinnedBannerMessage: String {
    String(
      localized: "You can select up to \(maxPinnedAuthors) accounts.",
      comment: "Validation banner when user reaches maximum selected accounts in onboarding."
    )
  }

  public var activeOriginalsOnlyCount: Int {
    lineupFollows.filter {
      let did = $0.did.didString()
      return enabledFollowDIDs.contains(did) && originalsOnlyDIDs.contains(did)
    }.count
  }

  public var activeEstimatedDailyPosts: Int {
    guard !lineupFollows.isEmpty else { return 0 }
    var weeklySum = 0.0
    var activeCount = 0
    for item in lineupFollows {
      let did = item.did.didString()
      guard enabledFollowDIDs.contains(did) else { continue }
      activeCount += 1
      let factor = originalsOnlyDIDs.contains(did) ? 0.55 : 1.0
      weeklySum += Double(item.estimatedPostsPerWeek) * factor
    }
    guard activeCount > 0, weeklySum > 0 else { return 0 }
    return max(1, Int((weeklySum / 7.0).rounded()))
  }

  public var filteredScenes: [BlueCatbirdIntelDefs.SceneGroup] {
    guard let cat = selectedMacroCategory.queryValue else { return scenes }
    return scenes.filter { $0.macroCategory == cat }
  }

  // MARK: - Topic, Lens & Interest Actions

  public func toggleTopicFeed(_ feed: OnboardingTopicFeed) {
    rememberTopicFeeds([feed])
    if selectedTopicFeedURIs.contains(feed.uri) {
      selectedTopicFeedURIs.remove(feed.uri)
    } else {
      selectedTopicFeedURIs.insert(feed.uri)
      explicitlyDeselectedFeedURIs.remove(feed.uri)
    }
  }

  public func toggleBlueskyInterest(_ interestID: String) {
    let key = BlueskyInterests.normalizedID(interestID) ?? interestID.lowercased()
    if selectedBlueskyInterests.contains(key) {
      selectedBlueskyInterests.remove(key)
    } else {
      selectedBlueskyInterests.insert(key)
    }
  }

  public func addCustomTopic(_ rawTopic: String) {
    let trimmed = rawTopic.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count >= 2 else { return }
    let isNew = !customTopics.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
    guard isNew else { return }
    customTopics.append(trimmed)
    guard trimmed.caseInsensitiveCompare(trimmedSearchQuery) == .orderedSame else { return }
    let matched = matchedSearchTopicFeeds
    rememberTopicFeeds(matched)
    customTopicFeedURIs[trimmed.lowercased()] = matched.map(\.uri)
    customTopicInterestIDs[trimmed.lowercased()] = Self.interestIDs(
      forMatches: Array(displayedCommunities.prefix(Self.topicInterestMatchCount))
    )
    for feed in matched {
      explicitlyDeselectedFeedURIs.remove(feed.uri)
    }
  }

  /// How many of a search's top groups decide the Bluesky interests of a topic added from it.
  static let topicInterestMatchCount = 2

  /// Bluesky interests for the groups a topic search matched, from their catalog categories.
  static func interestIDs(forMatches communities: [BlueCatbirdIntelDefs.CommunitySummary]) -> [String] {
    var out: [String] = []
    for community in communities {
      for id in OnboardingInterestBridge.blueskyInterestIDs(forMacroCategory: community.macroCategory)
      where !out.contains(id) {
        out.append(id)
      }
    }
    return out
  }

  public func addCurrentSearchAsTopic() {
    let trimmed = trimmedSearchQuery
    guard !trimmed.isEmpty else { return }
    addCustomTopic(trimmed)
  }

  public func removeCustomTopic(_ topic: String) {
    customTopics.removeAll { $0.caseInsensitiveCompare(topic) == .orderedSame }
    customTopicFeedURIs[topic.lowercased()] = nil
    customTopicInterestIDs[topic.lowercased()] = nil
  }

  private func rememberTopicFeeds(_ feeds: [OnboardingTopicFeed]) {
    for feed in feeds where knownTopicFeedsByURI[feed.uri] == nil {
      knownTopicFeedsByURI[feed.uri] = feed
    }
  }

  /// Browsing needs only catalog metadata. Defer profile and feed requests until preview or setup.
  private func noteTopicFeeds(in communities: [BlueCatbirdIntelDefs.CommunitySummary]) {
    rememberTopicFeeds(
      OnboardingTopicFeed.collect(
        from: communities, names: topicFeedNames, includeExternalGenerators: true
      ))
  }

  // MARK: - Explorer

  /// All entry points start in browse mode. A rerun is not consent to select a community.
  public func startEntry(_: EntryPoint) async {
    await loadInitialCatalog()
  }

  func rejectStalePreview(_ id: CommunityIdentity, viewerDID: String) {
    guard canEditChoices, currentBeat == .explorer, id.isValid, id.viewerDID == viewerDID,
      id.catalogVersion == catalogVersion
    else { return }
    discardStaleDraft()
  }

  private func discardStaleDraft() {
    resetChoices()
    requireFreshCatalog()
    errorBannerMessage = String(localized: "The community list changed. Reload and choose again.")
  }

  /// Block retries of a rejected generation even after the recommendations sheet closes.
  private func requireFreshCatalog() {
    expiredCatalogVersion = catalogVersion
    setupPages.reset()
    searchDebounceTask?.cancel()
    searchGeneration &+= 1
    isSearching = false
    displayedCommunities = []
    solveGeneration &+= 1
    isSolvingBundle = false
    clearSetupResults()
    errorBannerMessage = String(localized: "The community list changed. Reload to clear your choices and choose again.")
  }

  public func reloadInitialCatalog(ifCurrent: @MainActor () -> Bool = { true }) async {
    guard !isLoadingCatalog, !Task.isCancelled, ifCurrent() else { return }
    guard catalogNeedsRefresh || catalogVersion.isEmpty else { return }
    searchErrorMessage = nil
    if catalogNeedsRefresh {
      // IDs can be reused between catalogs. Never carry a draft into a fresh catalog.
      resetChoices()
      catalogVersion = ""
      totalCommunitiesCount = 0
      scenes = []
      featuredCommunities = []
      warmStartCommunities = []
      displayedCommunities = []
      knownCommunitiesById = [:]
      knownTopicFeedsByURI = [:]
      topicFeedNames = [:]
      isLiveEngine = false
    }
    await loadCatalog(using: seedFollowDIDs, ifCurrent: ifCurrent)
  }

  public func resetSession() async {
    resetChoices()
    if catalogVersion.isEmpty {
      await loadInitialCatalog()
    } else {
      showFeaturedCommunities()
    }
  }

  private func resetChoices() {
    setupPages.reset()
    searchDebounceTask?.cancel()
    searchGeneration &+= 1
    closeSetup()
    visitedIntermediateBeat = false
    errorBannerMessage = nil
    searchErrorMessage = nil
    searchQuery = ""
    selectedMacroCategory = .all
    selectedSceneSlug = nil
    isSearching = false
    selectedTopicFeedURIs = []
    customTopicFeedURIs = [:]
    customTopicInterestIDs = [:]
    searchedPopularFeedsByQuery = [:]
    dynamicTopicSuggestions = []
    customTopics = []
    selectedBlueskyInterests = []
    seedInitialInterests(initialInterests)
    orderedSelectedCommunityIds = []
    selectionWeights = [:]
    activePeek = nil
    calibrationCards = []
    activeDuelIndex = 0
    swipeAnswers = []
    duelPostsByURI = [:]
    previewPosts = []
    previewEstimatedDailyPosts = 0
    pinnedDIDs = []
    orderedPinnedDIDs = []
    excludedDIDs = []
    orderedExcludedDIDs = []
    explicitlyEnabledDIDs = []
    explicitlyDisabledDIDs = []
    originalsOnlyOverrides = [:]
    explicitlyDeselectedFeedURIs = []
    enabledFollowDIDs = []
    originalsOnlyDIDs = []
    selectedFeedURIs = []
    isFeedsOnlyMode = false
  }

  private var browseCommunities: [BlueCatbirdIntelDefs.CommunitySummary] {
    var seen = Set<Int>()
    return (featuredCommunities + warmStartCommunities).filter {
      $0.communityId >= 0 && seen.insert($0.communityId).inserted
    }
  }

  /// Welcome can reuse its first follow lookup, including an empty or unavailable result.
  public func loadInitialCatalog(using initialSeeds: [String]? = nil) async {
    guard !catalogNeedsRefresh else { return }
    await loadCatalog(using: initialSeeds, ifCurrent: { true })
  }

  private func loadCatalog(using initialSeeds: [String]?, ifCurrent: @MainActor () -> Bool) async {
    guard catalogVersion.isEmpty, !isLoadingCatalog else { return }
    isLoadingCatalog = true
    errorBannerMessage = nil
    defer { isLoadingCatalog = false }

    let seeds: [String]
    if let initialSeeds {
      seeds = Array(initialSeeds.prefix(Self.maxSeedFollows))
    } else {
      seeds = Array(await service.fetchSeedFollowDIDs(limit: 50).prefix(Self.maxSeedFollows))
    }
    guard !Task.isCancelled, ifCurrent() else { return }
    self.seedFollowDIDs = seeds

    do {
      let output = try await service.getCatalog(
        seedFollowDIDs: seeds,
        query: nil,
        macroCategory: nil,
        limit: 60
      )
      guard !Task.isCancelled, ifCurrent() else { return }
      guard !output.catalogVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        output.catalogVersion != expiredCatalogVersion
      else { throw CatbirdIntelligenceError.serviceUnavailable }
      expiredCatalogVersion = nil
      self.catalogVersion = output.catalogVersion
      self.totalCommunitiesCount = output.totalCommunities
      self.scenes = output.scenes
      self.featuredCommunities = output.featuredCommunities
      self.warmStartCommunities = output.warmStartCommunities
      if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && selectedMacroCategory == .all
        && selectedSceneSlug == nil
      {
        showFeaturedCommunities()
      }
      indexCommunities(output.featuredCommunities)
      indexCommunities(output.warmStartCommunities)
    } catch {
      guard !Task.isCancelled, ifCurrent() else { return }
      errorBannerMessage = String(localized: "Couldn’t load communities. Try again or close setup for now.")
    }
  }

  private func indexCommunities(_ items: [BlueCatbirdIntelDefs.CommunitySummary]) {
    for item in items {
      rememberCommunity(item)
    }
    noteTopicFeeds(in: items)
  }

  private func rememberCommunity(_ item: BlueCatbirdIntelDefs.CommunitySummary) {
    knownCommunitiesById[item.communityId] = item
    if item.alreadyFollowingCount != nil {
      isLiveEngine = true
    }
  }

  public func selectionWeight(for communityId: Int) -> Int {
    selectionWeights[communityId] ?? 0
  }

  /// Toggles between 0 (unpicked) and 1 (picked). If boosted (2), tapping card body unpicks cleanly.
  public func toggleCommunity(_ community: BlueCatbirdIntelDefs.CommunitySummary) {
    guard canEditChoices else { return }
    rememberCommunity(community)
    let cid = community.communityId
    if selectionWeights[cid] != nil {
      selectionWeights.removeValue(forKey: cid)
      orderedSelectedCommunityIds.removeAll { $0 == cid }
      if errorBannerMessage == Self.maxScenesBannerMessage {
        errorBannerMessage = nil
      }
    } else {
      guard orderedSelectedCommunityIds.count < Self.maxSelectedCommunities else {
        errorBannerMessage = Self.maxScenesBannerMessage
        return
      }
      selectionWeights[cid] = 1
      orderedSelectedCommunityIds.append(cid)
    }
  }

  /// Cycles Heart-Boost: unpicked -> 2x boosted; 1x picked -> 2x boosted; 2x boosted -> 1x picked.
  public func toggleHeartBoost(for community: BlueCatbirdIntelDefs.CommunitySummary) {
    guard canEditChoices else { return }
    rememberCommunity(community)
    let cid = community.communityId
    let current = selectionWeights[cid] ?? 0
    if current == 0 {
      guard orderedSelectedCommunityIds.count < Self.maxSelectedCommunities else {
        errorBannerMessage = Self.maxScenesBannerMessage
        return
      }
      selectionWeights[cid] = 2
      orderedSelectedCommunityIds.append(cid)
    } else if current == 1 {
      selectionWeights[cid] = 2
    } else {
      selectionWeights[cid] = 1
    }
  }

  public func removeSelection(communityId: Int) {
    selectionWeights.removeValue(forKey: communityId)
    orderedSelectedCommunityIds.removeAll { $0 == communityId }
    if errorBannerMessage == Self.maxScenesBannerMessage {
      errorBannerMessage = nil
    }
  }

  /// Exports the user's choices so `WelcomeOnboardingView` can resume Feeds & Accounts.
  func exportExplorerSnapshot() -> OnboardingManager.ExplorerSelectionSnapshot {
    let communities = orderedSelectedCommunityIds
      .prefix(Self.maxSelectedCommunities)
      .compactMap { cid -> OnboardingManager.ExplorerSelectionSnapshot.PickedCommunity? in
        guard let weight = selectionWeights[cid], weight > 0 else { return nil }
        return .init(communityId: cid, weight: weight)
      }
    let lensSlugs = selectedTopicFeedURIs.sorted().map { OnboardingFirstPartyFeeds.slug(for: $0) ?? $0 }
    var snapshot = OnboardingManager.ExplorerSelectionSnapshot(
      communities: communities,
      topicLensSlugs: lensSlugs,
      customTopics: customTopics,
      customTopicFeedURIs: customTopicFeedURIs.isEmpty ? nil : customTopicFeedURIs,
      customTopicInterestIDs: customTopicInterestIDs.isEmpty ? nil : customTopicInterestIDs,
      pinnedDIDs: Array(orderedPinnedDIDs.prefix(Self.maxPinnedAuthors)),
      blueskyInterestIDs: selectedBlueskyInterests.sorted(),
      followChoices: .init(
        enabledDIDs: explicitlyEnabledDIDs.sorted(),
        disabledDIDs: explicitlyDisabledDIDs.sorted(),
        isFeedsOnlyMode: isFeedsOnlyMode,
        originalsOnlyOverrides: originalsOnlyOverrides,
        excludedDIDs: orderedExcludedDIDs
      ),
      feedChoices: .init(
        selectedURIs: selectedFeedURIs.sorted(),
        deselectedURIs: explicitlyDeselectedFeedURIs.sorted(),
        introducedDefaultURIs: []
      ),
      tasteControls: .init(
        pace: pace.rawValue,
        originalsOnlyForHeavyReposters: originalsOnlyForHeavyReposters
      )
    )
    snapshot.catalogVersion = catalogVersion
    return snapshot
  }

  /// Old drafts could include automatically selected groups and pins. Never replay them.
  func restoreExplorerSnapshot(_ snapshot: OnboardingManager.ExplorerSelectionSnapshot) async {
    guard canEditChoices, !isSolvingBundle, !Task.isCancelled else { return }
    solveGeneration &+= 1
    let generation = solveGeneration
    guard snapshot.catalogVersion == catalogVersion else {
      if !snapshot.communities.isEmpty {
        errorBannerMessage = String(localized: "Communities changed. Choose again to see current suggestions.")
      }
      return
    }
    let validPicks = snapshot.communities
      .prefix(Self.maxSelectedCommunities)
      .filter { $0.communityId >= 0 }

    var seenUncached = Set<Int>()
    let uncachedIds = validPicks.compactMap { pick -> Int? in
      let cid = pick.communityId
      guard knownCommunitiesById[cid] == nil, seenUncached.insert(cid).inserted else {
        return nil
      }
      return cid
    }

    let fetched = await restoreCommunities(uncachedIds, generation: generation)
    guard !Task.isCancelled, generation == solveGeneration, canEditChoices, snapshot.catalogVersion == catalogVersion
    else { return }
    guard let fetchedById = fetched else {
      discardStaleDraft()
      return
    }

    if let controls = snapshot.tasteControls {
      pace = BlueCatbirdOnboardingDefs.BundleControlsPace(rawValue: controls.pace) ?? .value_balanced
      originalsOnlyForHeavyReposters = controls.originalsOnlyForHeavyReposters
    }
    if let interestIDs = snapshot.blueskyInterestIDs {
      selectedBlueskyInterests = Set(interestIDs.compactMap(BlueskyInterests.normalizedID))
    }
    if let choices = snapshot.followChoices {
      explicitlyEnabledDIDs = Set(choices.enabledDIDs)
      explicitlyDisabledDIDs = Set(choices.disabledDIDs)
      isFeedsOnlyMode = choices.isFeedsOnlyMode
      originalsOnlyOverrides = choices.originalsOnlyOverrides ?? [:]
      orderedExcludedDIDs = Array((choices.excludedDIDs ?? []).prefix(Self.maxExcludedAuthors))
      excludedDIDs = Set(orderedExcludedDIDs)
    }
    customTopics.removeAll()
    for slug in snapshot.topicLensSlugs {
      let uri = slug.hasPrefix("at://") ? slug : OnboardingFirstPartyFeeds.uri(forSlug: slug)
      selectedTopicFeedURIs.insert(uri)
      explicitlyDeselectedFeedURIs.remove(uri)
    }
    customTopicFeedURIs = [:]
    for topic in snapshot.customTopics {
      addCustomTopic(topic)
      let key = topic.lowercased()
      if let saved = snapshot.customTopicFeedURIs?[key], !saved.isEmpty {
        customTopicFeedURIs[key] = saved.filter(OnboardingFirstPartyFeeds.isGeneratorTopicFeed)
      }
      if let saved = snapshot.customTopicInterestIDs?[key], !saved.isEmpty {
        customTopicInterestIDs[key] = saved.compactMap(BlueskyInterests.normalizedID)
      }
    }
    if let choices = snapshot.feedChoices {
      selectedFeedURIs = Set(choices.selectedURIs)
      explicitlyDeselectedFeedURIs = Set(choices.deselectedURIs)
      selectedFeedURIs.subtract(choices.introducedDefaultURIs)
    }
    for pick in validPicks {
      let cid = pick.communityId
      if let fetched = fetchedById[cid] {
        rememberCommunity(fetched)
      }
      guard knownCommunitiesById[cid] != nil else { continue }
      let clampedWeight = max(1, min(2, pick.weight))
      selectionWeights[cid] = clampedWeight
      if !orderedSelectedCommunityIds.contains(cid) {
        orderedSelectedCommunityIds.append(cid)
      }
    }
    for did in snapshot.pinnedDIDs.prefix(Self.maxPinnedAuthors) where !did.isEmpty {
      if !pinnedDIDs.contains(did) {
        pinnedDIDs.insert(did)
        orderedPinnedDIDs.append(did)
      }
    }
  }

  /// A missing lookup drops just that pick. A known generation change also invalidates cached picks.
  private func restoreCommunities(
    _ ids: [Int], generation: UInt64
  ) async -> [Int: BlueCatbirdIntelDefs.CommunitySummary]? {
    guard !ids.isEmpty, !catalogVersion.isEmpty else { return [:] }
    let service = self.service
    let version = catalogVersion
    return await withTaskGroup(of: (Int, BlueCatbirdIntelGetCommunity.Output?).self) { group in
      var collected: [Int: BlueCatbirdIntelDefs.CommunitySummary] = [:]
      var remaining = ids.makeIterator()
      var pending = 0
      while !Task.isCancelled, generation == solveGeneration {
        while pending < Self.maxConcurrentRestoreCommunityFetches, let cid = remaining.next() {
          group.addTask { (cid, try? await service.getCommunity(communityId: cid)) }
          pending += 1
        }
        guard let (cid, detail) = await group.next() else { return collected }
        pending -= 1
        guard let detail, !detail.catalogVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { continue }
        guard detail.catalogVersion == version else { break }
        if detail.community.communityId == cid { collected[cid] = detail.community }
      }
      group.cancelAll()
      return nil
    }
  }

  private var listingScope: CommunitySetupPagination.Scope {
    let query = trimmedSearchQuery
    return .init(
      version: catalogVersion, query: query.isEmpty ? nil : query,
      category: selectedMacroCategory.queryValue, scene: selectedSceneSlug
    )
  }

  private func showFeaturedCommunities() {
    displayedCommunities = browseCommunities
    setupPages.reset(for: displayedCommunities.count < totalCommunitiesCount ? listingScope : nil)
  }

  public func selectMacroCategory(
    _ category: OnboardingMacroCategory, ifCurrent: @MainActor () -> Bool = { true }
  ) async {
    guard canEditChoices, ifCurrent(), !Task.isCancelled else { return }
    selectedMacroCategory = category
    selectedSceneSlug = nil
    await performSearchNow(ifCurrent: ifCurrent)
  }

  public func selectSceneFilter(slug: String?) async {
    guard canEditChoices else { return }
    if selectedSceneSlug == slug {
      selectedSceneSlug = nil
    } else {
      selectedSceneSlug = slug
    }
    await performSearchNow()
  }

  func cancelExplorerRequests() {
    setupPages.cancel()
    guard isSearching else { return }
    searchDebounceTask?.cancel()
    searchGeneration &+= 1
    isSearching = false
    displayedCommunities = []
    searchErrorMessage = String(localized: "Search paused. Try again.")
  }

  var searchGuidance: String? {
    let query = trimmedSearchQuery
    guard !CommunityDirectoryModel.isCatalogQuery(query) else { return nil }
    if query.utf8.count > 160 {
      return String(localized: "Try a shorter community name or topic.")
    }
    return String(localized: "Search by community name or topic. Leave out links, handles and search operators.")
  }

  /// Invalidate pending pages before validating a replacement, including pasted text.
  private func prepareCommunitySearch() -> CommunitySetupPagination.Scope? {
    searchDebounceTask?.cancel()
    searchErrorMessage = nil
    searchGeneration &+= 1
    setupPages.reset()
    guard searchGuidance == nil else {
      displayedCommunities = []
      isSearching = false
      return nil
    }
    let scope = listingScope
    if scope.unfiltered {
      showFeaturedCommunities()
      isSearching = false
      return nil
    }
    isSearching = true
    return scope
  }

  public func updateSearchQuery(
    _ query: String, ifCurrent: @escaping @MainActor () -> Bool = { true }
  ) {
    guard canEditChoices, ifCurrent() else { return }
    searchQuery = query
    guard prepareCommunitySearch() != nil else { return }
    let scheduledGeneration = searchGeneration
    searchDebounceTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(180))
      guard !Task.isCancelled, let self, self.searchGeneration == scheduledGeneration else { return }
      self.searchDebounceTask = nil
      await self.performSearchNow(ifCurrent: ifCurrent)
    }
  }

  public func performSearchNow(ifCurrent: @MainActor () -> Bool = { true }) async {
    guard canEditChoices, !Task.isCancelled, ifCurrent() else { return }
    guard let scope = prepareCommunitySearch() else { return }
    let generation = searchGeneration
    defer {
      if self.searchGeneration == generation { isSearching = false }
    }
    displayedCommunities = []
    setupPages.reset(for: scope)
    await fetchCommunityPage(scope, ifCurrent: ifCurrent)
    guard !Task.isCancelled, generation == searchGeneration, listingScope == scope, ifCurrent() else { return }
    if setupPages.phase == .failed {
      searchErrorMessage = String(localized: "Couldn’t search communities. Try again.")
    } else if setupPages.phase == .exhausted, let query = scope.query,
      displayedCommunities.count < Self.expansionThreshold
    {
      await expandSearch(query, generation: generation, ifCurrent: ifCurrent)
    }
  }

  func loadMoreCommunities(ifCurrent: @MainActor () -> Bool = { true }) async {
    guard canEditChoices, !catalogVersion.isEmpty, currentBeat == .explorer,
      !isSearching, searchErrorMessage == nil, searchGuidance == nil, !Task.isCancelled, ifCurrent()
    else { return }
    await fetchCommunityPage(listingScope, ifCurrent: ifCurrent)
  }

  func refreshCommunityResults(ifCurrent: @MainActor () -> Bool = { true }) async {
    guard setupPages.phase == .repeatedCursor, ifCurrent() else { return }
    let scope = listingScope
    await performSearchNow(ifCurrent: ifCurrent)
    if scope.unfiltered && listingScope == scope {
      await loadMoreCommunities(ifCurrent: ifCurrent)
    }
  }

  private func fetchCommunityPage(
    _ scope: CommunitySetupPagination.Scope, ifCurrent: @MainActor () -> Bool
  ) async {
    let generation = searchGeneration
    let visibleIDs = Set(displayedCommunities.map(\.communityId))
    let outcome = await setupPages.load(for: scope, excluding: visibleIDs, service: service) {
      self.searchGeneration == generation && self.listingScope == scope && ifCurrent()
    }
    guard !Task.isCancelled, generation == searchGeneration, scope == listingScope, ifCurrent() else { return }
    switch outcome {
    case .received(let added):
      indexCommunities(added)
      displayedCommunities.append(contentsOf: added)
    case .catalogChanged:
      requireFreshCatalog()
    case .cancelled, .failed:
      break
    }
  }

  static let expansionThreshold = 4

  /// Adds groups found by the on-device rewrites of `query` after the direct matches.
  private func expandSearch(
    _ query: String, generation: UInt64, ifCurrent: @MainActor () -> Bool
  ) async {
    let suggestions = await queryExpander(query)
    let phrases = suggestions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty && CommunityDirectoryModel.isCatalogQuery($0) }
    guard !phrases.isEmpty, !Task.isCancelled, searchGeneration == generation, ifCurrent() else { return }
    let macroCategory = selectedMacroCategory.queryValue
    let sceneSlug = selectedSceneSlug
    let service = self.service
    let version = catalogVersion
    let results = await withTaskGroup(of: (Int, BlueCatbirdIntelListCommunities.Output?).self) { group in
      for (index, phrase) in phrases.enumerated() {
        group.addTask {
          let out = try? await service.listCommunities(
            query: phrase,
            macroCategory: macroCategory,
            sceneSlug: sceneSlug,
            limit: 12,
            cursor: nil
          )
          return (index, out)
        }
      }
      var collected: [(Int, BlueCatbirdIntelListCommunities.Output?)] = []
      for await item in group { collected.append(item) }
      return collected.sorted { $0.0 < $1.0 }.compactMap(\.1)
    }
    guard !Task.isCancelled, searchGeneration == generation, ifCurrent() else { return }
    guard version.isEmpty || results.allSatisfy({ $0.catalogVersion == version }) else {
      requireFreshCatalog()
      return
    }
    var merged = displayedCommunities
    var seen = Set(merged.map(\.communityId))
    for result in results {
      for community in result.communities
      where community.communityId >= 0 && seen.insert(community.communityId).inserted {
        merged.append(community)
      }
    }
    let added = Array(merged.dropFirst(displayedCommunities.count))
    guard !added.isEmpty else { return }
    indexCommunities(added)
    displayedCommunities = merged
  }

  public func openPeek(for summary: BlueCatbirdIntelDefs.CommunitySummary) async {
    guard canEditChoices else { return }
    let version = catalogVersion
    rememberCommunity(summary)
    activePeek = PeekSheetState(
      community: summary,
      members: [],
      posts: [],
      neighbors: [],
      defaultLineupCount: nil,
      boostedLineupCount: nil,
      isLoading: true
    )

    do {
      let detail = try await service.getCommunity(communityId: summary.communityId)
      guard !Task.isCancelled, !catalogNeedsRefresh, catalogVersion == version,
        activePeek?.community.communityId == summary.communityId
      else { return }
      guard detail.community.communityId == summary.communityId else {
        throw CatbirdIntelligenceError.serviceUnavailable
      }
      guard version.isEmpty || detail.catalogVersion == version else {
        closePeek()
        requireFreshCatalog()
        return
      }
      if detail.defaultLineupCount != nil {
        isLiveEngine = true
      }
      indexCommunities([detail.community])
      indexCommunities(detail.neighborCommunities)

      var attrMap: [String: PostAttributionMetadata] = [:]
      let postURIs = detail.samplePosts.map { item -> ATProtocolURI in
        attrMap[item.post.uriString()] = PostAttributionMetadata(
          communityId: item.communityId,
          communityTitle: item.communityTitle,
          authorRole: item.authorRole.map { CommunityRole(rawRole: $0) }
        )
        return item.post
      }
      // The first batch of members loads with the posts; the rest load as their rows appear.
      let firstMemberBatch = Array(detail.members.prefix(SceneProfileStore.batchSize).map(\.did))

      let frozenAttrMap = attrMap
      async let postsTask = service.hydratePosts(uris: postURIs, attributionByURI: frozenAttrMap)
      await sceneProfiles.load(firstMemberBatch)
      let hydratedPosts = await postsTask

      guard !Task.isCancelled, !catalogNeedsRefresh, catalogVersion == version,
        activePeek?.community.communityId == summary.communityId
      else { return }
      activePeek = PeekSheetState(
        community: detail.community,
        members: detail.members,
        posts: hydratedPosts,
        neighbors: detail.neighborCommunities,
        defaultLineupCount: detail.defaultLineupCount,
        boostedLineupCount: detail.boostedLineupCount,
        isLoading: false
      )
    } catch {
      logger.error("Failed to load peek for community \(summary.communityId): \(error.localizedDescription)")
      if catalogVersion == version, activePeek?.community.communityId == summary.communityId {
        activePeek?.isLoading = false
      }
    }
  }

  public func closePeek() {
    activePeek = nil
  }

  // MARK: - Beat Transitions & Optional Taste Calibration

  /// Fast 2-step primary transition: jumps straight from Choose Topics to
  /// Feeds & Accounts without forcing mandatory comparisons or intermediate screens.
  public func advanceFromExplorerToSetup() async {
    guard currentBeat == .explorer, canAdvanceFromExplorer else { return }
    cancelExplorerRequests()
    visitedIntermediateBeat = false
    await advanceToStartingLineup()
  }

  public func advanceFromExplorerToCalibration() async {
    guard canAdvanceFromExplorer else { return }
    visitedIntermediateBeat = true
    currentBeat = .calibration
    await loadCalibrationSwipes()
  }

  public func loadCalibrationSwipes() async {
    let selections = currentSelectionsPayload
    guard !selections.isEmpty else { return }
    isLoadingSwipes = true
    defer { isLoadingSwipes = false }

    do {
      let output = try await service.getCalibrationSwipes(
        selections: selections,
        seedFollowDIDs: seedFollowDIDs,
        maxSwipes: Self.maxTasteDuels
      )
      self.calibrationCards = Array(output.swipes.prefix(Self.maxTasteDuels))
      self.activeDuelIndex = 0
      self.swipeAnswers = []
      // Pre-hydrate sample posts for all duel options in a single bounded batch
      var uris: [ATProtocolURI] = []
      var attr: [String: PostAttributionMetadata] = [:]
      for card in output.swipes {
        for uri in card.optionA.samplePostUris.prefix(2) {
          uris.append(uri)
          attr[uri.uriString()] = PostAttributionMetadata(
            communityId: card.optionA.communityId,
            communityTitle: card.optionA.title
          )
        }
        for uri in card.optionB.samplePostUris.prefix(2) {
          uris.append(uri)
          attr[uri.uriString()] = PostAttributionMetadata(
            communityId: card.optionB.communityId,
            communityTitle: card.optionB.title
          )
        }
      }
      let hydrated = await service.hydratePosts(uris: uris, attributionByURI: attr)
      var byURI: [String: HydratedSamplePost] = [:]
      for post in hydrated {
        byURI[post.uri] = post
      }
      self.duelPostsByURI = byURI
    } catch {
      logger.error("Calibration swipes load failed: \(error.localizedDescription)")
      self.calibrationCards = []
    }
  }

  public func answerCurrentDuel(_ choice: BlueCatbirdOnboardingDefs.CalibrationSwipeAnswerChoice) async {
    guard let card = activeDuelCard else {
      await advanceToPreview()
      return
    }
    let answer = BlueCatbirdOnboardingDefs.CalibrationSwipeAnswer(
      swipeId: card.swipeId,
      communityA: card.optionA.communityId,
      communityB: card.optionB.communityId,
      choice: choice
    )
    swipeAnswers.removeAll { $0.swipeId == card.swipeId }
    swipeAnswers.append(answer)
    OnboardingHaptics.selection()

    if activeDuelIndex + 1 < calibrationCards.count {
      activeDuelIndex += 1
      rerankPreviewPostsLocally()
    } else {
      await advanceToPreview()
    }
  }

  public func skipCalibrationDuels() async {
    await advanceToPreview()
  }

  public func advanceToPreview() async {
    visitedIntermediateBeat = true
    currentBeat = .preview
    await loadTimelinePreview()
  }

  public func loadTimelinePreview() async {
    let selections = currentSelectionsPayload
    guard !selections.isEmpty else { return }
    isLoadingPreview = true
    defer { isLoadingPreview = false }

    do {
      let out = try await service.previewTimeline(
        selections: selections,
        swipes: swipeAnswers,
        controls: currentBundleControls,
        limit: 16
      )
      self.previewEstimatedDailyPosts = out.estimatedDailyPosts
      var attr: [String: PostAttributionMetadata] = [:]
      let uris = out.items.map { item -> ATProtocolURI in
        attr[item.post.uriString()] = PostAttributionMetadata(
          communityId: item.communityId,
          communityTitle: item.communityTitle,
          authorRole: item.authorRole.map { CommunityRole(rawRole: $0) }
        )
        return item.post
      }
      let frozenAttr = attr
      let hydrated = await service.hydratePosts(uris: uris, attributionByURI: frozenAttr)
      self.rawHydratedPreviewPosts = hydrated
      self.baseEstimatedDailyPosts = out.estimatedDailyPosts
      self.basePreviewPace = pace
      self.basePreviewRepostTamer = originalsOnlyForHeavyReposters
      self.rerankPreviewPostsLocally()
    } catch {
      logger.error("Preview timeline load failed: \(error.localizedDescription)")
      self.rawHydratedPreviewPosts = []
      self.previewPosts = []
    }
  }

  public func updatePace(_ newPace: BlueCatbirdOnboardingDefs.BundleControlsPace) async {
    guard pace != newPace else { return }
    pace = newPace
    OnboardingHaptics.selection()
    rerankPreviewPostsLocally()
    if currentBeat == .preview || currentBeat == .calibration {
      await loadTimelinePreview()
    }
    if currentBeat == .lineup || solvedBundle != nil {
      await solveStartingLineup()
    }
  }

  public func updateTemperature(_ newTemp: DiscourseTemperature) {
    guard selectedTemperature != newTemp else { return }
    selectedTemperature = newTemp
    OnboardingHaptics.selection()
    rerankPreviewPostsLocally()
  }

  public func setSmartRepostTamer(_ enabled: Bool) async {
    guard originalsOnlyForHeavyReposters != enabled else { return }
    originalsOnlyForHeavyReposters = enabled
    OnboardingHaptics.selection()
    rerankPreviewPostsLocally()
    if currentBeat == .preview {
      await loadTimelinePreview()
    } else if currentBeat == .lineup {
      await solveStartingLineup()
    }
  }

  public func togglePinAuthor(did: String) {
    guard canEditChoices else { return }
    guard !did.isEmpty else { return }
    if isAccountSelected(did) {
      pinnedDIDs.remove(did)
      orderedPinnedDIDs.removeAll { $0 == did }
      explicitlyEnabledDIDs.remove(did)
      explicitlyDisabledDIDs.insert(did)
      enabledFollowDIDs.remove(did)
      if errorBannerMessage == Self.maxPinnedBannerMessage {
        errorBannerMessage = nil
      }
    } else {
      guard pinnedDIDs.count < Self.maxPinnedAuthors else {
        errorBannerMessage = Self.maxPinnedBannerMessage
        return
      }
      isFeedsOnlyMode = false
      pinnedDIDs.insert(did)
      orderedPinnedDIDs.removeAll { $0 == did }
      orderedPinnedDIDs.append(did)
      excludedDIDs.remove(did)
      orderedExcludedDIDs.removeAll { $0 == did }
      explicitlyDisabledDIDs.remove(did)
      if lineupFollows.contains(where: { $0.did.didString() == did }) {
        enabledFollowDIDs.insert(did)
      }
    }
  }

  public func isAccountSelected(_ did: String) -> Bool {
    !explicitlyDisabledDIDs.contains(did)
      && (pinnedDIDs.contains(did) || explicitlyEnabledDIDs.contains(did))
  }

  public func advanceToStartingLineup() async {
    guard canEditChoices else { return }
    currentBeat = .lineup
    await solveStartingLineup()
  }

  public var previousBeat: Beat? {
    switch currentBeat {
    case .explorer:
      nil
    case .calibration:
      .explorer
    case .preview:
      .calibration
    case .lineup:
      visitedIntermediateBeat ? .preview : .explorer
    }
  }

  public var previousBeatTitle: String {
    previousBeat?.title ?? Beat.explorer.title
  }

  public func goBackOneBeat() {
    if let target = previousBeat {
      currentBeat = target
    }
  }

  // MARK: - Feeds & Opt-In Suggested Accounts Solve & Controls

  /// A result is a source of options only. Selection and account writes belong to the review screen.
  struct SetupOptions {
    let people: [HydratedRecommendedProfile]
    let feeds: [HydratedFeedOption]
    let followSources: [String: Int]
    let feedSources: [String: Int]
  }

  func setupOptions(for viewer: String) -> SetupOptions? {
    guard !viewer.isEmpty, !catalogNeedsRefresh, !catalogVersion.isEmpty, currentBeat == .lineup,
      hasPreparedSetup, !isSolvingBundle, errorBannerMessage == nil
    else { return nil }
    var sources: [String: Int] = [:]
    var people: [HydratedRecommendedProfile] = []
    for follow in lineupFollows {
      let did = follow.did.didString()
      guard did != viewer, sources[did] == nil,
        orderedSelectedCommunityIds.contains(follow.communityId),
        let profile = lineupProfilesByDID[did],
        profile.did == did, !profile.alreadyFollowing, !profile.isBlockedOrMuted
      else { continue }
      sources[did] = follow.communityId
      people.append(profile)
    }
    let independent = Set(independentTopicFeedURIs)
    var feedSources: [String: Int] = [:]
    let feeds = hydratedFeeds.filter { feed in
      guard let source = lineupFeedSources[feed.uri] else { return independent.contains(feed.uri) }
      guard source >= 0, orderedSelectedCommunityIds.contains(source) else { return false }
      feedSources[feed.uri] = source
      return true
    }
    guard !people.isEmpty || !feeds.isEmpty else { return nil }
    return SetupOptions(people: people, feeds: feeds, followSources: sources, feedSources: feedSources)
  }

  /// Dismissal invalidates any outstanding reads without changing the explorer choices.
  func closeSetup() {
    solveGeneration &+= 1
    isSolvingBundle = false
    currentBeat = .explorer
    clearSetupResults()
    if !catalogNeedsRefresh { errorBannerMessage = nil }
  }

  private func clearSetupResults() {
    hasPreparedSetup = false
    solvedBundle = nil
    lineupFollows = []
    lineupProfilesByDID = [:]
    lineupSamplePostsByDID = [:]
    alreadyFollowedInLineupScenes = 0
    hydratedFeeds = []
    lineupFeedSources = [:]
    hydratedStarterPacks = []
  }

  /// Keep the first selected community for a shared URI. A source of zero is valid.
  private func catalogFeedSources(for selectedIDs: Set<Int>) -> [String: BlueCatbirdOnboardingDefs.RecommendedFeed] {
    var sources: [String: BlueCatbirdOnboardingDefs.RecommendedFeed] = [:]
    for community in selectedCommunities where selectedIDs.contains(community.communityId) {
      for uri in community.feedGeneratorUris where sources[uri.uriString()] == nil {
        sources[uri.uriString()] = .init(
          uri: uri, communityId: community.communityId, communityTitle: community.title)
      }
    }
    return sources
  }

  private func feedRecommendations(
    topics: [BlueCatbirdOnboardingDefs.RecommendedFeed],
    suggestions: [BlueCatbirdOnboardingDefs.RecommendedFeed],
    catalogSources: [String: BlueCatbirdOnboardingDefs.RecommendedFeed]
  ) -> (feeds: [BlueCatbirdOnboardingDefs.RecommendedFeed], sources: [String: Int]) {
    var sources = catalogSources
    for item in suggestions where sources[item.uri.uriString()] == nil {
      sources[item.uri.uriString()] = item
    }
    // Keep the visible order. A community source takes precedence over an independent duplicate.
    var seen = Set<String>()
    let feeds = (topics + suggestions).compactMap { item -> BlueCatbirdOnboardingDefs.RecommendedFeed? in
      let uri = item.uri.uriString()
      guard seen.insert(uri).inserted else { return nil }
      return sources[uri] ?? item
    }
    return (feeds, sources.mapValues(\.communityId))
  }

  private func topicFeedSuggestions() -> [BlueCatbirdOnboardingDefs.RecommendedFeed] {
    activeTopicFeedURIs.compactMap { uri in
      guard let atURI = try? ATProtocolURI(uriString: uri) else { return nil }
      return .init(
        uri: atURI,
        communityId: 0,
        communityTitle: knownTopicFeedsByURI[uri]?.communityTitle ?? ""
      )
    }
  }

  private func resolvedFeeds(
    recommended: [BlueCatbirdOnboardingDefs.RecommendedFeed],
    serviceHydrated: [HydratedFeedOption]
  ) -> [HydratedFeedOption] {
    var byURI: [String: HydratedFeedOption] = [:]
    for item in serviceHydrated
    where !item.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !item.creatorHandle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      byURI[item.uri] = item
    }
    return recommended.compactMap { byURI.removeValue(forKey: $0.uri.uriString()) }
  }

  /// Suggested accounts are strictly opt-in (`0` auto-follows by default): only accounts the
  /// user explicitly pinned or checked are enabled.
  static func computeDefaultEnabledFollows(
    lineup: [BlueCatbirdOnboardingDefs.RecommendedFollow],
    pinnedDIDs: Set<String>,
    explicitlyEnabledDIDs: Set<String> = [],
    explicitlyDisabledDIDs: Set<String> = []
  ) -> Set<String> {
    var enabled = Set<String>()
    for rec in lineup {
      let did = rec.did.didString()
      guard !explicitlyDisabledDIDs.contains(did) else { continue }
      if pinnedDIDs.contains(did) || explicitlyEnabledDIDs.contains(did) {
        enabled.insert(did)
      }
    }
    return enabled
  }

  /// Missing or hidden records are normal. Offer Retry only when a lookup
  /// failed and no eligible choice remains. Samples alone aren't choices.
  private func acceptSetup(
    _ result: CommunityVisibility.Resolved,
    lineup: [BlueCatbirdOnboardingDefs.RecommendedFollow], feeds: [HydratedFeedOption]
  ) -> Bool {
    if lineup.isEmpty && feeds.isEmpty && (result.peopleFailed || result.feedsFailed) {
      errorBannerMessage = String(localized: "Couldn’t load suggestions. Try again.")
      return false
    }
    return true
  }

  public func solveStartingLineup() async {
    guard canEditChoices else { return }
    solveGeneration &+= 1
    let generation = solveGeneration
    let selections = currentSelectionsPayload
    let topicFeeds = topicFeedSuggestions()
    let selectedIDs = Set(selections.map(\.communityId))
    let catalogSources = catalogFeedSources(for: selectedIDs)
    clearSetupResults()
    isSolvingBundle = true
    errorBannerMessage = nil
    defer { if generation == solveGeneration { isSolvingBundle = false } }

    let pinnedSource = orderedPinnedDIDs.isEmpty ? pinnedDIDs.sorted() : orderedPinnedDIDs
    let pinned = pinnedSource.prefix(Self.maxPinnedAuthors).compactMap { try? DID(didString: $0) }

    if selections.isEmpty {
      let individuallySelected =
        pinned
        + explicitlyEnabledDIDs.subtracting(pinnedDIDs).sorted()
        .compactMap { try? DID(didString: $0) }
      let result = await service.hydrateSetup(.init(people: individuallySelected, feeds: topicFeeds))
      guard generation == solveGeneration, !Task.isCancelled else { return }
      let profiles = CommunityVisibility.indexed(result.people, by: \.did)
      let mergedFeeds = resolvedFeeds(recommended: topicFeeds, serviceHydrated: result.feeds)
      let pinnedFollows = individuallySelected.map {
        BlueCatbirdOnboardingDefs.RecommendedFollow(
          did: $0,
          communityId: Self.individuallySelectedCommunityID,
          communityTitle: String(localized: "Selected Accounts", comment: "Group label for accounts chosen individually during onboarding."),
          role: "",
          deliveryMode: "all_posts",
          hideReposts: false,
          whyPicked: String(localized: "You selected this account.", comment: "Explanation for an account the user chose during onboarding."),
          estimatedPostsPerWeek: 0
        )
      }
      let lineup = Self.assembleLineup(
        follows: pinnedFollows,
        bench: [],
        profilesByDID: profiles,
        excludedDIDs: excludedDIDs
      )
      guard acceptSetup(result, lineup: lineup, feeds: mergedFeeds) else { return }
      self.solvedBundle = nil
      self.hasPreparedSetup = true
      self.lineupFollows = lineup
      self.lineupProfilesByDID = profiles
      self.lineupSamplePostsByDID = [:]
      self.alreadyFollowedInLineupScenes = 0
      self.hydratedFeeds = mergedFeeds
      self.hydratedStarterPacks = []
      self.enabledFollowDIDs = isFeedsOnlyMode ? [] : Self.computeDefaultEnabledFollows(
        lineup: lineup,
        pinnedDIDs: pinnedDIDs,
        explicitlyEnabledDIDs: explicitlyEnabledDIDs,
        explicitlyDisabledDIDs: explicitlyDisabledDIDs
      )
      self.originalsOnlyDIDs = resolveOriginalsOnlyDIDs(in: lineup)
      selectedFeedURIs.formIntersection(mergedFeeds.map(\.uri))
      return
    }

    let excludedSource = orderedExcludedDIDs.isEmpty ? excludedDIDs.sorted() : orderedExcludedDIDs
    let excluded = excludedSource.prefix(Self.maxExcludedAuthors).compactMap { try? DID(didString: $0) }
    let seeds = seedFollowDIDs.prefix(Self.maxSeedFollows).compactMap { try? DID(didString: $0) }

    do {
      let input = BlueCatbirdOnboardingSolveBundle.Input(
        selections: selections,
        swipes: swipeAnswers.isEmpty ? nil : Array(swipeAnswers.prefix(8)),
        controls: currentBundleControls,
        targetSize: isLiveEngine ? nil : targetBundleSize,
        pinnedDids: pinned.isEmpty ? nil : pinned,
        excludedDids: excluded.isEmpty ? nil : excluded,
        seedFollowDids: seeds.isEmpty ? nil : seeds
      )
      let output = try await service.solveBundle(input: input)
      guard generation == solveGeneration, !Task.isCancelled else { return }
      guard output.catalogVersion == catalogVersion else {
        requireFreshCatalog()
        return
      }

      let (recommended, feedSources) = feedRecommendations(
        topics: topicFeeds, suggestions: output.feeds.filter { selectedIDs.contains($0.communityId) },
        catalogSources: catalogSources)

      let follows = output.follows.filter { selectedIDs.contains($0.communityId) }
      let bench = (output.bench ?? []).filter { selectedIDs.contains($0.communityId) }
      let followDIDObjects = (follows + bench).map(\.did)
      var postAttrByURI: [String: PostAttributionMetadata] = [:]
      var samplePostURIs: [ATProtocolURI] = []
      for rec in follows.prefix(24) {
        if let sampleURI = rec.samplePostUri {
          samplePostURIs.append(sampleURI)
          postAttrByURI[sampleURI.uriString()] = PostAttributionMetadata(
            communityId: rec.communityId,
            communityTitle: rec.communityTitle,
            authorRole: CommunityRole(rawRole: rec.role)
          )
        }
      }

      let result = await service.hydrateSetup(
        .init(posts: samplePostURIs, people: followDIDObjects, feeds: recommended),
        attributionByURI: postAttrByURI)
      guard generation == solveGeneration, !Task.isCancelled else { return }

      let profiles = CommunityVisibility.indexed(result.people, by: \.did)
      let feeds = resolvedFeeds(recommended: recommended, serviceHydrated: result.feeds)

      var postsByDID: [String: HydratedSamplePost] = [:]
      for post in result.posts where postsByDID[post.authorDID] == nil {
        postsByDID[post.authorDID] = post
      }

      let lineup = Self.assembleLineup(
        follows: follows,
        bench: bench,
        profilesByDID: profiles,
        excludedDIDs: excludedDIDs,
        communitiesById: knownCommunitiesById,
        samplePostsByDID: postsByDID
      )
      guard acceptSetup(result, lineup: lineup, feeds: feeds) else { return }
      self.lineupFollows = lineup
      self.lineupProfilesByDID = profiles
      self.lineupSamplePostsByDID = postsByDID
      self.alreadyFollowedInLineupScenes =
        Set(follows.map { $0.did.didString() }).filter { did in
          guard let profile = profiles[did], profile.did == did, !profile.isBlockedOrMuted else { return false }
          return profile.alreadyFollowing
        }.count
      self.hydratedFeeds = feeds
      self.lineupFeedSources = feedSources
      self.solvedBundle = output
      self.hasPreparedSetup = true

      self.originalsOnlyDIDs = resolveOriginalsOnlyDIDs(in: lineup)

      if isFeedsOnlyMode {
        self.enabledFollowDIDs = []
      } else {
        self.enabledFollowDIDs = Self.computeDefaultEnabledFollows(
          lineup: lineup,
          pinnedDIDs: pinnedDIDs,
          explicitlyEnabledDIDs: explicitlyEnabledDIDs,
          explicitlyDisabledDIDs: explicitlyDisabledDIDs
        )
      }

      selectedFeedURIs.formIntersection(feeds.map(\.uri))
    } catch {
      guard generation == solveGeneration, !Task.isCancelled else { return }
      errorBannerMessage = String(localized: "Couldn’t load suggestions. Try again.")
    }
  }

  public func setFeedsOnlyMode(_ feedsOnly: Bool) {
    isFeedsOnlyMode = feedsOnly
    if feedsOnly {
      pinnedDIDs.removeAll()
      orderedPinnedDIDs.removeAll()
      explicitlyEnabledDIDs.removeAll()
      enabledFollowDIDs = []
      if errorBannerMessage == Self.maxPinnedBannerMessage {
        errorBannerMessage = nil
      }
    } else {
      enabledFollowDIDs = Self.computeDefaultEnabledFollows(
        lineup: lineupFollows,
        pinnedDIDs: pinnedDIDs,
        explicitlyEnabledDIDs: explicitlyEnabledDIDs,
        explicitlyDisabledDIDs: explicitlyDisabledDIDs
      )
    }
  }

  public func toggleFeedsOnlyMode() {
    setFeedsOnlyMode(!isFeedsOnlyMode)
  }

  public func topAccountDIDs(inScene communityId: Int, limit: Int = quickSelectPerScene) -> [String] {
    lineupFollows
      .filter { $0.communityId == communityId }
      .prefix(max(1, limit))
      .map { $0.did.didString() }
  }

  public func hasSelectedTopAccounts(inScene communityId: Int, limit: Int = quickSelectPerScene) -> Bool {
    let top = topAccountDIDs(inScene: communityId, limit: limit)
    guard !top.isEmpty else { return false }
    return top.allSatisfy { enabledFollowDIDs.contains($0) }
  }

  /// Toggles selecting the top `limit` (default 3) accounts in `communityId` when the user
  /// explicitly taps `"Select top 3"` on that group.
  public func toggleSelectTopAccounts(inScene communityId: Int, limit: Int = quickSelectPerScene) {
    let top = topAccountDIDs(inScene: communityId, limit: limit)
    guard !top.isEmpty else { return }
    if top.allSatisfy({ enabledFollowDIDs.contains($0) }) {
      for did in top {
        enabledFollowDIDs.remove(did)
        pinnedDIDs.remove(did)
        orderedPinnedDIDs.removeAll { $0 == did }
        explicitlyEnabledDIDs.remove(did)
        explicitlyDisabledDIDs.insert(did)
      }
      if errorBannerMessage == Self.maxPinnedBannerMessage, pinnedDIDs.count < Self.maxPinnedAuthors {
        errorBannerMessage = nil
      }
    } else {
      isFeedsOnlyMode = false
      for did in top {
        enabledFollowDIDs.insert(did)
        explicitlyDisabledDIDs.remove(did)
        explicitlyEnabledDIDs.insert(did)
      }
    }
  }

  public func toggleFollowAccount(_ did: String) {
    if enabledFollowDIDs.contains(did) {
      enabledFollowDIDs.remove(did)
      pinnedDIDs.remove(did)
      orderedPinnedDIDs.removeAll { $0 == did }
      explicitlyEnabledDIDs.remove(did)
      explicitlyDisabledDIDs.insert(did)
      if errorBannerMessage == Self.maxPinnedBannerMessage, pinnedDIDs.count < Self.maxPinnedAuthors {
        errorBannerMessage = nil
      }
    } else {
      isFeedsOnlyMode = false
      enabledFollowDIDs.insert(did)
      explicitlyDisabledDIDs.remove(did)
      explicitlyEnabledDIDs.insert(did)
    }
  }

  public func toggleOriginalsOnly(for did: String) {
    if originalsOnlyDIDs.contains(did) {
      originalsOnlyDIDs.remove(did)
      originalsOnlyOverrides[did] = false
    } else {
      originalsOnlyDIDs.insert(did)
      originalsOnlyOverrides[did] = true
    }
  }

  private func resolveOriginalsOnlyDIDs(
    in lineup: [BlueCatbirdOnboardingDefs.RecommendedFollow]
  ) -> Set<String> {
    Set(lineup.compactMap { entry in
      let did = entry.did.didString()
      let recommended = entry.hideReposts || entry.deliveryMode == "originals_only"
      return (originalsOnlyOverrides[did] ?? recommended) ? did : nil
    })
  }

  public func excludeAndSwapAccount(_ did: String) async {
    guard !did.isEmpty else { return }
    orderedExcludedDIDs.removeAll { $0 == did }
    orderedExcludedDIDs.append(did)
    if orderedExcludedDIDs.count > Self.maxExcludedAuthors {
      let evicted = orderedExcludedDIDs.removeFirst()
      excludedDIDs.remove(evicted)
    }
    excludedDIDs.insert(did)
    pinnedDIDs.remove(did)
    orderedPinnedDIDs.removeAll { $0 == did }
    explicitlyEnabledDIDs.remove(did)
    explicitlyDisabledDIDs.remove(did)
    enabledFollowDIDs.remove(did)
    originalsOnlyDIDs.remove(did)
    originalsOnlyOverrides.removeValue(forKey: did)
    await solveStartingLineup()
  }

  public func addHarmoniousNeighborAndResolve(_ neighbor: BlueCatbirdIntelDefs.CommunitySummary) async {
    rememberCommunity(neighbor)
    if selectionWeights[neighbor.communityId] == nil {
      guard orderedSelectedCommunityIds.count < Self.maxSelectedCommunities else {
        errorBannerMessage = Self.maxScenesBannerMessage
        return
      }
      selectionWeights[neighbor.communityId] = 1
      orderedSelectedCommunityIds.append(neighbor.communityId)
    }
    await solveStartingLineup()
  }

  public func togglePinnedFeed(_ uri: String) {
    guard hydratedFeeds.contains(where: { $0.uri == uri }) else { return }
    if selectedFeedURIs.contains(uri) {
      selectedFeedURIs.remove(uri)
      explicitlyDeselectedFeedURIs.insert(uri)
    } else {
      selectedFeedURIs.insert(uri)
      explicitlyDeselectedFeedURIs.remove(uri)
    }
  }

  /// Builds the lineup from a solve: drops accounts the viewer already follows, and replaces a
  /// blocked, muted, or community-mismatched pick (such as a journalist in a developer community)
  /// with the first suitable unused bench account from the same scene, or drops it when none remain.
  static func assembleLineup(
    follows: [BlueCatbirdOnboardingDefs.RecommendedFollow],
    bench: [BlueCatbirdOnboardingDefs.RecommendedFollow],
    profilesByDID: [String: HydratedRecommendedProfile],
    excludedDIDs: Set<String>,
    communitiesById: [Int: BlueCatbirdIntelDefs.CommunitySummary] = [:],
    samplePostsByDID: [String: HydratedSamplePost] = [:]
  ) -> [BlueCatbirdOnboardingDefs.RecommendedFollow] {
    var usedDIDs = Set(follows.map { $0.did.didString() })
    var seenDIDs = Set<String>()
    var lineup: [BlueCatbirdOnboardingDefs.RecommendedFollow] = []
    lineup.reserveCapacity(follows.count)

    func isMismatchedForCommunity(
      _ follow: BlueCatbirdOnboardingDefs.RecommendedFollow,
      profile: HydratedRecommendedProfile?
    ) -> Bool {
      guard let profile, follow.communityId != Self.individuallySelectedCommunityID else { return false }
      let descriptor: CommunityMemberRelevanceClassifier.CommunityDescriptor
      if let summary = communitiesById[follow.communityId] {
        descriptor = .init(summary: summary)
      } else if !follow.communityTitle.isEmpty {
        descriptor = .init(title: follow.communityTitle)
      } else {
        return false
      }
      let postTexts = samplePostsByDID[profile.did].map { [$0.text] } ?? []
      let assessment = CommunityMemberRelevanceClassifier.assess(
        member: .init(
          handle: profile.handle,
          displayName: profile.displayName,
          bio: profile.bio,
          role: CommunityRole(rawRole: follow.role),
          whyPicked: follow.whyPicked,
          samplePostTexts: postTexts
        ),
        in: descriptor
      )
      return assessment.shouldExclude
    }

    for follow in follows {
      let did = follow.did.didString()
      guard seenDIDs.insert(did).inserted else { continue }
      let profile = profilesByDID[did]
      if profile?.alreadyFollowing == true { continue }
      let needsReplacement =
        excludedDIDs.contains(did) || profile?.did != did
        || profile?.handle.isEmpty != false || profile?.isBlockedOrMuted != false
        || isMismatchedForCommunity(follow, profile: profile)
      guard needsReplacement else {
        lineup.append(follow)
        continue
      }
      let replacement = bench.first { candidate in
        let candidateDID = candidate.did.didString()
        guard candidate.communityId == follow.communityId,
              !usedDIDs.contains(candidateDID),
              !excludedDIDs.contains(candidateDID)
        else { return false }
        guard let candidateProfile = profilesByDID[candidateDID],
          candidateProfile.did == candidateDID, !candidateProfile.handle.isEmpty
        else { return false }
        return !candidateProfile.alreadyFollowing && !candidateProfile.isBlockedOrMuted
          && !isMismatchedForCommunity(candidate, profile: candidateProfile)
      }
      if let replacement {
        usedDIDs.insert(replacement.did.didString())
        lineup.append(replacement)
      }
    }
    return lineup
  }

  // MARK: - Warm-Start Orbit X-Ray, Hardware vDSP Cosine Affinity & Local Re-Ranking

  /// Computes cosine similarity between the user's 256-d neighborhood vector and N contiguous 256-d centroids
  /// using `Accelerate.vDSP` matrix-vector multiplication (`vDSP_mmul`).
  nonisolated public static func computeOrbitAffinitiesVDSP(
    userVector: [Float],
    centroidsFlat: [Float],
    centroidCount: Int
  ) -> [Float] {
    let dim = 256
    precondition(userVector.count == dim, "Expected 256-d S17 vector")
    precondition(centroidsFlat.count == centroidCount * dim, "Contiguous centroid matrix mismatch")
    guard centroidCount > 0 else { return [] }

    var userNormSq: Float = 0
    vDSP_svesq(userVector, 1, &userNormSq, vDSP_Length(dim))
    let userInvNorm = 1.0 / max(sqrt(userNormSq), 1e-6)
    var normalizedUser = [Float](repeating: 0, count: dim)
    var scale = userInvNorm
    vDSP_vsmul(userVector, 1, &scale, &normalizedUser, 1, vDSP_Length(dim))

    var affinities = [Float](repeating: 0, count: centroidCount)
    vDSP_mmul(
      centroidsFlat, 1,
      normalizedUser, 1,
      &affinities, 1,
      vDSP_Length(centroidCount),
      vDSP_Length(1),
      vDSP_Length(dim)
    )
    return affinities
  }

  /// A follow count can choose a starting screen, but says nothing about any specific group.
  public func prefetchWarmStartIfEligible(userDID: String, followsCount: Int, seeds: [String]? = nil) async {
    guard followsCount >= Self.warmStartFollowThreshold else {
      cohortBranch = .coldStart(cameFromStarterPack: StarterPackOnboardingManager.shared.pendingContext != nil)
      return
    }

    cohortBranch = .warmStart(existingFollowsCount: followsCount)
    let clock = ContinuousClock()
    let started = clock.now
    let interval = OnboardingTelemetry.beginWarmBundleInterval()

    await loadInitialCatalog(using: seeds)
    let elapsed = started.duration(to: clock.now)
    let elapsedMs = Double(elapsed.components.seconds) * 1_000.0
      + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
    OnboardingTelemetry.endWarmBundleInterval(
      interval,
      elapsedMs: elapsedMs,
      clusterCount: detectedOrbitClusters.count
    )
  }

  public func setOrbitDisposition(_ disposition: OrbitClusterDisposition, for clusterID: String) {
    guard let idx = detectedOrbitClusters.firstIndex(where: { $0.id == clusterID }) else { return }
    detectedOrbitClusters[idx].disposition = disposition
    if let cid = detectedOrbitClusters[idx].communityId ?? Int(clusterID) {
      switch disposition {
      case .quiet:
        selectionWeights.removeValue(forKey: cid)
        orderedSelectedCommunityIds.removeAll { $0 == cid }
      case .keep:
        selectionWeights[cid] = 1
        if !orderedSelectedCommunityIds.contains(cid) {
          orderedSelectedCommunityIds.append(cid)
        }
      case .boost:
        selectionWeights[cid] = 2
        if !orderedSelectedCommunityIds.contains(cid) {
          orderedSelectedCommunityIds.append(cid)
        }
      }
    }
    OnboardingHaptics.selection()
    rerankPreviewPostsLocally()
  }

  /// Injects synthetic or pre-hydrated preview posts for local vDSP re-ranking tests and instant UI transitions.
  public func seedPreviewPostsForLocalRerank(_ posts: [HydratedSamplePost], estimatedDaily: Int = 52) {
    self.rawHydratedPreviewPosts = posts
    self.baseEstimatedDailyPosts = estimatedDaily
    self.basePreviewPace = pace
    self.basePreviewRepostTamer = originalsOnlyForHeavyReposters
    rerankPreviewPostsLocally()
  }

  /// Re-ranks hydrated preview posts locally in <2ms using `OnboardingPreviewRanker` + `vDSP`.
  public func rerankPreviewPostsLocally() {
    let clock = ContinuousClock()
    let started = clock.now
    let signpost = OnboardingTelemetry.beginVDSPRerankInterval()

    let source = rawHydratedPreviewPosts.isEmpty ? previewPosts : rawHydratedPreviewPosts
    let activeShare: Double = detectedOrbitClusters.isEmpty
      ? 1.0
      : Double(detectedOrbitClusters.filter { $0.disposition != .quiet }.count)
        / Double(max(detectedOrbitClusters.count, 1))
    let currentPaceFactor = Self.paceCadenceWeight(pace)
    let basePaceFactor = Self.paceCadenceWeight(basePreviewPace)
    let currentTamerFactor: Double = originalsOnlyForHeavyReposters ? 0.82 : 1.0
    let baseTamerFactor: Double = basePreviewRepostTamer ? 0.82 : 1.0
    let relativeScale = (currentPaceFactor / basePaceFactor) * (currentTamerFactor / baseTamerFactor) * max(activeShare, 0.25)
    self.previewEstimatedDailyPosts = max(
      1,
      Int((Double(max(baseEstimatedDailyPosts, 1)) * relativeScale).rounded())
    )

    guard !source.isEmpty else {
      let elapsed = started.duration(to: clock.now)
      lastVDSPRerankDurationMs = Double(elapsed.components.seconds) * 1_000.0
        + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
      OnboardingTelemetry.endVDSPRerankInterval(signpost, elapsedMs: lastVDSPRerankDurationMs, candidateCount: 0)
      return
    }

    var dispositionByCommID: [Int: OrbitClusterDisposition] = [:]
    for cluster in detectedOrbitClusters {
      if let cid = cluster.communityId ?? Int(cluster.id) {
        dispositionByCommID[cid] = cluster.disposition
      }
    }

    let noisySet = Set(heavyReposterDIDs)
    let ragePenalty: Double = switch selectedTemperature {
    case .cool: 2.4
    case .warm: 0.9
    case .unfiltered: 0.05
    }
    let perAuthorCap = switch pace {
    case .value_calm: 1
    case .value_balanced, .unknown: 2
    case .value_lively: 3
    }
    let limit = switch pace {
    case .value_calm: 12
    case .value_balanced, .unknown: 16
    case .value_lively: 20
    }

    var filteredPosts: [HydratedSamplePost] = []
    filteredPosts.reserveCapacity(source.count)
    var candidates: [OnboardingPreviewRanker.Candidate] = []
    candidates.reserveCapacity(source.count)

    for (index, post) in source.enumerated() {
      let disp: OrbitClusterDisposition? = {
        if let cid = post.communityId, let d = dispositionByCommID[cid] { return d }
        return nil
      }()
      if disp == .quiet {
        continue
      }

      let weightBoost: Double = {
        if pinnedDIDs.contains(post.authorDID) { return 2.5 }
        if disp == .boost { return 2.0 }
        if let cid = post.communityId, (selectionWeights[cid] ?? 1) >= 2 { return 1.85 }
        return 1.0
      }()

      let roleQuality: Double = switch post.authorRole {
      case .visualMaker: 0.95
      case .anchorCreator: 0.90
      case .projectOrStudio: 0.84
      case .conversationalist: selectedTemperature == .cool ? 0.68 : 0.85
      case .sceneCurator: originalsOnlyForHeavyReposters ? 0.58 : 0.80
      case nil: 0.78
      }

      let tamerFactor: Double = (originalsOnlyForHeavyReposters && noisySet.contains(post.authorDID)) ? 0.62 : 1.0
      let replyToLikePermille = min(
        1_000,
        Int((Double(max(post.replyCount, 0)) / Double(max(post.likeCount + post.replyCount, 1))) * 1_000.0)
      )

      filteredPosts.append(post)
      candidates.append(
        OnboardingPreviewRanker.Candidate(
          id: post.uri,
          authorDID: post.authorDID,
          semanticSimilarity: weightBoost * tamerFactor,
          socialAffinity: pinnedDIDs.contains(post.authorDID) ? 1.0 : 0.5,
          quality: roleQuality,
          recency: max(0.1, 1.0 - Double(index) * 0.03),
          rageBaitPermille: replyToLikePermille
        )
      )
    }

    let ranked = OnboardingPreviewRanker.rank(
      candidates,
      semanticWeight: 1.35,
      socialWeight: 0.75,
      qualityWeight: 0.90,
      recencyWeight: 0.35,
      rageBaitPenalty: ragePenalty,
      perAuthorCap: perAuthorCap,
      limit: limit
    )

    let postByURI = Dictionary(uniqueKeysWithValues: filteredPosts.map { ($0.uri, $0) })
    self.previewPosts = ranked.compactMap { postByURI[$0.id] }

    let elapsed = started.duration(to: clock.now)
    self.lastVDSPRerankDurationMs = Double(elapsed.components.seconds) * 1_000.0
      + Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
    OnboardingTelemetry.endVDSPRerankInterval(
      signpost,
      elapsedMs: lastVDSPRerankDurationMs,
      candidateCount: candidates.count
    )
  }

  private static func paceCadenceWeight(_ pace: BlueCatbirdOnboardingDefs.BundleControlsPace) -> Double {
    switch pace {
    case .value_calm: 0.68
    case .value_balanced, .unknown: 1.0
    case .value_lively: 1.42
    }
  }

  /// Builds the atomic `LensCalibrationCommitPayload` from current Cold-Start or Warm-Start state.
  public func makeCommitPayload(userDID: String) -> LensCalibrationCommitPayload {
    let orderedFollows = lineupFollows.map { $0.did.didString() }
      .filter { enabledFollowDIDs.contains($0) }

    var effectiveOriginalsOnly = originalsOnlyDIDs.intersection(Set(orderedFollows))
    if originalsOnlyForHeavyReposters {
      effectiveOriginalsOnly.formUnion(heavyReposterDIDs)
    }

    let quietedClusters = detectedOrbitClusters.filter { $0.disposition == .quiet }

    let orderedFeeds = hydratedFeeds
      .map(\.uri)
      .filter { selectedFeedURIs.contains($0) }

    return LensCalibrationCommitPayload(
      userDID: userDID,
      didsToFollow: orderedFollows,
      originalsOnlyDIDs: effectiveOriginalsOnly,
      quietedClusterIDs: quietedClusters.map(\.id),
      quietedClusterTitles: quietedClusters.map(\.title),
      pinnedFeedURIs: orderedFeeds,
      pace: pace,
      temperature: selectedTemperature
    )
  }
}
