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
      case .explorer: String(localized: "Topics & Scenes", comment: "Scene onboarding step title for unified topic and scene picker.")
      case .calibration: String(localized: "Fine-Tune Taste", comment: "Scene onboarding optional taste calibration title.")
      case .preview: String(localized: "Feed Preview", comment: "Scene onboarding timeline preview title.")
      case .lineup: String(localized: "Your Tailored Setup", comment: "Scene onboarding feeds-first and compact voices setup title.")
      case .celebration: String(localized: "Ready to Fly", comment: "Scene onboarding completion title.")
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
  public static let maxPinnedAuthors = 200
  public static let maxExcludedAuthors = 500
  public static let maxSeedFollows = 100
  /// Client-side cap on default-enabled auto-follows per scene (`<= 3`) and overall (`<= 18`).
  public static let defaultEnabledPerScene = 3
  public static let defaultMaxEnabledTotal = 18

  public let mode: ExperienceMode
  public let initialInterests: [String]
  @ObservationIgnored private let service: any CatbirdIntelligenceServicing
  @ObservationIgnored private let logger = Logger(subsystem: "blue.catbird", category: "SceneOnboardingVM")
  @ObservationIgnored private var searchDebounceTask: Task<Void, Never>?
  @ObservationIgnored private var searchGeneration: UInt64 = 0
  /// Counts lineup solves, so a slower earlier solve cannot overwrite a newer one.
  @ObservationIgnored private var solveGeneration: UInt64 = 0
  @ObservationIgnored private var orderedPinnedDIDs: [String] = []
  @ObservationIgnored private var orderedExcludedDIDs: [String] = []
  @ObservationIgnored private var explicitlyEnabledDIDs: Set<String> = []
  @ObservationIgnored private var explicitlyDisabledDIDs: Set<String> = []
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

  /// Curated Catbird Topic Lenses explicitly picked by the user (`topic-*`).
  public private(set) var selectedTopicLenses: Set<OnboardingTopicLens> = []
  /// Free-text topics added by the user (e.g. "chicken news", "interior decorators", "Netflix").
  public private(set) var customTopics: [String] = []
  /// Canonical Bluesky interest IDs selected or inferred for `PreferencesManager`.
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

  // MARK: - Step 2: Feeds-First + Compact Curated Voices Setup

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
  @ObservationIgnored private var feedSelectionOverrides: [String: Bool] = [:]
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
        let matched = OnboardingTopicLensCatalog.matchLenses(forQuery: trimmed)
        selectedTopicLenses.formUnion(matched)
      }
    }
  }

  // MARK: - Computed Properties

  public var selectedCount: Int {
    orderedSelectedCommunityIds.count
  }

  public var totalPickedItemsCount: Int {
    orderedSelectedCommunityIds.count + selectedTopicLenses.count + customTopics.count
  }

  public var boostedCount: Int {
    selectionWeights.values.filter { $0 >= 2 }.count
  }

  public var canAdvanceFromExplorer: Bool {
    !orderedSelectedCommunityIds.isEmpty
      || !selectedTopicLenses.isEmpty
      || !customTopics.isEmpty
      || !selectedBlueskyInterests.isEmpty
  }

  public var matchedSearchTopicLenses: [OnboardingTopicLens] {
    OnboardingTopicLensCatalog.matchLenses(forQuery: searchQuery)
  }

  public var trimmedSearchQuery: String {
    searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public var canAddCurrentSearchAsTopic: Bool {
    let trimmed = trimmedSearchQuery
    guard trimmed.count >= 2 else { return false }
    return !customTopics.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
  }

  /// Ordered union of explicitly picked Topic Lenses, lenses matched from custom free-text topics,
  /// and lenses matched from picked scenes.
  public var activeTopicLenses: [OnboardingTopicLens] {
    var ordered: [OnboardingTopicLens] = []
    var seen = Set<OnboardingTopicLens>()
    func append(_ lens: OnboardingTopicLens) {
      if seen.insert(lens).inserted {
        ordered.append(lens)
      }
    }

    for lens in OnboardingTopicLens.allCases where selectedTopicLenses.contains(lens) {
      append(lens)
    }
    for topic in customTopics {
      for lens in OnboardingTopicLensCatalog.matchLenses(forQuery: topic) {
        append(lens)
      }
    }
    for community in selectedCommunities {
      for lens in OnboardingTopicLensCatalog.matchLenses(forCommunity: community) {
        append(lens)
      }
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
    for lens in activeTopicLenses {
      for id in lens.blueskyInterestIDs {
        append(id)
      }
    }
    for topic in customTopics {
      let matched = OnboardingTopicLensCatalog.matchLenses(forQuery: topic)
      for id in OnboardingTopicLensCatalog.inferredBlueskyInterestIDs(forTopic: topic, matchedLenses: matched) {
        append(id)
      }
      if BlueskyInterests.normalizedID(topic) == nil {
        append(topic)
      }
    }
    for community in selectedCommunities {
      let matched = OnboardingTopicLensCatalog.matchLenses(forCommunity: community)
      for id in OnboardingTopicLensCatalog.inferredBlueskyInterestIDs(
        forTopic: "\(community.title) \(community.sceneTitle)",
        matchedLenses: matched
      ) {
        append(id)
      }
    }
    return ordered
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
    for follow in lineupFollows where enabledFollowDIDs.contains(follow.did.didString()) {
      scenes.insert(follow.communityId)
      tally.roleCounts[CommunityRole(rawRole: follow.role), default: 0] += 1
    }
    tally.sceneCount = scenes.count
    return tally
  }

  /// The hero line above the lineup, such as "9 Vetted Voices".
  public var lineupHeadline: String {
    Self.voiceCount(activeFollowCount, describedAs: "Vetted")
  }

  /// One sentence under the hero line: how many scenes the switched-on accounts come from, and how
  /// many accounts in those scenes were left out because the viewer already follows them.
  public var lineupSummaryLine: String {
    let scenes = activeLineupTally.sceneCount
    if alreadyFollowedInLineupScenes <= 0 {
      switch scenes {
      case 0:
        return String(
          localized: "Switch accounts on below to follow them.",
          comment: "Summary above onboarding lineup when no accounts are currently enabled."
        )
      case 1:
        return String(
          localized: "Picked from 1 scene.",
          comment: "Summary above onboarding lineup when accounts come from a single chosen scene."
        )
      default:
        return String(
          localized: "Picked from \(scenes) scenes, in the order you chose them.",
          comment: "Summary above onboarding lineup when accounts come from multiple chosen scenes — variable is scene count."
        )
      }
    } else {
      switch scenes {
      case 0:
        return String(
          localized: "Switch accounts on below to follow them. \(alreadyFollowedInLineupScenes) accounts you already follow there are left out.",
          comment: "Summary above onboarding lineup when no accounts are enabled and some already-followed accounts were omitted — variable is omitted account count."
        )
      case 1:
        return String(
          localized: "Picked from 1 scene. \(alreadyFollowedInLineupScenes) accounts you already follow there are left out.",
          comment: "Summary above onboarding lineup for 1 scene with already-followed accounts omitted — variable is omitted account count."
        )
      default:
        return String(
          localized: "Picked from \(scenes) scenes, in the order you chose them. \(alreadyFollowedInLineupScenes) accounts you already follow there are left out.",
          comment: "Summary above onboarding lineup for multiple scenes with already-followed accounts omitted — %1$lld is scene count, %2$lld is omitted account count."
        )
      }
    }
  }

  /// The celebration line once the lineup is committed, stating how many accounts were followed.
  public var celebrationSummaryLine: String {
    guard let receipt = commitReceipt else {
      return String(
        localized: "Tailored to the scenes you chose.",
        comment: "Default celebration subtitle in scene onboarding before commit receipt is available."
      )
    }
    switch receipt.followedCount {
    case 0:
      return String(
        localized: "Your feeds are set up for the scenes you chose.",
        comment: "Celebration subtitle when onboarding saved feeds without following new accounts."
      )
    case 1:
      return String(
        localized: "You now follow 1 new voice from the scenes you chose.",
        comment: "Celebration subtitle stating that 1 new account was followed."
      )
    default:
      return String(
        localized: "You now follow \(receipt.followedCount) new voices from the scenes you chose.",
        comment: "Celebration subtitle stating how many new accounts were followed — variable is followed count."
      )
    }
  }

  /// "1 Voice" or "N Voices", with an optional word before the noun ("12 Vetted Voices").
  public nonisolated static func voiceCount(_ count: Int, describedAs adjective: String? = nil) -> String {
    if count == 1 {
      guard let adjective else {
        return String(localized: "1 Voice", comment: "Singular count of 1 community voice in onboarding.")
      }
      if adjective == "Vetted" {
        return String(localized: "1 Vetted Voice", comment: "Singular hero headline count of 1 vetted voice.")
      }
      return String(localized: "1 \(adjective) Voice", comment: "Singular count of 1 voice with descriptor.")
    }
    guard let adjective else {
      return String(
        localized: "\(count) Voices",
        comment: "Count of community voices in onboarding — variable is account count."
      )
    }
    if adjective == "Vetted" {
      return String(
        localized: "\(count) Vetted Voices",
        comment: "Hero headline count of vetted community voices in onboarding lineup — variable is account count."
      )
    }
    return String(
      localized: "\(count) \(adjective) Voices",
      comment: "Count of community voices with descriptor — %1$lld is count, %2$@ is descriptor."
    )
  }

  private static var maxScenesBannerMessage: String {
    String(
      localized: "You can pick up to \(maxSelectedCommunities) scenes at once.",
      comment: "Validation banner when user reaches maximum selected scenes in onboarding — variable is max scene count."
    )
  }

  private static var maxPinnedBannerMessage: String {
    String(
      localized: "You can pin up to \(maxPinnedAuthors) voices.",
      comment: "Validation banner when user reaches maximum pinned authors in onboarding — variable is max pinned author count."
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
    guard activeCount > 0 else { return 0 }
    return max(1, Int((weeklySum / 7.0).rounded()))
  }

  public var filteredScenes: [BlueCatbirdIntelDefs.SceneGroup] {
    guard let cat = selectedMacroCategory.queryValue else { return scenes }
    return scenes.filter { $0.macroCategory == cat }
  }

  // MARK: - Topic, Lens & Interest Actions

  public func toggleTopicLens(_ lens: OnboardingTopicLens) {
    if selectedTopicLenses.contains(lens) {
      selectedTopicLenses.remove(lens)
    } else {
      selectedTopicLenses.insert(lens)
      selectedBlueskyInterests.formUnion(lens.blueskyInterestIDs)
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
    if !customTopics.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
      customTopics.append(trimmed)
    }
    let matchedLenses = OnboardingTopicLensCatalog.matchLenses(forQuery: trimmed)
    selectedTopicLenses.formUnion(matchedLenses)
    let inferredInterests = OnboardingTopicLensCatalog.inferredBlueskyInterestIDs(
      forTopic: trimmed,
      matchedLenses: matchedLenses
    )
    selectedBlueskyInterests.formUnion(inferredInterests)
  }

  public func addCurrentSearchAsTopic() {
    let trimmed = trimmedSearchQuery
    guard !trimmed.isEmpty else { return }
    addCustomTopic(trimmed)
  }

  public func removeCustomTopic(_ topic: String) {
    customTopics.removeAll { $0.caseInsensitiveCompare(topic) == .orderedSame }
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
    for community in candidates.prefix(limit) {
      toggleCommunity(community)
    }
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
    isShowingTasteTuneSheet = false
    errorBannerMessage = nil
    shouldFallbackToLegacySuggested = false
    searchQuery = ""
    selectedMacroCategory = .all
    selectedSceneSlug = nil
    isSearching = false
    selectedTopicLenses = []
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
    enabledFollowDIDs = []
    originalsOnlyDIDs = []
    selectedFeedURIs = []
    feedSelectionOverrides = [:]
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
    } catch {
      guard !Task.isCancelled, self.searchGeneration == generation else { return }
      logger.error("Community search failed: \(error.localizedDescription)")
    }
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

  /// Fast 2-step primary transition: jumps straight from Unified Topic + Scene Picker to
  /// Tailored Setup without forcing mandatory Taste Duels or intermediate Preview screens.
  public func advanceFromExplorerToSetup() async {
    guard canAdvanceFromExplorer else { return }
    visitedIntermediateBeat = false
    await advanceToStartingLineup()
  }

  public func openOptionalTasteTuneSheet() async {
    isShowingTasteTuneSheet = true
    if calibrationCards.isEmpty && !currentSelectionsPayload.isEmpty {
      await loadCalibrationSwipes()
    }
  }

  public func closeOptionalTasteTuneSheetAndRefresh() async {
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
    if pinnedDIDs.contains(did) {
      pinnedDIDs.remove(did)
      orderedPinnedDIDs.removeAll { $0 == did }
      if errorBannerMessage == Self.maxPinnedBannerMessage {
        errorBannerMessage = nil
      }
    } else {
      guard pinnedDIDs.count < Self.maxPinnedAuthors else {
        errorBannerMessage = Self.maxPinnedBannerMessage
        return
      }
      pinnedDIDs.insert(did)
      orderedPinnedDIDs.removeAll { $0 == did }
      orderedPinnedDIDs.append(did)
      excludedDIDs.remove(did)
      orderedExcludedDIDs.removeAll { $0 == did }
      explicitlyDisabledDIDs.remove(did)
    }
  }

  public func isAuthorPinned(_ did: String) -> Bool {
    pinnedDIDs.contains(did)
  }

  public func advanceToStartingLineup() async {
    currentBeat = .lineup
    await solveStartingLineup()
  }

  public func goBackOneBeat() {
    switch currentBeat {
    case .explorer:
      break
    case .calibration:
      currentBeat = .explorer
    case .preview:
      currentBeat = .calibration
    case .lineup:
      currentBeat = visitedIntermediateBeat ? .preview : .explorer
    case .celebration:
      break
    }
  }

  // MARK: - Feeds-First + Compact Voices Solve & Controls

  private func buildFirstPartyRecommendedFeeds() -> [BlueCatbirdOnboardingDefs.RecommendedFeed] {
    var feeds: [BlueCatbirdOnboardingDefs.RecommendedFeed] = []
    if let discoverURI = try? ATProtocolURI(uriString: OnboardingTopicLensCatalog.discoverFeedURI) {
      feeds.append(
        BlueCatbirdOnboardingDefs.RecommendedFeed(
          uri: discoverURI,
          communityId: 0,
          communityTitle: String(localized: "Catbird Discovery", comment: "Attribution label for Catbird Discover feed.")
        )
      )
    }
    for lens in activeTopicLenses {
      if let uri = try? ATProtocolURI(uriString: lens.feedURI) {
        feeds.append(
          BlueCatbirdOnboardingDefs.RecommendedFeed(
            uri: uri,
            communityId: 0,
            communityTitle: lens.communityTitle
          )
        )
      }
    }
    return feeds
  }

  private func orderedHydratedFeeds(
    recommended: [BlueCatbirdOnboardingDefs.RecommendedFeed],
    serviceHydrated: [HydratedFeedOption]
  ) -> [HydratedFeedOption] {
    let byURI = Dictionary(serviceHydrated.map { ($0.uri, $0) }, uniquingKeysWith: { first, _ in first })
    var seen = Set<String>()
    return recommended.compactMap { recommendation in
      let uri = recommendation.uri.uriString()
      guard seen.insert(uri).inserted else { return nil }
      return byURI[uri]
    }
  }

  /// Computes default-enabled voices capped to `<= 3` per scene and `<= 18` total, while honoring
  /// pinned authors and explicit user per-account toggles.
  static func computeDefaultEnabledFollows(
    lineup: [BlueCatbirdOnboardingDefs.RecommendedFollow],
    pinnedDIDs: Set<String>,
    explicitlyEnabledDIDs: Set<String> = [],
    explicitlyDisabledDIDs: Set<String> = [],
    perSceneCap: Int = defaultEnabledPerScene,
    totalCap: Int = defaultMaxEnabledTotal
  ) -> Set<String> {
    var enabled = Set<String>()
    var perSceneCounts: [Int: Int] = [:]

    // First pass: always include pinned and explicitly enabled authors present in the lineup.
    for rec in lineup {
      let did = rec.did.didString()
      guard !explicitlyDisabledDIDs.contains(did) else { continue }
      if pinnedDIDs.contains(did) || explicitlyEnabledDIDs.contains(did) {
        enabled.insert(did)
        perSceneCounts[rec.communityId, default: 0] += 1
      }
    }

    // Second pass: fill up to `perSceneCap` per scene and `totalCap` overall.
    for rec in lineup {
      let did = rec.did.didString()
      guard !enabled.contains(did), !explicitlyDisabledDIDs.contains(did) else { continue }
      guard enabled.count < totalCap else { break }
      let sceneCount = perSceneCounts[rec.communityId, default: 0]
      guard sceneCount < perSceneCap else { continue }
      enabled.insert(did)
      perSceneCounts[rec.communityId] = sceneCount + 1
    }

    return enabled
  }

  public func solveStartingLineup() async {
    let selections = currentSelectionsPayload
    let firstPartyFeeds = buildFirstPartyRecommendedFeeds()

    // Topic-only / Feeds-First path (0 scenes picked, >= 1 topic lens or interest selected):
    // Hydrate Discover + matched Topic Lenses immediately without requiring bulk follows.
    if selections.isEmpty {
      solveGeneration &+= 1
      let generation = solveGeneration
      isSolvingBundle = true
      errorBannerMessage = nil
      defer { if generation == solveGeneration { isSolvingBundle = false } }

      let serviceFeeds = await service.hydrateFeeds(recommended: firstPartyFeeds)
      guard generation == solveGeneration else { return }
      let mergedFeeds = orderedHydratedFeeds(
        recommended: firstPartyFeeds,
        serviceHydrated: serviceFeeds
      )
      self.solvedBundle = nil
      self.hasPreparedSetup = true
      self.lineupFollows = []
      self.lineupProfilesByDID = [:]
      self.lineupSamplePostsByDID = [:]
      self.alreadyFollowedInLineupScenes = 0
      self.hydratedFeeds = mergedFeeds
      self.hydratedStarterPacks = []
      self.enabledFollowDIDs = []
      self.originalsOnlyDIDs = []
      applyFeedSelections(feeds: mergedFeeds, defaults: Set(mergedFeeds.map(\.uri)))
      return
    }

    solveGeneration &+= 1
    let generation = solveGeneration
    isSolvingBundle = true
    errorBannerMessage = nil
    defer { if generation == solveGeneration { isSolvingBundle = false } }

    let pinnedSource = orderedPinnedDIDs.isEmpty ? pinnedDIDs.sorted() : orderedPinnedDIDs
    let excludedSource = orderedExcludedDIDs.isEmpty ? excludedDIDs.sorted() : orderedExcludedDIDs
    let pinned = pinnedSource.prefix(Self.maxPinnedAuthors).compactMap { try? DID(didString: $0) }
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

      let feeds = orderedHydratedFeeds(
        recommended: combinedRecommendedFeeds,
        serviceHydrated: rawFeeds
      )

      let lineup = Self.assembleLineup(
        follows: output.follows,
        bench: bench,
        profilesByDID: profiles,
        excludedDIDs: excludedDIDs
      )
      self.lineupFollows = lineup
      self.lineupProfilesByDID = profiles
      var postsByDID: [String: HydratedSamplePost] = [:]
      for post in samplePosts where postsByDID[post.authorDID] == nil {
        postsByDID[post.authorDID] = post
      }
      self.lineupSamplePostsByDID = postsByDID
      self.alreadyFollowedInLineupScenes = output.alreadyFollowingInScenes
        ?? output.follows.filter { profiles[$0.did.didString()]?.alreadyFollowing == true }.count
      self.hydratedFeeds = feeds
      self.hydratedStarterPacks = packs

      var nextOriginalsOnly = Set<String>()
      for rec in lineup {
        let didStr = rec.did.didString()
        if rec.hideReposts || rec.deliveryMode == "originals_only" {
          nextOriginalsOnly.insert(didStr)
        }
      }
      self.originalsOnlyDIDs = nextOriginalsOnly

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

      let defaultPinnedURIs = Set(
        firstPartyFeeds.map { $0.uri.uriString() }
          + output.feeds.prefix(2).map { $0.uri.uriString() }
      ).intersection(Set(feeds.map(\.uri)))
      applyFeedSelections(feeds: feeds, defaults: defaultPinnedURIs)
    } catch {
      guard generation == solveGeneration else { return }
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
      enabledFollowDIDs = []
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

  public func toggleFollowAccount(_ did: String) {
    if enabledFollowDIDs.contains(did) {
      enabledFollowDIDs.remove(did)
      explicitlyEnabledDIDs.remove(did)
      explicitlyDisabledDIDs.insert(did)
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
    } else {
      originalsOnlyDIDs.insert(did)
    }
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

  private func applyFeedSelections(feeds: [HydratedFeedOption], defaults: Set<String>) {
    selectedFeedURIs = Set(feeds.map(\.uri).filter { uri in
      feedSelectionOverrides[uri] ?? defaults.contains(uri)
    })
  }

  public func togglePinnedFeed(_ uri: String) {
    let wasSelected = selectedFeedURIs.contains(uri)
    feedSelectionOverrides[uri] = !wasSelected
    if wasSelected {
      selectedFeedURIs.remove(uri)
    } else {
      selectedFeedURIs.insert(uri)
    }
  }

  /// Builds the lineup from a solve: drops accounts the viewer already follows, and replaces a
  /// blocked or muted pick with the first unused bench account from the same scene, or drops it
  /// when that scene has no usable bench account left.
  static func assembleLineup(
    follows: [BlueCatbirdOnboardingDefs.RecommendedFollow],
    bench: [BlueCatbirdOnboardingDefs.RecommendedFollow],
    profilesByDID: [String: HydratedRecommendedProfile],
    excludedDIDs: Set<String>
  ) -> [BlueCatbirdOnboardingDefs.RecommendedFollow] {
    var usedDIDs = Set(follows.map { $0.did.didString() })
    var seenDIDs = Set<String>()
    var lineup: [BlueCatbirdOnboardingDefs.RecommendedFollow] = []
    lineup.reserveCapacity(follows.count)

    for follow in follows {
      let did = follow.did.didString()
      guard seenDIDs.insert(did).inserted else { continue }
      let profile = profilesByDID[did]
      if profile?.alreadyFollowing == true { continue }
      guard profile?.isBlockedOrMuted == true else {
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
        return candidateProfile?.alreadyFollowing != true && candidateProfile?.isBlockedOrMuted != true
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
  public func commitStartingLineup(advanceToCelebration: Bool = true) async -> OnboardingCommitReceipt? {
    guard (solvedBundle != nil || hasPreparedSetup || !hydratedFeeds.isEmpty), !isCommitting else {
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
