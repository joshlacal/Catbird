import Foundation
import Observation
import OSLog
import Petrel
import PetrelCatbird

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
    case celebration = 4

    public var id: Int { rawValue }

    public var title: String {
      switch self {
      case .explorer: String(localized: "Choose Topics", comment: "Onboarding step title for topic and group picker.")
      case .calibration: String(localized: "Feed Pace", comment: "Onboarding optional feed pace title.")
      case .preview: String(localized: "Sample Posts", comment: "Onboarding sample post preview title.")
      case .lineup: String(localized: "Feeds & Accounts", comment: "Onboarding feeds and optional accounts setup title.")
      case .celebration: String(localized: "Setup Saved", comment: "Onboarding completion title.")
      }
    }

    public var shortNumberLabel: String {
      String(
        localized: "Step \(rawValue + 1) of \(Self.allCases.count)",
        comment: "Progress step indicator in scene onboarding — %1$lld is current step number, %2$lld is total steps."
      )
    }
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
  public static let quickSelectPerScene = 3

  public let mode: ExperienceMode
  public let initialInterests: [String]
  @ObservationIgnored private let service: any CatbirdIntelligenceServicing
  @ObservationIgnored private let logger = Logger(subsystem: "blue.catbird", category: "SceneOnboardingVM")
  @ObservationIgnored private var searchDebounceTask: Task<Void, Never>?
  @ObservationIgnored private var searchGeneration: UInt64 = 0
  /// Rewrites a weak search into catalog phrases on device; replaceable in tests.
  @ObservationIgnored var queryExpander: @Sendable (String) async -> [String] = { query in
    await OnboardingQueryExpander.expand(query)
  }
  /// Counts lineup solves, so a slower earlier solve cannot overwrite a newer one.
  @ObservationIgnored private var solveGeneration: UInt64 = 0
  private var orderedPinnedDIDs: [String] = []
  private var orderedExcludedDIDs: [String] = []
  private var explicitlyEnabledDIDs: Set<String> = []
  private var explicitlyDisabledDIDs: Set<String> = []
  private var originalsOnlyOverrides: [String: Bool] = [:]
  @ObservationIgnored private var explicitlyDeselectedFeedURIs: Set<String> = []
  @ObservationIgnored private var introducedDefaultFeedURIs: Set<String> = []
  @ObservationIgnored private var visitedIntermediateBeat: Bool = false

  // MARK: - Navigation & Service Availability

  public var currentBeat: Beat = .explorer
  public private(set) var isLoadingCatalog: Bool = false
  public private(set) var shouldFallbackToLegacySuggested: Bool = false
  public var errorBannerMessage: String?

  // MARK: - Step 1: Unified Topic, Lens & Scene Explorer State

  public private(set) var catalogVersion: String = ""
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
  private var topicFeedNameRequests = Set<String>()
  /// Free-text topics added by the user (e.g. "chicken news", "interior decorators", "Netflix").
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

  private struct TasteTuneSnapshot {
    let pace: BlueCatbirdOnboardingDefs.BundleControlsPace
    let originalsOnlyForHeavyReposters: Bool
    let swipeAnswers: [BlueCatbirdOnboardingDefs.CalibrationSwipeAnswer]
    let activeDuelIndex: Int
  }

  @ObservationIgnored private var tasteTuneSnapshot: TasteTuneSnapshot?
  public private(set) var didAutoSeedDefaultScenes: Bool = false

  public var isShowingTasteTuneSheet: Bool = false
  public private(set) var isLoadingSwipes: Bool = false
  public private(set) var calibrationCards: [BlueCatbirdOnboardingDefs.CalibrationSwipeCard] = []
  public private(set) var activeDuelIndex: Int = 0
  public private(set) var swipeAnswers: [BlueCatbirdOnboardingDefs.CalibrationSwipeAnswer] = []
  public private(set) var duelPostsByURI: [String: HydratedSamplePost] = [:]

  public var pace: BlueCatbirdOnboardingDefs.BundleControlsPace = .value_balanced
  public var originalsOnlyForHeavyReposters: Bool = true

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
  public private(set) var hydratedStarterPacks: [HydratedStarterPackOption] = []

  public private(set) var pinnedDIDs: Set<String> = []
  public private(set) var excludedDIDs: Set<String> = []
  public private(set) var enabledFollowDIDs: Set<String> = []
  public private(set) var originalsOnlyDIDs: Set<String> = []
  public private(set) var selectedFeedURIs: Set<String> = []
  public private(set) var isFeedsOnlyMode: Bool = false

  // MARK: - Commit State

  public private(set) var isCommitting: Bool = false
  public private(set) var commitReceipt: OnboardingCommitReceipt?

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
    !orderedSelectedCommunityIds.isEmpty
      || !selectedTopicFeedURIs.isEmpty
      || !customTopics.isEmpty
      || !selectedBlueskyInterests.isEmpty
      || individuallySelectedAccountCount > 0
      || hasInterestChanges
  }

  var canCommitSetup: Bool {
    hasPreparedSetup && !isSolvingBundle && !isCommitting
      && (activeFollowCount > 0 || activePinnedFeedCount > 0 || hasInterestChanges)
  }

  /// Topic feeds the catalog attached to the groups matching the current search.
  public var matchedSearchTopicFeeds: [OnboardingTopicFeed] {
    guard !trimmedSearchQuery.isEmpty else { return [] }
    return OnboardingTopicFeed.collect(
      from: Array(displayedCommunities.prefix(6)),
      names: topicFeedNames,
      limit: 3
    )
  }

  /// Topic feeds offered before any search: those attached to the featured and related groups.
  public var suggestedTopicFeeds: [OnboardingTopicFeed] {
    OnboardingTopicFeed.collect(
      from: warmStartCommunities + featuredCommunities,
      names: topicFeedNames,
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

  /// Topic feed URIs to pin: explicit picks, feeds that matched an added topic, then feeds of
  /// picked groups, each once and in that order.
  public var activeTopicFeedURIs: [String] {
    var ordered: [String] = []
    var seen = Set<String>()
    func append(_ uri: String) {
      if seen.insert(uri).inserted { ordered.append(uri) }
    }
    for uri in selectedTopicFeedURIs.sorted() { append(uri) }
    for topic in customTopics {
      for uri in customTopicFeedURIs[topic.lowercased()] ?? [] { append(uri) }
    }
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

  /// Plain factual completion line stating what was saved.
  public var celebrationSummaryLine: String {
    guard let receipt = commitReceipt else {
      return String(
        localized: "Feeds and optional accounts ready to save.",
        comment: "Default completion summary before commit receipt is available."
      )
    }
    switch receipt.followedCount {
    case 0:
      return String(
        localized: "Pinned feeds saved to your home bar.",
        comment: "Completion summary when onboarding saved feeds with zero new follows."
      )
    case 1:
      return String(
        localized: "Followed 1 account.",
        comment: "Completion summary stating that 1 account was followed."
      )
    default:
      return String(
        localized: "Followed \(receipt.followedCount) accounts.",
        comment: "Completion summary stating how many accounts were followed — variable is followed count."
      )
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
      introducedDefaultFeedURIs.remove(feed.uri)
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
      introducedDefaultFeedURIs.remove(feed.uri)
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

  /// Remembers the topic feeds attached to `communities` and fetches their real names once.
  private func noteTopicFeeds(in communities: [BlueCatbirdIntelDefs.CommunitySummary]) {
    let feeds = OnboardingTopicFeed.collect(from: communities, names: topicFeedNames)
    rememberTopicFeeds(feeds)
    let missing = feeds.map(\.uri).filter { topicFeedNames[$0] == nil && topicFeedNameRequests.insert($0).inserted }
    guard !missing.isEmpty else { return }
    let recommended = missing.compactMap { uri -> BlueCatbirdOnboardingDefs.RecommendedFeed? in
      guard let atURI = try? ATProtocolURI(uriString: uri) else { return nil }
      return BlueCatbirdOnboardingDefs.RecommendedFeed(
        uri: atURI,
        communityId: 0,
        communityTitle: knownTopicFeedsByURI[uri]?.communityTitle ?? ""
      )
    }
    Task { @MainActor [weak self] in
      guard let self else { return }
      let hydrated = await self.service.hydrateFeeds(recommended: recommended)
      for feed in hydrated where !feed.displayName.isEmpty {
        self.topicFeedNames[feed.uri] = feed.displayName
      }
    }
  }

  // MARK: - Explorer Actions: Load, Filter, Search, Pick, Boost, Peek

  public func startEntry(_ entryPoint: EntryPoint) async {
    await loadInitialCatalog()
    guard !shouldFallbackToLegacySuggested, !catalogVersion.isEmpty else { return }
    switch entryPoint {
    case .explorer:
      break
    case .quickCalibrate:
      seedDefaultScenesForQuickRerun(limit: 4)
      if canAdvanceFromExplorer {
        await advanceFromExplorerToCalibration()
      }
    case .lineup:
      seedDefaultScenesForQuickRerun(limit: 4)
      if canAdvanceFromExplorer {
        await advanceToStartingLineup()
      }
    }
  }

  private func seedDefaultScenesForQuickRerun(limit: Int) {
    guard orderedSelectedCommunityIds.isEmpty else { return }
    let candidates = warmStartCommunities.isEmpty ? featuredCommunities : warmStartCommunities
    let seeded = Array(candidates.prefix(limit))
    guard !seeded.isEmpty else { return }
    for community in seeded {
      toggleCommunity(community)
    }
    didAutoSeedDefaultScenes = !orderedSelectedCommunityIds.isEmpty
  }

  public func removeAutoSeededSceneAndRefresh(communityId: Int) async {
    removeSelection(communityId: communityId)
    if orderedSelectedCommunityIds.isEmpty {
      didAutoSeedDefaultScenes = false
      currentBeat = .explorer
      return
    }
    if currentBeat == .calibration {
      await loadCalibrationSwipes()
    } else if currentBeat == .lineup {
      await solveStartingLineup()
    }
  }

  public func openTopicExplorerToAdjustSeededScenes() {
    didAutoSeedDefaultScenes = false
    currentBeat = .explorer
  }

  public func reloadInitialCatalog() async {
    catalogVersion = ""
    errorBannerMessage = nil
    shouldFallbackToLegacySuggested = false
    await loadInitialCatalog()
  }

  public func resetSession() async {
    searchDebounceTask?.cancel()
    searchGeneration &+= 1
    currentBeat = .explorer
    visitedIntermediateBeat = false
    didAutoSeedDefaultScenes = false
    tasteTuneSnapshot = nil
    isShowingTasteTuneSheet = false
    errorBannerMessage = nil
    shouldFallbackToLegacySuggested = false
    searchQuery = ""
    selectedMacroCategory = .all
    selectedSceneSlug = nil
    isSearching = false
    selectedTopicFeedURIs = []
    customTopicFeedURIs = [:]
    customTopicInterestIDs = [:]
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
    hasPreparedSetup = false
    solvedBundle = nil
    lineupFollows = []
    lineupProfilesByDID = [:]
    lineupSamplePostsByDID = [:]
    alreadyFollowedInLineupScenes = 0
    hydratedFeeds = []
    hydratedStarterPacks = []
    pinnedDIDs = []
    orderedPinnedDIDs = []
    excludedDIDs = []
    orderedExcludedDIDs = []
    explicitlyEnabledDIDs = []
    explicitlyDisabledDIDs = []
    originalsOnlyOverrides = [:]
    explicitlyDeselectedFeedURIs = []
    introducedDefaultFeedURIs = []
    enabledFollowDIDs = []
    originalsOnlyDIDs = []
    selectedFeedURIs = []
    isFeedsOnlyMode = false
    commitReceipt = nil
    if catalogVersion.isEmpty {
      await loadInitialCatalog()
    } else {
      displayedCommunities = featuredCommunities
    }
  }

  public func loadInitialCatalog() async {
    guard catalogVersion.isEmpty, !isLoadingCatalog else { return }
    isLoadingCatalog = true
    errorBannerMessage = nil
    defer { isLoadingCatalog = false }

    let seeds = Array(await service.fetchSeedFollowDIDs(limit: 50).prefix(Self.maxSeedFollows))
    self.seedFollowDIDs = seeds

    do {
      let output = try await service.getCatalog(
        seedFollowDIDs: seeds,
        query: nil,
        macroCategory: nil,
        limit: 60
      )
      self.catalogVersion = output.catalogVersion
      self.totalCommunitiesCount = output.totalCommunities
      self.scenes = output.scenes
      self.featuredCommunities = output.featuredCommunities
      self.warmStartCommunities = output.warmStartCommunities
      if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          && selectedMacroCategory == .all
          && selectedSceneSlug == nil {
        self.displayedCommunities = output.featuredCommunities
      }
      indexCommunities(output.featuredCommunities)
      indexCommunities(output.warmStartCommunities)
    } catch CatbirdIntelligenceError.serviceUnavailable {
      logger.info("Community Intelligence XRPC unavailable (503); falling back to legacy suggestions.")
      if mode == .newAccountOnboarding {
        self.shouldFallbackToLegacySuggested = true
      } else {
        self.errorBannerMessage = CatbirdIntelligenceError.serviceUnavailable.errorDescription
      }
    } catch {
      logger.error("Failed to load scene catalog: \(error.localizedDescription)")
      if mode == .newAccountOnboarding {
        self.shouldFallbackToLegacySuggested = true
      } else {
        self.errorBannerMessage = String(
          localized: "Couldn’t load community scenes right now. Try again.",
          comment: "Error banner when community scene catalog fails to load."
        )
      }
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
    if currentBeat == .explorer {
      didAutoSeedDefaultScenes = false
    }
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
    if currentBeat == .explorer {
      didAutoSeedDefaultScenes = false
    }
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
    if currentBeat == .explorer {
      didAutoSeedDefaultScenes = false
    }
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
    let lensSlugs = selectedTopicFeedURIs.sorted().compactMap(OnboardingFirstPartyFeeds.slug(for:))
    return OnboardingManager.ExplorerSelectionSnapshot(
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
        introducedDefaultURIs: introducedDefaultFeedURIs.sorted()
      ),
      tasteControls: .init(
        pace: pace.rawValue,
        originalsOnlyForHeavyReposters: originalsOnlyForHeavyReposters
      )
    )
  }

  /// Restores the saved choices before solving a resumed setup lineup.
  func restoreExplorerSnapshot(_ snapshot: OnboardingManager.ExplorerSelectionSnapshot) async {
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
      let uri = OnboardingFirstPartyFeeds.uri(forSlug: slug)
      selectedTopicFeedURIs.insert(uri)
      explicitlyDeselectedFeedURIs.remove(uri)
      introducedDefaultFeedURIs.remove(uri)
    }
    customTopicFeedURIs = [:]
    for topic in snapshot.customTopics {
      addCustomTopic(topic)
      let key = topic.lowercased()
      if let saved = snapshot.customTopicFeedURIs?[key], !saved.isEmpty {
        customTopicFeedURIs[key] = saved.filter(OnboardingFirstPartyFeeds.isTopicFeed)
      }
      if let saved = snapshot.customTopicInterestIDs?[key], !saved.isEmpty {
        customTopicInterestIDs[key] = saved.compactMap(BlueskyInterests.normalizedID)
      }
    }
    if let choices = snapshot.feedChoices {
      selectedFeedURIs = Set(choices.selectedURIs)
      explicitlyDeselectedFeedURIs = Set(choices.deselectedURIs)
      introducedDefaultFeedURIs = Set(choices.introducedDefaultURIs)
    }
    let validPicks = snapshot.communities
      .prefix(Self.maxSelectedCommunities)
      .filter { $0.communityId > 0 }

    var seenUncached = Set<Int>()
    let uncachedIds = validPicks.compactMap { pick -> Int? in
      let cid = pick.communityId
      guard knownCommunitiesById[cid] == nil, seenUncached.insert(cid).inserted else {
        return nil
      }
      return cid
    }

    let fetchedById: [Int: BlueCatbirdIntelDefs.CommunitySummary]
    if uncachedIds.isEmpty {
      fetchedById = [:]
    } else {
      let service = self.service
      let maxConcurrent = Self.maxConcurrentRestoreCommunityFetches
      fetchedById = await withTaskGroup(of: (Int, BlueCatbirdIntelDefs.CommunitySummary?).self) { group in
        var nextIndex = 0
        let initialCount = min(maxConcurrent, uncachedIds.count)
        for _ in 0..<initialCount {
          let cid = uncachedIds[nextIndex]
          nextIndex += 1
          group.addTask {
            let fetched = try? await service.getCommunity(communityId: cid).community
            return (cid, fetched)
          }
        }
        var collected: [Int: BlueCatbirdIntelDefs.CommunitySummary] = [:]
        collected.reserveCapacity(uncachedIds.count)
        while let (cid, community) = await group.next() {
          if let community {
            collected[cid] = community
          }
          if nextIndex < uncachedIds.count {
            let nextCid = uncachedIds[nextIndex]
            nextIndex += 1
            group.addTask {
              let fetched = try? await service.getCommunity(communityId: nextCid).community
              return (nextCid, fetched)
            }
          }
        }
        return collected
      }
    }

    for pick in validPicks {
      let cid = pick.communityId
      if let fetched = fetchedById[cid] {
        rememberCommunity(fetched)
      }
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

  public func selectMacroCategory(_ category: OnboardingMacroCategory) async {
    selectedMacroCategory = category
    selectedSceneSlug = nil
    await performSearchNow()
  }

  public func selectSceneFilter(slug: String?) async {
    if selectedSceneSlug == slug {
      selectedSceneSlug = nil
    } else {
      selectedSceneSlug = slug
    }
    await performSearchNow()
  }

  public func updateSearchQuery(_ query: String) {
    searchQuery = query
    searchDebounceTask?.cancel()
    searchGeneration &+= 1
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty && selectedMacroCategory == .all && selectedSceneSlug == nil {
      displayedCommunities = featuredCommunities
      isSearching = false
      return
    }
    let scheduledGeneration = searchGeneration
    searchDebounceTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(180))
      guard !Task.isCancelled, let self, self.searchGeneration == scheduledGeneration else { return }
      await self.performSearchNow()
    }
  }

  public func performSearchNow() async {
    searchDebounceTask?.cancel()
    searchGeneration &+= 1
    let generation = searchGeneration
    let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty && selectedMacroCategory == .all && selectedSceneSlug == nil {
      displayedCommunities = featuredCommunities
      isSearching = false
      return
    }

    isSearching = true
    defer {
      if self.searchGeneration == generation {
        isSearching = false
      }
    }

    do {
      let out = try await service.listCommunities(
        query: trimmed.isEmpty ? nil : trimmed,
        macroCategory: selectedMacroCategory.queryValue,
        sceneSlug: selectedSceneSlug,
        limit: 48,
        cursor: nil
      )
      guard !Task.isCancelled, self.searchGeneration == generation else { return }
      indexCommunities(out.communities)
      displayedCommunities = out.communities
      if !trimmed.isEmpty && out.communities.count < Self.expansionThreshold {
        await expandSearch(trimmed, generation: generation)
      }
    } catch {
      guard !Task.isCancelled, self.searchGeneration == generation else { return }
      logger.error("Community search failed: \(error.localizedDescription)")
    }
  }

  /// Searches with fewer matches than this also try the on-device rewrites of the query.
  static let expansionThreshold = 4

  /// Adds groups found by the on-device rewrites of `query` after the direct matches.
  private func expandSearch(_ query: String, generation: UInt64) async {
    let phrases = await queryExpander(query)
    guard !phrases.isEmpty, !Task.isCancelled, searchGeneration == generation else { return }
    let macroCategory = selectedMacroCategory.queryValue
    let sceneSlug = selectedSceneSlug
    let service = self.service
    let results = await withTaskGroup(of: (Int, [BlueCatbirdIntelDefs.CommunitySummary]).self) { group in
      for (index, phrase) in phrases.enumerated() {
        group.addTask {
          let out = try? await service.listCommunities(
            query: phrase,
            macroCategory: macroCategory,
            sceneSlug: sceneSlug,
            limit: 12,
            cursor: nil
          )
          return (index, out?.communities ?? [])
        }
      }
      var collected: [(Int, [BlueCatbirdIntelDefs.CommunitySummary])] = []
      for await item in group { collected.append(item) }
      return collected.sorted { $0.0 < $1.0 }.map(\.1)
    }
    guard !Task.isCancelled, searchGeneration == generation else { return }
    var merged = displayedCommunities
    var seen = Set(merged.map(\.communityId))
    for communities in results {
      for community in communities where seen.insert(community.communityId).inserted {
        merged.append(community)
      }
    }
    let added = Array(merged.dropFirst(displayedCommunities.count))
    guard !added.isEmpty else { return }
    indexCommunities(added)
    displayedCommunities = merged
  }

  public func openPeek(for summary: BlueCatbirdIntelDefs.CommunitySummary) async {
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

      async let postsTask = service.hydratePosts(uris: postURIs, attributionByURI: attrMap)
      await sceneProfiles.load(firstMemberBatch)
      let hydratedPosts = await postsTask

      guard activePeek?.community.communityId == summary.communityId else { return }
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
      if activePeek?.community.communityId == summary.communityId {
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
    guard canAdvanceFromExplorer else { return }
    visitedIntermediateBeat = false
    await advanceToStartingLineup()
  }

  public func openOptionalTasteTuneSheet() async {
    tasteTuneSnapshot = TasteTuneSnapshot(
      pace: pace,
      originalsOnlyForHeavyReposters: originalsOnlyForHeavyReposters,
      swipeAnswers: swipeAnswers,
      activeDuelIndex: activeDuelIndex
    )
    isShowingTasteTuneSheet = true
    if calibrationCards.isEmpty && !currentSelectionsPayload.isEmpty {
      await loadCalibrationSwipes()
    }
  }

  public func cancelOptionalTasteTuneSheet() {
    if let snapshot = tasteTuneSnapshot {
      pace = snapshot.pace
      originalsOnlyForHeavyReposters = snapshot.originalsOnlyForHeavyReposters
      swipeAnswers = snapshot.swipeAnswers
      activeDuelIndex = snapshot.activeDuelIndex
    }
    tasteTuneSnapshot = nil
    isShowingTasteTuneSheet = false
  }

  public func closeOptionalTasteTuneSheetAndRefresh() async {
    tasteTuneSnapshot = nil
    isShowingTasteTuneSheet = false
    if currentBeat == .lineup && !currentSelectionsPayload.isEmpty {
      await solveStartingLineup()
    }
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
        maxSwipes: 4
      )
      self.calibrationCards = output.swipes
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
      if isShowingTasteTuneSheet {
        await closeOptionalTasteTuneSheetAndRefresh()
      } else {
        await advanceToPreview()
      }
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

    if activeDuelIndex + 1 < calibrationCards.count {
      activeDuelIndex += 1
    } else if isShowingTasteTuneSheet {
      await closeOptionalTasteTuneSheetAndRefresh()
    } else {
      await advanceToPreview()
    }
  }

  public func skipCalibrationDuels() async {
    if isShowingTasteTuneSheet {
      await closeOptionalTasteTuneSheetAndRefresh()
    } else {
      await advanceToPreview()
    }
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
      self.previewPosts = await service.hydratePosts(uris: uris, attributionByURI: attr)
    } catch {
      logger.error("Preview timeline load failed: \(error.localizedDescription)")
      self.previewPosts = []
    }
  }

  public func updatePace(_ newPace: BlueCatbirdOnboardingDefs.BundleControlsPace) async {
    guard pace != newPace else { return }
    pace = newPace
    if isShowingTasteTuneSheet {
      return
    }
    if currentBeat == .preview {
      await loadTimelinePreview()
    } else if currentBeat == .lineup {
      await solveStartingLineup()
    }
  }

  public func setSmartRepostTamer(_ enabled: Bool) async {
    guard originalsOnlyForHeavyReposters != enabled else { return }
    originalsOnlyForHeavyReposters = enabled
    if isShowingTasteTuneSheet {
      return
    }
    if currentBeat == .preview {
      await loadTimelinePreview()
    } else if currentBeat == .lineup {
      await solveStartingLineup()
    }
  }

  public func togglePinAuthor(did: String) {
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
    currentBeat = .lineup
    await solveStartingLineup()
  }

  public var previousBeat: Beat? {
    switch currentBeat {
    case .explorer, .celebration:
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

  private func buildFirstPartyRecommendedFeeds() -> [BlueCatbirdOnboardingDefs.RecommendedFeed] {
    var feeds: [BlueCatbirdOnboardingDefs.RecommendedFeed] = []
    if let discoverURI = try? ATProtocolURI(uriString: OnboardingFirstPartyFeeds.discoverFeedURI) {
      feeds.append(
        BlueCatbirdOnboardingDefs.RecommendedFeed(
          uri: discoverURI,
          communityId: 0,
          communityTitle: String(localized: "Catbird Discovery", comment: "Attribution label for Catbird Discover feed.")
        )
      )
    }
    for uri in activeTopicFeedURIs {
      if let atURI = try? ATProtocolURI(uriString: uri) {
        feeds.append(
          BlueCatbirdOnboardingDefs.RecommendedFeed(
            uri: atURI,
            communityId: 0,
            communityTitle: knownTopicFeedsByURI[uri]?.communityTitle ?? ""
          )
        )
      }
    }
    return feeds
  }

  private func mergeAndFallbackHydratedFeeds(
    recommended: [BlueCatbirdOnboardingDefs.RecommendedFeed],
    serviceHydrated: [HydratedFeedOption]
  ) -> [HydratedFeedOption] {
    var byURI: [String: HydratedFeedOption] = [:]
    for item in serviceHydrated {
      byURI[item.uri] = item
    }
    var ordered: [HydratedFeedOption] = []
    var seen = Set<String>()
    for rec in recommended {
      let key = rec.uri.uriString()
      guard seen.insert(key).inserted else { continue }
      if let hydrated = byURI[key] {
        ordered.append(hydrated)
      } else if let builtIn = OnboardingFirstPartyFeeds.builtInHydratedFeed(
        for: key,
        preferredCommunityTitle: rec.communityTitle
      ) {
        ordered.append(builtIn)
      } else if let feed = topicFeed(for: key) {
        ordered.append(
          HydratedFeedOption(
            uri: feed.uri,
            displayName: feed.title,
            creatorHandle: OnboardingFirstPartyFeeds.creatorHandle,
            description: "",
            avatarURL: nil,
            likeCount: 0,
            communityTitle: feed.communityTitle
          )
        )
      }
    }
    return ordered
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

  public func solveStartingLineup() async {
    let selections = currentSelectionsPayload
    let firstPartyFeeds = buildFirstPartyRecommendedFeeds()
    let pinnedSource = orderedPinnedDIDs.isEmpty ? pinnedDIDs.sorted() : orderedPinnedDIDs
    let pinned = pinnedSource.prefix(Self.maxPinnedAuthors).compactMap { try? DID(didString: $0) }

    // Topic-only / Feeds-First path (0 scenes picked, >= 1 topic lens or interest selected):
    // Hydrate Discover + matched Topic Lenses immediately without requiring bulk follows.
    if selections.isEmpty {
      solveGeneration &+= 1
      let generation = solveGeneration
      isSolvingBundle = true
      errorBannerMessage = nil
      defer { if generation == solveGeneration { isSolvingBundle = false } }

      let individuallySelected = pinned + explicitlyEnabledDIDs.subtracting(pinnedDIDs).sorted()
        .compactMap { try? DID(didString: $0) }
      async let serviceFeeds = service.hydrateFeeds(recommended: firstPartyFeeds)
      async let serviceProfiles = individuallySelected.isEmpty ? [:] : service.hydrateProfiles(dids: individuallySelected)
      let (feeds, profiles) = await (serviceFeeds, serviceProfiles)
      guard generation == solveGeneration else { return }
      let mergedFeeds = mergeAndFallbackHydratedFeeds(
        recommended: firstPartyFeeds,
        serviceHydrated: feeds
      )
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
      let validURIs = Set(mergedFeeds.map(\.uri))
      let defaultPinnedURIs = Set(firstPartyFeeds.map { $0.uri.uriString() }).intersection(validURIs)
      applyDefaultFeedSelections(defaultPinnedURIs: defaultPinnedURIs, validURIs: validURIs)
      return
    }

    solveGeneration &+= 1
    let generation = solveGeneration
    isSolvingBundle = true
    errorBannerMessage = nil
    defer { if generation == solveGeneration { isSolvingBundle = false } }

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
      guard generation == solveGeneration else { return }
      self.solvedBundle = output
      self.hasPreparedSetup = true
      indexCommunities(output.harmoniousNeighbors)

      var combinedRecommendedFeeds: [BlueCatbirdOnboardingDefs.RecommendedFeed] = []
      var seenFeedURIs = Set<String>()
      for item in firstPartyFeeds + output.feeds {
        if seenFeedURIs.insert(item.uri.uriString()).inserted {
          combinedRecommendedFeeds.append(item)
        }
      }

      let bench = output.bench ?? []
      let followDIDObjects = (output.follows + bench).map(\.did)
      var postAttrByURI: [String: PostAttributionMetadata] = [:]
      var samplePostURIs: [ATProtocolURI] = []
      for rec in output.follows.prefix(24) {
        if let sampleURI = rec.samplePostUri {
          samplePostURIs.append(sampleURI)
          postAttrByURI[sampleURI.uriString()] = PostAttributionMetadata(
            communityId: rec.communityId,
            communityTitle: rec.communityTitle,
            authorRole: CommunityRole(rawRole: rec.role)
          )
        }
      }

      async let profilesTask = service.hydrateProfiles(dids: followDIDObjects)
      async let feedsTask = service.hydrateFeeds(recommended: combinedRecommendedFeeds)
      async let packsTask = service.hydrateStarterPacks(recommended: output.starterPacks)
      async let samplePostsTask = samplePostURIs.isEmpty
        ? [HydratedSamplePost]()
        : service.hydratePosts(uris: samplePostURIs, attributionByURI: postAttrByURI)

      let (profiles, rawFeeds, packs, samplePosts) = await (
        profilesTask, feedsTask, packsTask, samplePostsTask
      )
      guard generation == solveGeneration else { return }

      let feeds = mergeAndFallbackHydratedFeeds(
        recommended: combinedRecommendedFeeds,
        serviceHydrated: rawFeeds
      )

      var postsByDID: [String: HydratedSamplePost] = [:]
      for post in samplePosts where postsByDID[post.authorDID] == nil {
        postsByDID[post.authorDID] = post
      }

      let lineup = Self.assembleLineup(
        follows: output.follows,
        bench: bench,
        profilesByDID: profiles,
        excludedDIDs: excludedDIDs,
        communitiesById: knownCommunitiesById,
        samplePostsByDID: postsByDID
      )
      self.lineupFollows = lineup
      self.lineupProfilesByDID = profiles
      self.lineupSamplePostsByDID = postsByDID
      self.alreadyFollowedInLineupScenes = output.alreadyFollowingInScenes
        ?? output.follows.filter { profiles[$0.did.didString()]?.alreadyFollowing == true }.count
      self.hydratedFeeds = feeds
      self.hydratedStarterPacks = packs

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

      let validURIs = Set(feeds.map(\.uri))
      let defaultPinnedURIs = Set(
        firstPartyFeeds.map { $0.uri.uriString() }
          + output.feeds.prefix(2).map { $0.uri.uriString() }
      ).intersection(validURIs)
      applyDefaultFeedSelections(defaultPinnedURIs: defaultPinnedURIs, validURIs: validURIs)
    } catch {
      logger.error("Failed to solve starting lineup: \(error.localizedDescription)")
      errorBannerMessage = String(
        localized: "Couldn’t assemble your starting lineup. Try again.",
        comment: "Error banner when solving the onboarding starting lineup fails."
      )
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
    if selectedFeedURIs.contains(uri) {
      selectedFeedURIs.remove(uri)
      explicitlyDeselectedFeedURIs.insert(uri)
    } else {
      selectedFeedURIs.insert(uri)
      explicitlyDeselectedFeedURIs.remove(uri)
    }
  }

  private func applyDefaultFeedSelections(
    defaultPinnedURIs: Set<String>,
    validURIs: Set<String>
  ) {
    let clampedDefaults = defaultPinnedURIs.intersection(validURIs)
    let newlyIntroducedDefaults = clampedDefaults
      .subtracting(introducedDefaultFeedURIs)
      .subtracting(explicitlyDeselectedFeedURIs)
    introducedDefaultFeedURIs = introducedDefaultFeedURIs
      .intersection(validURIs)
      .union(clampedDefaults)
    selectedFeedURIs = selectedFeedURIs
      .intersection(validURIs)
      .subtracting(explicitlyDeselectedFeedURIs)
      .union(newlyIntroducedDefaults)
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
      let needsReplacement = profile?.isBlockedOrMuted == true || isMismatchedForCommunity(follow, profile: profile)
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
        let candidateProfile = profilesByDID[candidateDID]
        return candidateProfile?.alreadyFollowing != true
          && candidateProfile?.isBlockedOrMuted != true
          && !isMismatchedForCommunity(candidate, profile: candidateProfile)
      }
      if let replacement {
        usedDIDs.insert(replacement.did.didString())
        lineup.append(replacement)
      }
    }
    return lineup
  }

  // MARK: - Commit Action

  @discardableResult
  public func commitStartingLineup(
    advanceToCelebration: Bool = true,
    persistInterests: (@MainActor ([String]) async throws -> Void)? = nil
  ) async -> OnboardingCommitReceipt? {
    guard solvedBundle != nil || hasPreparedSetup || !hydratedFeeds.isEmpty, !isCommitting else {
      return nil
    }
    isCommitting = true
    errorBannerMessage = nil
    defer { isCommitting = false }

    // Preserve deterministic bundle rank order
    let orderedFollows = lineupFollows
      .map { $0.did.didString() }
      .filter { enabledFollowDIDs.contains($0) }
    let orderedFeeds = hydratedFeeds
      .map(\.uri)
      .filter { selectedFeedURIs.contains($0) }

    if let persistInterests {
      do {
        try await persistInterests(interestsToPersist)
      } catch {
        logger.error("Failed to save onboarding interests: \(error.localizedDescription)")
        errorBannerMessage = String(
          localized: "Couldn’t save your interests. Try finishing again.",
          comment: "Error shown when onboarding interests could not be saved."
        )
        return nil
      }
    }
    guard !Task.isCancelled else { return nil }

    do {
      let receipt = try await service.commitLineup(
        followDIDs: orderedFollows,
        originalsOnlyDIDs: originalsOnlyDIDs.intersection(Set(orderedFollows)),
        pinnedFeedURIs: orderedFeeds
      )
      self.commitReceipt = receipt
      if advanceToCelebration {
        self.currentBeat = .celebration
      }
      return receipt
    } catch {
      logger.error("Failed to commit starting lineup: \(error.localizedDescription)")
      errorBannerMessage = error.localizedDescription
      return nil
    }
  }
}
