//
//  RefinedSearchViewModel.swift
//  Catbird
//
//  Created on 3/9/25.
//  Updated for WS-A Search Parity (G01–G06).
//

import CatbirdShared
import OSLog
import Observation
import Petrel
import SwiftUI

/// Enum representing the search state
public enum SearchState: Sendable {
  case idle       // Discovery view (initial state)
  case searching  // Typeahead view (search in progress)
  case results    // Results view (search completed)
  case loading    // Loading view (intermediate state)
}

/// Response classification for search HTTP responses.
public enum SearchHTTPResponseClassification: Equatable, Sendable {
  case success
  case invalidResponse(statusCode: Int)

  public static func classify<T>(statusCode: Int, payload: T?) -> SearchHTTPResponseClassification {
    if (200...299).contains(statusCode) && payload != nil {
      return .success
    }
    return .invalidResponse(statusCode: statusCode)
  }
}
/// ViewModel for the refined search experience
@MainActor
@Observable final class RefinedSearchViewModel: StateInvalidationSubscriber {
  // MARK: - Search State
  public var searchState: SearchState = .idle
  public var searchQuery: String = ""
  public var isCommittedSearch: Bool = false
  public var isLoadingMoreResults: Bool = false
  /// True while the first page of a committed search is loading for the active scope.
  public private(set) var isSearchInFlight: Bool = false

  // MARK: - Filtering & Scope (G01 & G02)
  public var selectedContentType: ContentType = .top
  /// Single source of truth for applied post-search filters.
  public var filterState = SearchFilterState()

  // MARK: - Results (G01)
  public var postResults: [AppBskyFeedDefs.PostView] = []
  /// Resolved parent authors for reply posts in `postResults`, keyed by parent author DID.
  public var replyParentAuthors: [String: AppBskyActorDefs.ProfileViewBasic] = [:]
  public var profileResults: [AppBskyActorDefs.ProfileView] = []
  public var feedResults: [AppBskyFeedDefs.GeneratorView] = []
  public var starterPackResults: [AppBskyGraphDefs.StarterPackViewBasic] = []

  // MARK: - Error State
  public var searchError: Error?
  public var loadMoreError: Error?
  // MARK: - Discovery Content (G03, G04, G05, G06)
  public var recentSearchEntries: [RecentSearchEntry] = [] {
    didSet { rebuildNormalizedHistoryTerms() }
  }
  var recentProfileSearches: [RecentProfileSearch] = []
  public var trendingTopics: [AppBskyUnspeccedDefs.TrendView] = [] {
    didSet { rebuildNormalizedTrendingTerms() }
  }
  public var clusterTrends: [ClusterTrendItem] = []
  public private(set) var isClusterTrendsLoading: Bool = false
  public private(set) var hasLoadedClusterTrends: Bool = false
  public private(set) var isClusterTrendsAvailable: Bool = false
  private var ephemeralTrendSource: TrendingTopicsSource?
  private var ephemeralTrendSourceAccountDID: String?
  public var selectedTrendSource: TrendingTopicsSource {
    get {
      if appState.appSettings.canEditPersistedSettings || isSwitchSuspended {
        return appState.appSettings.resolvedTrendingTopicsSource
      }
      if ephemeralTrendSourceAccountDID == appState.userDID, let ephemeralTrendSource {
        return ephemeralTrendSource
      }
      return appState.appSettings.resolvedTrendingTopicsSource
    }
    set {
      guard !isSwitchSuspended else { return }
      if appState.appSettings.canEditPersistedSettings {
        resetEphemeralTrendSourceIfNeeded()
        guard appState.appSettings.resolvedTrendingTopicsSource != newValue else { return }
        appState.appSettings.resolvedTrendingTopicsSource = newValue
      } else {
        let sameSelection =
          ephemeralTrendSourceAccountDID == appState.userDID && ephemeralTrendSource == newValue
        guard !sameSelection else { return }
        ephemeralTrendSource = newValue
        ephemeralTrendSourceAccountDID = appState.userDID
      }
      if isSubscribed {
        let scale = lastKnownDisplayScale ?? 1.0
        if effectiveTrendingSource == .communities, !clusterTrends.isEmpty {
          appState.prefetchTopicPreviews(clusterTrends: clusterTrends, displayScale: scale, owner: .search)
        } else if effectiveTrendingSource == .global, !trendingTopics.isEmpty {
          appState.prefetchTopicPreviews(trends: trendingTopics, displayScale: scale, owner: .search)
        }
      }
    }
  }

  public var effectiveTrendingSource: TrendingTopicsSource {
    ClusterTrendFilter.effectiveSource(
      requested: selectedTrendSource,
      clusterTrends: clusterTrends,
      isClusterTrendsAvailable: isClusterTrendsAvailable
    )
  }
  public var suggestedProfiles: [AppBskyActorDefs.ProfileView] = []
  public var selectedSuggestedCategory: String? = nil
  public var isSuggestedProfilesLoading: Bool = false
  public var userInterests: [String] = []
  public var showExploreInterestsCard: Bool = false
  public var trendingVideos: [AppBskyFeedDefs.FeedViewPost] = []
  public var isTrendingVideosLoading: Bool = false

  // MARK: - Detected Languages (G08)
  public var detectedQueryLanguages: [String] = []

  // MARK: - Typeahead Results
  public var typeaheadProfiles: [AppBskyActorDefs.ProfileViewBasic] = []
  public var typeaheadSuggestions: [String] = []

  // MARK: - Pagination Cursors
  public var postCursor: String?
  public var profileCursor: String?
  public var feedCursor: String?
  public var starterPackCursor: String?
  private var usesLegacyPackSearch = false

  // MARK: - Saved Searches
  public var savedSearches: [SavedSearch] = []

  // MARK: - Dependencies
  private let appState: AppState
  private let searchHistoryManager = SearchHistoryManager()
  private let logger = Logger(subsystem: "blue.catbird", category: "RefinedSearchViewModel")
  private let contentFilterService = ContentFilterService()

  // MARK: - Debouncing & Concurrency
  private var searchTask: Task<Void, Never>?
  private var searchExecutionTask: Task<Void, Never>?
  private var requestGeneration = SearchRequestGeneration()
  private var activeSearchRequest: SearchRequestSnapshot?
  private var suggestedUsersGeneration: UInt64 = 0
  private let searchDebounceTime: TimeInterval = 0.15
  private var lastFetchedTypeaheadTerm: String?
  @ObservationIgnored private var normalizedHistoryTerms: [(term: String, lowercased: String)] = []
  @ObservationIgnored private var normalizedTrendingTerms: [(term: String, lowercased: String)] = []
  private var appliedTrendsVersion: UInt64?
  private var appliedTrendsFetchedAt: Date?
  private var appliedClusterTrendsVersion: UInt64?
  private var appliedClusterTrendsFetchedAt: Date?
  private var appliedVideosVersion: UInt64?
  private var appliedVideosFetchedAt: Date?
  private var lastKnownDisplayScale: CGFloat?
  private var appliedHardInvalidationVersion: UInt64
  @ObservationIgnored private var trendingCacheObserverID: UUID?
  @ObservationIgnored private var appSettingsObserver: NSObjectProtocol?
  private var hasLoadedLocalPreferencesAndStoredSearches = false
  private var isSubscribed = false
  /// Set when filters were restored from a recent or saved search, so typing a new query starts
  /// from clean filters instead of silently inheriting them.
  private var filtersCameFromEntry = false
  // MARK: - Computed Properties

  /// Whether there are any search results for the active scope
  public var hasNoResults: Bool {
    switch selectedContentType {
    case .top, .latest:
      return postResults.isEmpty
    case .people:
      return profileResults.isEmpty
    case .feeds:
      return feedResults.isEmpty
    case .starterPacks:
      return starterPackResults.isEmpty
    }
  }

  /// All typeahead results count combined
  public var typeaheadResultsCount: Int {
    typeaheadProfiles.count + typeaheadSuggestions.count
  }

  // MARK: - Initialization

  init(appState: AppState) {
    self.appState = appState
    self.appliedHardInvalidationVersion = appState.trendingTopicMediaStore.lists.hardInvalidationVersion
    syncCachedTrendingContent(displayScale: nil)
    trendingCacheObserverID = appState.trendingTopicMediaStore.lists.addObserver(owner: self) { [weak self] accountDID in
      self?.handleSharedTrendingCacheUpdate(for: accountDID)
    }
    appSettingsObserver = NotificationCenter.default.addObserver(
      forName: NSNotification.Name("AppSettingsChanged"),
      object: appState.appSettings,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.resetEphemeralTrendSourceIfNeeded()
      }
    }
    rebuildNormalizedTrendingTerms()
  }

  isolated deinit {
    if let trendingCacheObserverID {
      appState.trendingTopicMediaStore.lists.removeObserver(trendingCacheObserverID)
    }
    if let appSettingsObserver {
      NotificationCenter.default.removeObserver(appSettingsObserver)
    }
  }

  private var isSwitchSuspended: Bool {
    appState.isAccountSwitchSuspended || appState.appSettings.isLocalChangesSuspended
  }
  private func resetEphemeralTrendSourceIfNeeded() {
    let shouldReset = appState.appSettings.canEditPersistedSettings || isSwitchSuspended
    let isDifferentAccount = ephemeralTrendSourceAccountDID != appState.userDID
    guard shouldReset || isDifferentAccount else { return }
    if ephemeralTrendSource != nil { ephemeralTrendSource = nil }
    if ephemeralTrendSourceAccountDID != nil { ephemeralTrendSourceAccountDID = nil }
  }

  private func handleSharedTrendingCacheUpdate(for accountDID: String) {
    guard !appState.isAccountSwitchSuspended, accountDID == appState.userDID else { return }
    clearIfHardInvalidated()
    if !isTrendingTopicsLoading,
       let cached = appState.trendingTopicMediaStore.cachedTrends(for: accountDID) {
      adoptCachedTrendsIfNewer(cached, displayScale: lastKnownDisplayScale)
    }
    if !isClusterTrendsLoading,
       let cachedCluster = appState.trendingTopicMediaStore.cachedClusterTrends(for: accountDID) {
      adoptCachedClusterTrendsIfNewer(cachedCluster, displayScale: lastKnownDisplayScale)
    }
    if !isTrendingVideosLoading,
       appState.appSettings.showTrendingVideos,
       let cachedVideos = appState.trendingTopicMediaStore.cachedVideos(for: accountDID) {
      adoptCachedVideosIfNewer(cachedVideos)
    }
  }

  @discardableResult
  private func clearIfHardInvalidated() -> Bool {
    let currentHard = appState.trendingTopicMediaStore.lists.hardInvalidationVersion
    guard appliedHardInvalidationVersion != currentHard else { return false }
    appliedHardInvalidationVersion = currentHard
    needsTrendingReload = true
    let hadContent = !trendingTopics.isEmpty || !trendingVideos.isEmpty || !clusterTrends.isEmpty
    trendingTopics = []
    clusterTrends = []
    isClusterTrendsAvailable = false
    hasLoadedClusterTrends = false
    trendingVideos = []
    appliedTrendsVersion = nil
    appliedTrendsFetchedAt = nil
    appliedClusterTrendsVersion = nil
    appliedClusterTrendsFetchedAt = nil
    appliedVideosVersion = nil
    appliedVideosFetchedAt = nil
    return hadContent
  }

  @discardableResult
  private func adoptCachedTrendsIfNewer(
    _ cached: TrendingTopicListCache.CachedTrends,
    displayScale: CGFloat?
  ) -> Bool {
    if !cached.isFresh,
       let appliedFetchedAt = appliedTrendsFetchedAt,
       cached.fetchedAt < appliedFetchedAt {
      return false
    }
    let needsAdoption = appliedTrendsVersion != cached.version
      || (appliedTrendsFetchedAt.map { cached.fetchedAt > $0 } ?? false)
    guard needsAdoption else { return false }
    if trendingTopics != cached.trends {
      trendingTopics = cached.trends
    }
    hasLoadedTrendingTopics = true
    appliedTrendsVersion = cached.version
    appliedTrendsFetchedAt = cached.fetchedAt
    appState.prefetchTrendingFeedGenerators(for: cached.trends)
    if isSubscribed, let displayScale {
      appState.prefetchTopicPreviews(trends: cached.trends, displayScale: displayScale, owner: .search)
    }
    return true
  }

  @discardableResult
  private func adoptCachedClusterTrendsIfNewer(
    _ cached: TrendingTopicListCache.CachedClusterTrends,
    displayScale: CGFloat?
  ) -> Bool {
    if !cached.isFresh,
       let appliedFetchedAt = appliedClusterTrendsFetchedAt,
       cached.fetchedAt < appliedFetchedAt {
      return false
    }
    let needsAdoption = appliedClusterTrendsVersion != cached.version
      || (appliedClusterTrendsFetchedAt.map { cached.fetchedAt > $0 } ?? false)
    guard needsAdoption else { return false }
    let mutedWords = (try? appState.preferencesManager.getLocalPreferences())?.mutedWords ?? []
    let prepared = ClusterTrendFilter.prepare(cached.trends, mutedWords: mutedWords)
    if clusterTrends != prepared {
      clusterTrends = prepared
    }
    isClusterTrendsAvailable = !prepared.isEmpty
    hasLoadedClusterTrends = true
    appliedClusterTrendsVersion = cached.version
    appliedClusterTrendsFetchedAt = cached.fetchedAt
    appState.trendingTopicMediaStore.registerClusterTrends(prepared)
    if isSubscribed, let displayScale, effectiveTrendingSource == .communities, !prepared.isEmpty {
      appState.prefetchTopicPreviews(clusterTrends: prepared, displayScale: displayScale, owner: .search)
    }
    return true
  }

  @discardableResult
  private func adoptCachedVideosIfNewer(_ cached: TrendingTopicListCache.CachedVideos) -> Bool {
    guard appState.appSettings.showTrendingVideos else { return false }
    if !cached.isFresh,
       let appliedFetchedAt = appliedVideosFetchedAt,
       cached.fetchedAt < appliedFetchedAt {
      return false
    }
    let needsAdoption = (appliedVideosVersion != cached.version)
      || (appliedVideosFetchedAt.map { cached.fetchedAt > $0 } ?? false)
    guard needsAdoption else { return false }
    let listed = TrendingVideoModeration.listed(cached.videos, policy: appState.moderationPolicy)
    if trendingVideos != listed {
      trendingVideos = listed
    }
    appliedVideosVersion = cached.version
    appliedVideosFetchedAt = cached.fetchedAt
    return true
  }

  /// Syncs any newer trends or videos already sitting in the shared cache without hitting the network.
  /// Returns true when a graph or labeler invalidation cleared previously visible content.
  @discardableResult
  public func syncCachedTrendingContent(displayScale: CGFloat? = nil) -> Bool {
    guard !appState.isAccountSwitchSuspended else { return false }
    resetEphemeralTrendSourceIfNeeded()
    let viewerDID = appState.userDID
    guard !viewerDID.isEmpty else { return false }
    let clearedForHardInvalidation = clearIfHardInvalidated()
    if let cached = appState.trendingTopicMediaStore.cachedTrends(for: viewerDID) {
      adoptCachedTrendsIfNewer(cached, displayScale: displayScale)
    }
    if let cachedCluster = appState.trendingTopicMediaStore.cachedClusterTrends(for: viewerDID) {
      adoptCachedClusterTrendsIfNewer(cachedCluster, displayScale: displayScale)
    }
    if appState.appSettings.showTrendingVideos {
      if let cachedVideos = appState.trendingTopicMediaStore.cachedVideos(for: viewerDID) {
        adoptCachedVideosIfNewer(cachedVideos)
      }
    } else if !trendingVideos.isEmpty {
      trendingVideos = []
      appliedVideosVersion = nil
      appliedVideosFetchedAt = nil
    }
    return clearedForHardInvalidation
  }

  private func rebuildNormalizedHistoryTerms() {
    normalizedHistoryTerms = recentSearchEntries.map { ($0.query, $0.query.lowercased()) }
  }

  private func rebuildNormalizedTrendingTerms() {
    normalizedTrendingTerms = trendingTopics.compactMap { trend in
      let topic = trend.topic
      return topic.isEmpty ? nil : (topic, topic.lowercased())
    }
  }

  public func matchingRecentSearches(for trimmedQuery: String, limit: Int = 3) -> [RecentSearchEntry] {
    guard !trimmedQuery.isEmpty, limit > 0 else { return [] }
    var matches: [RecentSearchEntry] = []
    matches.reserveCapacity(min(limit, recentSearchEntries.count))
    for entry in recentSearchEntries where entry.query.localizedCaseInsensitiveContains(trimmedQuery)
      && entry.query.compare(trimmedQuery, options: .caseInsensitive) != .orderedSame {
      matches.append(entry)
      if matches.count == limit { break }
    }
    return matches
  }

  private func computeTypeaheadSuggestions(for query: String) -> [String] {
    let lowerQuery = query.lowercased()
    guard !lowerQuery.isEmpty else { return [] }
    var suggestions: [String] = []
    suggestions.reserveCapacity(5)
    for item in normalizedHistoryTerms {
      if item.lowercased != lowerQuery && item.lowercased.contains(lowerQuery) {
        suggestions.append(item.term)
        if suggestions.count == 3 { break }
      }
    }
    var trendingAdded = 0
    for item in normalizedTrendingTerms {
      if item.lowercased.contains(lowerQuery) && !suggestions.contains(item.term) {
        suggestions.append(item.term)
        trendingAdded += 1
        if trendingAdded == 2 || suggestions.count == 5 { break }
      }
    }
    return suggestions
  }

  @discardableResult
  public func ensureLocalPreferencesAndStoredSearchesLoaded() -> Bool {
    guard !hasLoadedLocalPreferencesAndStoredSearches else { return false }
    hasLoadedLocalPreferencesAndStoredSearches = true
    if let prefs = try? appState.preferencesManager.getLocalPreferences() {
      self.userInterests = prefs.interests
      let nuxCompleted = prefs.nuxStates.first(where: { $0.id == "ExploreInterestsCard" })?.completed ?? false
      self.showExploreInterestsCard = !nuxCompleted
    }
    loadRecentSearches()
    loadRecentProfileSearches()
    loadSavedSearches()
    return true
  }

  public func subscribeToEvents(displayScale: CGFloat) {
    lastKnownDisplayScale = displayScale
    guard !isSubscribed else { return }
    appState.stateInvalidationBus.subscribe(self)
    isSubscribed = true
    syncCachedTrendingContent(displayScale: nil)
    appState.prefetchTrendingFeedGenerators(for: trendingTopics)
    if effectiveTrendingSource == .communities, !clusterTrends.isEmpty {
      appState.prefetchTopicPreviews(clusterTrends: clusterTrends, displayScale: displayScale, owner: .search)
    } else {
      appState.prefetchTopicPreviews(trends: trendingTopics, displayScale: displayScale, owner: .search)
    }
    logger.debug("RefinedSearchViewModel subscribed to state invalidation bus")
  }

  public func unsubscribeFromEvents() {
    appState.cancelTopicPreviewPrefetch(owner: .search)
    guard isSubscribed else { return }
    appState.stateInvalidationBus.unsubscribe(self)
    isSubscribed = false
    logger.debug("RefinedSearchViewModel unsubscribed from state invalidation bus")
  }

  public private(set) var isTrendingTopicsLoading = false
  /// False until the first trending-topics request finishes, so the section can show a loading
  /// state on cold open instead of "No trending topics".
  public private(set) var hasLoadedTrendingTopics = false

  // MARK: - Discovery Lifecycle (G03, G04, G06)

  /// `onAppear` re-fires when popping back from a pushed detail view; load discovery once and
  /// leave re-fetching to explicit pull-to-refresh (`refreshDiscoveryContent`). The view model is
  /// rebuilt per account via `.id(userDID)`, so account switches still load fresh content.
  private var hasLoadedDiscoveryContent = false
  private var needsTrendingReload = false

  public func initialize(client: ATProtoClient, displayScale: CGFloat) {
    lastKnownDisplayScale = displayScale
    ensureLocalPreferencesAndStoredSearchesLoaded()
    syncCachedTrendingContent(displayScale: displayScale)
    let viewerDID = appState.userDID
    guard !hasLoadedDiscoveryContent else {
      if needsTrendingReload, !appState.isAccountSwitchSuspended, !viewerDID.isEmpty {
        needsTrendingReload = false
        Task {
          async let trendsTask: Void = fetchTrendingTopics(client: client, displayScale: displayScale)
          async let clusterTrendsTask: Void = fetchClusterTrends(client: client, displayScale: displayScale, force: true)
          async let videosTask: Void = fetchTrendingVideos(client: client)
          _ = await (trendsTask, clusterTrendsTask, videosTask)
        }
      }
      return
    }
    hasLoadedDiscoveryContent = true
    needsTrendingReload = false
    Task {
      let signpost = PerformanceSignposts.beginInterval("SearchOpen")
      defer { PerformanceSignposts.endInterval("SearchOpen", signpost) }
      let hasFreshTrends = appState.trendingTopicMediaStore.cachedTrends(for: viewerDID)?.isFresh == true
      let hasFreshClusterTrends = appState.trendingTopicMediaStore.cachedClusterTrends(for: viewerDID)?.isFresh == true
      async let trendsTask: Void = fetchTrendingTopics(client: client, displayScale: displayScale, force: !hasFreshTrends)
      async let clusterTrendsTask: Void = fetchClusterTrends(client: client, displayScale: displayScale, force: !hasFreshClusterTrends)
      async let suggestedTask: Void = fetchSuggestedUsers(category: selectedSuggestedCategory, client: client)
      async let videosTask: Void = fetchTrendingVideos(client: client)
      async let interestsTask: Void = loadUserInterests()

      _ = await (trendsTask, clusterTrendsTask, suggestedTask, videosTask, interestsTask)
    }
  }

  public func refreshDiscoveryContent(client: ATProtoClient, displayScale: CGFloat) async {
    lastKnownDisplayScale = displayScale
    let signpost = PerformanceSignposts.beginInterval("SearchRefresh")
    defer {
      PerformanceSignposts.endInterval("SearchRefresh", signpost)
    }
    hasLoadedDiscoveryContent = true
    needsTrendingReload = false
    async let trendsTask: Void = fetchTrendingTopics(client: client, displayScale: displayScale, force: true)
    async let clusterTrendsTask: Void = fetchClusterTrends(client: client, displayScale: displayScale, force: true)
    async let suggestedTask: Void = fetchSuggestedUsers(category: selectedSuggestedCategory, client: client)
    async let videosTask: Void = fetchTrendingVideos(client: client, force: true)
    async let interestsTask: Void = loadUserInterests()

    _ = await (trendsTask, clusterTrendsTask, suggestedTask, videosTask, interestsTask)
  }
  public func loadUserInterests() async {
    if let prefs = try? await appState.preferencesManager.getPreferences() {
      userInterests = prefs.interests
      let nuxCompleted = prefs.nuxStates.first(where: { $0.id == "ExploreInterestsCard" })?.completed ?? false
      showExploreInterestsCard = !nuxCompleted
    }
  }

  public func dismissExploreInterestsCard() async {
    do {
      try await appState.preferencesManager.setNuxCompleted("ExploreInterestsCard", completed: true)
      showExploreInterestsCard = false
    } catch {
      logger.error("Error setting ExploreInterestsCard NUX completed: \(error.localizedDescription)")
    }
  }

  public func updateInterests(_ newInterests: [String]) async {
    do {
      try await appState.preferencesManager.updateInterests(newInterests)
      userInterests = newInterests
    } catch {
      logger.error("Error updating user interests: \(error.localizedDescription)")
    }
  }

  public func fetchTrendingTopics(client: ATProtoClient, displayScale: CGFloat, force: Bool = false) async {
    guard !isTrendingTopicsLoading else { return }
    let viewerDID = appState.userDID
    if !appState.isAccountSwitchSuspended {
      clearIfHardInvalidated()
    }
    let startHardInvalidation = appState.trendingTopicMediaStore.lists.hardInvalidationVersion
    if !force, !appState.isAccountSwitchSuspended,
       let cached = appState.trendingTopicMediaStore.cachedTrends(for: viewerDID) {
      adoptCachedTrendsIfNewer(cached, displayScale: displayScale)
      if cached.isFresh {
        appState.prefetchTrendingFeedGenerators(for: trendingTopics)
        if isSubscribed {
          appState.prefetchTopicPreviews(trends: trendingTopics, displayScale: displayScale, owner: .search)
        }
        return
      }
    }
    isTrendingTopicsLoading = true
    defer {
      isTrendingTopicsLoading = false
      hasLoadedTrendingTopics = true
    }
    let started = ContinuousClock.now
    defer {
      let elapsed = started.duration(to: .now)
      logger.debug("Trending topics request completed in \(String(describing: elapsed), privacy: .public)")
    }
    do {
      let trends = try await appState.trendingTopicMediaStore.fetchOrCoalesceTrends(for: viewerDID, force: force) { [appState] in
        let input = AppBskyUnspeccedGetTrends.Parameters(limit: 10)
        let (_, response) = try await BlueskyTopicsHeader.perform(client: client) {
          try await client.app.bsky.unspecced.getTrends(input: input)
        }
        guard !Task.isCancelled, !appState.isAccountSwitchSuspended, appState.userDID == viewerDID else {
          throw CancellationError()
        }
        return response?.trends ?? []
      }
      guard !Task.isCancelled, !appState.isAccountSwitchSuspended, appState.userDID == viewerDID,
            appState.trendingTopicMediaStore.lists.hardInvalidationVersion == startHardInvalidation else {
        clearIfHardInvalidated()
        return
      }
      trendingTopics = trends
      if let cached = appState.trendingTopicMediaStore.cachedTrends(for: viewerDID), cached.trends == trends {
        appliedTrendsVersion = cached.version
        appliedTrendsFetchedAt = cached.fetchedAt
      } else {
        appliedTrendsVersion = nil
        appliedTrendsFetchedAt = nil
      }
      appState.prefetchTrendingFeedGenerators(for: trends)
      if isSubscribed {
        appState.prefetchTopicPreviews(trends: trends, displayScale: displayScale, owner: .search)
      }
    } catch {
      logger.error("Error fetching trending topics: \(error.localizedDescription)")
    }
  }

  public func fetchClusterTrends(
    client: ATProtoClient,
    service: (any CatbirdIntelligenceServicing)? = nil,
    displayScale: CGFloat? = nil,
    force: Bool = false
  ) async {
    if let displayScale {
      lastKnownDisplayScale = displayScale
    }
    guard !isClusterTrendsLoading else { return }
    let viewerDID = appState.userDID
    guard !viewerDID.isEmpty, !appState.isAccountSwitchSuspended else {
      clusterTrends = []
      isClusterTrendsAvailable = false
      hasLoadedClusterTrends = true
      return
    }

    clearIfHardInvalidated()
    let startHardInvalidation = appState.trendingTopicMediaStore.lists.hardInvalidationVersion
    let resolvedScale = displayScale ?? lastKnownDisplayScale
    if !force, service == nil, adoptFreshCachedClusterTrends(viewerDID: viewerDID, displayScale: resolvedScale) {
      return
    }

    isClusterTrendsLoading = true
    defer {
      isClusterTrendsLoading = false
      hasLoadedClusterTrends = true
    }

    do {
      let rawTrends = try await appState.trendingTopicMediaStore.fetchOrCoalesceClusterTrends(
        for: viewerDID,
        force: force || service != nil
      ) { [appState] in
        let intelService = service ?? LiveCatbirdIntelligenceService(appState: appState, client: client)
        let response = try await intelService.getLocalizedClusterTrends()
        guard !Task.isCancelled, !appState.isAccountSwitchSuspended, appState.userDID == viewerDID else {
          throw CancellationError()
        }
        return response.trends
      }
      guard !Task.isCancelled, !appState.isAccountSwitchSuspended, appState.userDID == viewerDID,
            appState.trendingTopicMediaStore.lists.hardInvalidationVersion == startHardInvalidation else {
        clearIfHardInvalidated()
        return
      }
      applyFetchedClusterTrends(rawTrends, viewerDID: viewerDID, displayScale: resolvedScale)
    } catch {
      guard !Task.isCancelled else { return }
      logger.debug("Cluster trends unavailable, falling back to global trends: \(error.localizedDescription)")
      if clusterTrends.isEmpty {
        isClusterTrendsAvailable = false
      }
    }
  }

  /// Adopts newer cached cluster trends; returns true when the cache is fresh and no fetch is needed.
  private func adoptFreshCachedClusterTrends(viewerDID: String, displayScale: CGFloat?) -> Bool {
    guard let cached = appState.trendingTopicMediaStore.cachedClusterTrends(for: viewerDID) else { return false }
    adoptCachedClusterTrendsIfNewer(cached, displayScale: displayScale)
    guard cached.isFresh else { return false }
    if isSubscribed, let displayScale, effectiveTrendingSource == .communities, !clusterTrends.isEmpty {
      appState.prefetchTopicPreviews(clusterTrends: clusterTrends, displayScale: displayScale, owner: .search)
    }
    return true
  }

  /// Publishes freshly fetched cluster trends and records which cache version they came from.
  private func applyFetchedClusterTrends(
    _ rawTrends: [ClusterTrendItem],
    viewerDID: String,
    displayScale resolvedScale: CGFloat?
  ) {
    let mutedWords = (try? appState.preferencesManager.getLocalPreferences())?.mutedWords ?? []
    let prepared = ClusterTrendFilter.prepare(rawTrends, mutedWords: mutedWords)
    clusterTrends = prepared
    isClusterTrendsAvailable = !prepared.isEmpty
    appState.trendingTopicMediaStore.registerClusterTrends(prepared)
    if let cached = appState.trendingTopicMediaStore.cachedClusterTrends(for: viewerDID),
      cached.trends == rawTrends
    {
      appliedClusterTrendsVersion = cached.version
      appliedClusterTrendsFetchedAt = cached.fetchedAt
    } else {
      appliedClusterTrendsVersion = nil
      appliedClusterTrendsFetchedAt = nil
    }
    if isSubscribed, effectiveTrendingSource == .communities, !prepared.isEmpty {
      appState.prefetchTopicPreviews(
        clusterTrends: prepared,
        displayScale: resolvedScale ?? 1.0,
        owner: .search
      )
    }
  }

  public func fetchSuggestedUsers(category: String?, client: ATProtoClient) async {
    guard !isSuggestedProfilesLoading || selectedSuggestedCategory != category else { return }
    let started = ContinuousClock.now
    defer {
      let elapsed = started.duration(to: .now)
      logger.debug("Suggested accounts request completed in \(String(describing: elapsed), privacy: .public)")
    }
    let isChangingCategory = selectedSuggestedCategory != category
    selectedSuggestedCategory = category
    if isChangingCategory { suggestedProfiles = [] }
    isSuggestedProfilesLoading = true
    suggestedUsersGeneration &+= 1
    let generation = suggestedUsersGeneration

    let viewer = appState.userDID
    defer {
      if generation == suggestedUsersGeneration { isSuggestedProfilesLoading = false }
    }
    do {
      let actors = try await DiscoverySuggestions.people(client: client, surface: .init(category: category))
      guard !Task.isCancelled, generation == suggestedUsersGeneration,
        !appState.isAccountSwitchSuspended, viewer == appState.userDID,
        appState.atProtoClient === client
      else { return }
      suggestedProfiles = DiscoverySuggestions.visiblePeople(
        actors, account: viewer, policy: appState.moderationPolicy
      )
    } catch {
      guard !Task.isCancelled, generation == suggestedUsersGeneration else { return }
      // A failed same-category refresh keeps the last good suggestions.
      logger.debug("Suggested accounts unavailable")
    }
  }

  public func refreshSuggestedProfiles(client: ATProtoClient) async {
    await fetchSuggestedUsers(category: selectedSuggestedCategory, client: client)
  }

  public func fetchTrendingVideos(client: ATProtoClient, force: Bool = false) async {
    guard !isTrendingVideosLoading else { return }
    let started = ContinuousClock.now
    defer {
      let elapsed = started.duration(to: .now)
      logger.debug("Trending videos request completed in \(String(describing: elapsed), privacy: .public)")
    }
    guard appState.appSettings.showTrendingVideos else {
      trendingVideos = []
      appliedVideosVersion = nil
      appliedVideosFetchedAt = nil
      return
    }
    let viewerDID = appState.userDID
    if !appState.isAccountSwitchSuspended {
      clearIfHardInvalidated()
    }
    let startHardInvalidation = appState.trendingTopicMediaStore.lists.hardInvalidationVersion
    if !force, !appState.isAccountSwitchSuspended,
       let cached = appState.trendingTopicMediaStore.cachedVideos(for: viewerDID) {
      adoptCachedVideosIfNewer(cached)
      if cached.isFresh {
        return
      }
    }

    isTrendingVideosLoading = true
    defer { isTrendingVideosLoading = false }
    do {
      let posts = try await appState.trendingTopicMediaStore.fetchOrCoalesceVideos(for: viewerDID, force: force) { [appState] in
        let feedUri = try ATProtocolURI(uriString: TrendingVideosSection.thevidsURI)
        let (posts, _) = try await FeedManager.fetchCustomFeed(
          client: client,
          generatorUri: feedUri,
          cursor: nil,
          limit: 15
        )
        guard !Task.isCancelled, !appState.isAccountSwitchSuspended, appState.userDID == viewerDID else {
          throw CancellationError()
        }
        return posts
      }
      guard !Task.isCancelled, !appState.isAccountSwitchSuspended, appState.userDID == viewerDID,
            appState.trendingTopicMediaStore.lists.hardInvalidationVersion == startHardInvalidation else {
        clearIfHardInvalidated()
        return
      }
      // Previews the account's policy filters from lists are not kept; the
      // section re-filters with the live policy and covers moderated thumbnails.
      trendingVideos = TrendingVideoModeration.listed(posts, policy: appState.moderationPolicy)
      if let cached = appState.trendingTopicMediaStore.cachedVideos(for: viewerDID), cached.videos == posts {
        appliedVideosVersion = cached.version
        appliedVideosFetchedAt = cached.fetchedAt
      } else {
        appliedVideosVersion = nil
        appliedVideosFetchedAt = nil
      }
    } catch {
      logger.error("Error fetching trending videos: \(error.localizedDescription)")
    }
  }

  // MARK: - Query Updates & Typeahead

  public func updateSearch(query: String, client: ATProtoClient) {
    guard SearchQueryUpdateGate.shouldProcess(
      incoming: query,
      current: searchQuery,
      isCommitted: isCommittedSearch
    ) else {
      return
    }

    if query != searchQuery {
      invalidateSearchRequests(resetCursors: true)
      if filtersCameFromEntry {
        filtersCameFromEntry = false
        filterState = SearchFilterState()
        syncSortWithScope()
      }
    }
    searchQuery = query

    searchTask?.cancel()

    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      if searchState != .idle { searchState = .idle }
      if !typeaheadProfiles.isEmpty { typeaheadProfiles = [] }
      if !typeaheadSuggestions.isEmpty { typeaheadSuggestions = [] }
      if isCommittedSearch { isCommittedSearch = false }
      lastFetchedTypeaheadTerm = nil
      return
    }

    if searchState == .idle || searchState == .results {
      searchState = .searching
    }

    if isCommittedSearch {
      isCommittedSearch = false
    }

    let newSuggestions = computeTypeaheadSuggestions(for: query)
    if typeaheadSuggestions != newSuggestions {
      typeaheadSuggestions = newSuggestions
    }

    // Operator queries like `from:handle ` target posts, not actor autocomplete.
    if trimmed.lowercased().hasPrefix("from:") {
      if !typeaheadProfiles.isEmpty { typeaheadProfiles = [] }
      lastFetchedTypeaheadTerm = nil
      return
    }

    if trimmed == lastFetchedTypeaheadTerm && !typeaheadProfiles.isEmpty {
      return
    }

    searchTask = Task { [weak self] in
      guard let self else { return }
      try? await Task.sleep(nanoseconds: UInt64(self.searchDebounceTime * 1_000_000_000))
      guard !Task.isCancelled else { return }
      await self.fetchTypeahead(query: query, client: client)
    }
  }

  // MARK: - Search Execution (G01 & G02)

  public func commitSearch(client: ATProtoClient) {
    logger.debug("commitSearch called with query: '\(self.searchQuery)', scope: \(self.selectedContentType.title)")

    guard !searchQuery.isEmpty else {
      resetSearch()
      return
    }

    searchTask?.cancel()
    lastFetchedTypeaheadTerm = nil

    syncSortWithScope()

    // Save recent search with complete filter state and active scope (G05)
    saveRecentSearch(searchQuery, filters: filterState, contentType: selectedContentType)

    isCommittedSearch = true
    searchState = .results

    scheduleSearch(client: client)
  }

  public func setScope(_ scope: ContentType, client: ATProtoClient) {
    guard selectedContentType != scope else { return }
    selectedContentType = scope
    syncSortWithScope()

    if isCommittedSearch && !searchQuery.isEmpty {
      scheduleSearch(client: client)
    }
  }

  public func applyFilterState(_ state: SearchFilterState, client: ATProtoClient) {
    filterState = state

    // Post filters apply to Top and Latest; switch to Top when applying them from another scope.
    if filterState.hasPostOnlyFilters && selectedContentType != .top && selectedContentType != .latest {
      selectedContentType = .top
      syncSortWithScope()
    }

    if isCommittedSearch {
      scheduleSearch(client: client)
    } else if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      commitSearch(client: client)
    }
  }

  public func selectDetectedLanguage(_ languageCode: String, client: ATProtoClient) {
    var updated = filterState
    updated.language = languageCode
    applyFilterState(updated, client: client)
  }

  public func resetSearch() {
    invalidateSearchRequests(resetCursors: true)
    searchState = .idle
    searchQuery = ""
    lastFetchedTypeaheadTerm = nil
    isCommittedSearch = false
    loadMoreError = nil
    filterState = SearchFilterState()
    filtersCameFromEntry = false
    selectedContentType = .top

    clearSearchResults()

    if !typeaheadProfiles.isEmpty { typeaheadProfiles = [] }
    if !typeaheadSuggestions.isEmpty { typeaheadSuggestions = [] }
  }

  public func refreshSearch(client: ATProtoClient, displayScale: CGFloat) async {
    guard isCommittedSearch, !searchQuery.isEmpty else {
      if searchState == .idle {
        await refreshDiscoveryContent(client: client, displayScale: displayScale)
      }
      return
    }

    let request = beginSearchRequest()
    isSearchInFlight = true
    await executeSearchForCurrentScope(client: client, request: request)
  }

  // MARK: - Pagination

  public func loadMoreResults(client: ATProtoClient) async {
    guard !isLoadingMoreResults, isCommittedSearch else { return }
    isLoadingMoreResults = true
    loadMoreError = nil
    defer { isLoadingMoreResults = false }

    switch selectedContentType {
    case .top, .latest:
      await loadMorePosts(client: client)
    case .people:
      await loadMoreProfiles(client: client)
    case .feeds:
      await loadMoreFeeds(client: client)
    case .starterPacks:
      await loadMoreStarterPacks(client: client)
    }
  }

  private func scheduleSearch(client: ATProtoClient) {
    syncSortWithScope()
    // A different query or filter set must not show the previous request's rows while loading.
    if activeSearchRequest?.query != searchQuery || activeSearchRequest?.filters != filterState {
      clearSearchResults()
    }
    searchError = nil
    let request = beginSearchRequest()
    isSearchInFlight = true
    searchExecutionTask = Task { [weak self] in
      guard let self else { return }
      await self.executeSearchForCurrentScope(client: client, request: request)
    }
  }

  private func executeSearchForCurrentScope(
    client: ATProtoClient,
    request: SearchRequestSnapshot
  ) async {
    defer {
      if requestGeneration.accepts(request) { isSearchInFlight = false }
    }
    guard !request.query.isEmpty else {
      if requestGeneration.accepts(request) { searchState = .idle }
      return
    }

    guard requestGeneration.accepts(request), !Task.isCancelled else { return }

    searchError = nil
    loadMoreError = nil
    switch selectedContentType {
    case .top, .latest:
      await searchPosts(client: client, request: request, cursor: nil)
    case .people:
      await searchProfiles(client: client, request: request, cursor: nil)
    case .feeds:
      await searchFeeds(client: client, request: request)
    case .starterPacks:
      await searchStarterPacks(client: client, request: request, cursor: nil)
    }

    guard requestGeneration.accepts(request), !Task.isCancelled else { return }
    searchState = .results
  }

  // MARK: - Post Search V2 (G01 & G02 & G08)

  private func searchPosts(
    client: ATProtoClient,
    request: SearchRequestSnapshot,
    cursor: String?
  ) async {
    do {
      let input = request.filters.toSearchPostsV2Parameters(
        query: request.query,
        cursor: cursor,
        limit: 25
      )
      let (responseCode, response) = try await client.app.bsky.feed.searchPostsV2(input: input)

      guard requestGeneration.accepts(request), !Task.isCancelled else { return }

      guard case .success = SearchHTTPResponseClassification.classify(statusCode: responseCode, payload: response),
            let postsResponse = response
      else {
        let failureError = NetworkError.serverError(responseCode)
        logger.error("Search posts V2 failed with status \(responseCode)")
        searchError = failureError
        postResults = []
        postCursor = nil
        detectedQueryLanguages = []
        return
      }

      var results = await filterPostResults(postsResponse.posts, request: request)
      var nextCursor = postsResponse.cursor
      var pagesFetched = 1

      // Muted words, hidden labels and language preferences can filter out a whole page; fetch a
      // few more pages before showing "no results" so matching posts further down aren't hidden.
      while results.isEmpty, let cursor = nextCursor, pagesFetched < Self.maxFilteredEmptyPages {
        guard requestGeneration.accepts(request), !Task.isCancelled else { return }
        let pageInput = request.filters.toSearchPostsV2Parameters(
          query: request.query,
          cursor: cursor,
          limit: 25
        )
        let (pageCode, pageResponse) = try await client.app.bsky.feed.searchPostsV2(input: pageInput)
        guard requestGeneration.accepts(request), !Task.isCancelled else { return }
        guard case .success = SearchHTTPResponseClassification.classify(statusCode: pageCode, payload: pageResponse),
              let nextPage = pageResponse
        else {
          logger.error("Search posts V2 follow-up page failed with status \(pageCode)")
          break
        }
        results = await filterPostResults(nextPage.posts, request: request)
        nextCursor = nextPage.cursor
        pagesFetched += 1
      }

      guard requestGeneration.accepts(request), !Task.isCancelled else { return }
      replyParentAuthors = [:]
      seedKnownReplyParentAuthors(from: results)
      postResults = results
      postCursor = nextCursor
      detectedQueryLanguages = postsResponse.detectedQueryLanguages ?? []
      Task { [weak self] in
        await self?.resolveReplyParentAuthors(for: results, client: client, request: request)
      }
    } catch {
      guard requestGeneration.accepts(request), !Task.isCancelled else { return }
      logger.error("Error searching posts V2: \(error.localizedDescription)")
      searchError = error
      postResults = []
      postCursor = nil
      detectedQueryLanguages = []
    }
  }

  private func loadMorePosts(client: ATProtoClient) async {
    guard let request = activeSearchRequest,
          requestGeneration.accepts(request),
          request.query == searchQuery,
          request.filters == filterState,
          let cursor = postCursor
    else { return }

    do {
      let input = request.filters.toSearchPostsV2Parameters(
        query: request.query,
        cursor: cursor,
        limit: 25
      )
      let (responseCode, response) = try await client.app.bsky.feed.searchPostsV2(input: input)

      guard requestGeneration.accepts(request), !Task.isCancelled else { return }
      guard case .success = SearchHTTPResponseClassification.classify(statusCode: responseCode, payload: response),
            let postsResponse = response
      else {
        let failureError = NetworkError.serverError(responseCode)
        logger.error("Error loading more posts: HTTP \(responseCode)")
        loadMoreError = failureError
        return
      }

      let newOnes = await filterPostResults(postsResponse.posts, request: request)
      guard requestGeneration.accepts(request), !Task.isCancelled else { return }

      let existing = Set(postResults.map { $0.uri.uriString() })
      let deduplicated = newOnes.filter { !existing.contains($0.uri.uriString()) }
      seedKnownReplyParentAuthors(from: deduplicated)
      postResults.append(contentsOf: deduplicated)
      postCursor = postsResponse.cursor
      Task { [weak self] in
        await self?.resolveReplyParentAuthors(for: deduplicated, client: client, request: request)
      }
    } catch {
      guard requestGeneration.accepts(request), !Task.isCancelled else { return }
      logger.error("Error loading more posts: \(error.localizedDescription)")
      loadMoreError = error
    }
  }

  // MARK: - Profile Search

  private func searchProfiles(
    client: ATProtoClient,
    request: SearchRequestSnapshot,
    cursor: String?
  ) async {
    do {
      let input = AppBskyActorSearchActors.Parameters(
        term: request.query,
        limit: 25,
        cursor: cursor
      )
      let (responseCode, response) = try await client.app.bsky.actor.searchActors(input: input)

      guard requestGeneration.accepts(request), !Task.isCancelled else { return }
      guard case .success = SearchHTTPResponseClassification.classify(statusCode: responseCode, payload: response),
            let actorsResponse = response
      else {
        let failureError = NetworkError.serverError(responseCode)
        logger.error("Search profiles failed with status \(responseCode)")
        searchError = failureError
        profileResults = []
        profileCursor = nil
        return
      }

      profileResults = actorsResponse.actors
      profileCursor = actorsResponse.cursor
    } catch {
      guard requestGeneration.accepts(request), !Task.isCancelled else { return }
      logger.error("Error searching profiles: \(error.localizedDescription)")
      searchError = error
      profileResults = []
      profileCursor = nil
    }
  }

  private func loadMoreProfiles(client: ATProtoClient) async {
    guard let request = activeSearchRequest,
          requestGeneration.accepts(request),
          request.query == searchQuery,
          request.filters == filterState,
          let cursor = profileCursor
    else { return }

    do {
      let input = AppBskyActorSearchActors.Parameters(
        term: request.query,
        limit: 25,
        cursor: cursor
      )
      let (responseCode, response) = try await client.app.bsky.actor.searchActors(input: input)

      guard requestGeneration.accepts(request), !Task.isCancelled else { return }
      guard case .success = SearchHTTPResponseClassification.classify(statusCode: responseCode, payload: response),
            let actorsResponse = response
      else {
        let failureError = NetworkError.serverError(responseCode)
        logger.error("Error loading more profiles: HTTP \(responseCode)")
        loadMoreError = failureError
        return
      }

      let existing = Set(profileResults.map { $0.did.didString() })
      let newOnes = actorsResponse.actors.filter { !existing.contains($0.did.didString()) }
      profileResults.append(contentsOf: newOnes)
      profileCursor = actorsResponse.cursor
    } catch {
      guard requestGeneration.accepts(request), !Task.isCancelled else { return }
      logger.error("Error loading more profiles: \(error.localizedDescription)")
      loadMoreError = error
    }
  }

  // MARK: - Feed Search

  private func searchFeeds(client: ATProtoClient, request: SearchRequestSnapshot) async {
    do {
      let input = AppBskyUnspeccedGetPopularFeedGenerators.Parameters(
        limit: 25,
        query: request.query
      )
      let (responseCode, response) = try await client.app.bsky.unspecced.getPopularFeedGenerators(input: input)

      guard requestGeneration.accepts(request), !Task.isCancelled else { return }
      guard case .success = SearchHTTPResponseClassification.classify(statusCode: responseCode, payload: response),
            let feedsResponse = response
      else {
        let failureError = NetworkError.serverError(responseCode)
        logger.error("Search feeds failed with status \(responseCode)")
        searchError = failureError
        feedResults = []
        feedCursor = nil
        return
      }

      feedResults = feedsResponse.feeds
      feedCursor = feedsResponse.cursor
    } catch {
      guard requestGeneration.accepts(request), !Task.isCancelled else { return }
      logger.error("Error searching feeds: \(error.localizedDescription)")
      searchError = error
      feedResults = []
      feedCursor = nil
    }
  }

  private func loadMoreFeeds(client: ATProtoClient) async {
    guard let request = activeSearchRequest,
          requestGeneration.accepts(request),
          request.query == searchQuery,
          request.filters == filterState,
          let cursor = feedCursor
    else { return }

    do {
      let input = AppBskyUnspeccedGetPopularFeedGenerators.Parameters(
        limit: 25,
        cursor: cursor,
        query: request.query
      )
      let (responseCode, response) = try await client.app.bsky.unspecced.getPopularFeedGenerators(input: input)

      guard requestGeneration.accepts(request), !Task.isCancelled else { return }
      guard case .success = SearchHTTPResponseClassification.classify(statusCode: responseCode, payload: response),
            let feedsResponse = response
      else {
        let failureError = NetworkError.serverError(responseCode)
        logger.error("Error loading more feeds: HTTP \(responseCode)")
        loadMoreError = failureError
        return
      }

      let existing = Set(feedResults.map { $0.uri.uriString() })
      let newOnes = feedsResponse.feeds.filter { !existing.contains($0.uri.uriString()) }
      feedResults.append(contentsOf: newOnes)
      // Stop paginating if the server keeps returning a cursor but nothing new.
      feedCursor = newOnes.isEmpty ? nil : feedsResponse.cursor
    } catch {
      guard requestGeneration.accepts(request), !Task.isCancelled else { return }
      logger.error("Error loading more feeds: \(error.localizedDescription)")
      loadMoreError = error
    }
  }

  // MARK: - Starter Pack Search (G01)

  private struct StarterPackPage {
    let rows: [AppBskyGraphDefs.StarterPackViewBasic]
    let cursor: String?
    let legacy: Bool
  }

  /// Cursors are endpoint-specific. Select the legacy endpoint only on an
  /// unsupported first request, and keep that endpoint for subsequent pages.
  private func starterPackPage(
    client: ATProtoClient, query: String, cursor: String?, legacy: Bool
  ) async throws -> StarterPackPage {
    if !legacy {
      do {
        let (code, response) = try await client.app.bsky.graph.searchStarterPacksV2(
          input: .init(q: query, limit: 25, cursor: cursor)
        )
        guard (200...299).contains(code), let response else {
          throw Petrel.NetworkError.responseError(statusCode: code)
        }
        return StarterPackPage(
          rows: response.starterPacks.map(DiscoverySuggestions.summary), cursor: response.cursor, legacy: false
        )
      } catch {
        guard cursor == nil, DiscoverySuggestions.unsupported(error) else { throw error }
        try Task.checkCancellation()
      }
    }
    let (code, response) = try await client.app.bsky.graph.searchStarterPacks(
      input: .init(q: query, limit: 25, cursor: cursor)
    )
    guard (200...299).contains(code), let response else { throw NetworkError.serverError(code) }
    return StarterPackPage(rows: response.starterPacks, cursor: response.cursor, legacy: true)
  }

  private func searchStarterPacks(
    client: ATProtoClient,
    request: SearchRequestSnapshot,
    cursor: String?
  ) async {
    do {
      let page = try await starterPackPage(client: client, query: request.query, cursor: cursor, legacy: false)
      guard requestGeneration.accepts(request), !Task.isCancelled else { return }
      usesLegacyPackSearch = page.legacy
      var seen: Set<ATProtocolURI> = []
      starterPackResults = page.rows.filter { seen.insert($0.uri).inserted }
      starterPackCursor = page.cursor
    } catch {
      guard requestGeneration.accepts(request), !Task.isCancelled else { return }
      logger.error("Error searching starter packs: \(error.localizedDescription)")
      searchError = error
      starterPackResults = []
      starterPackCursor = nil
    }
  }

  private func loadMoreStarterPacks(client: ATProtoClient) async {
    guard let request = activeSearchRequest,
          requestGeneration.accepts(request),
          request.query == searchQuery,
          request.filters == filterState,
          let cursor = starterPackCursor
    else { return }

    do {
      let page = try await starterPackPage(
        client: client, query: request.query, cursor: cursor, legacy: usesLegacyPackSearch
      )
      guard requestGeneration.accepts(request), !Task.isCancelled else { return }
      var seen = Set(starterPackResults.map { $0.uri })
      starterPackResults.append(contentsOf: page.rows.filter { seen.insert($0.uri).inserted })
      starterPackCursor = page.cursor
    } catch {
      guard requestGeneration.accepts(request), !Task.isCancelled else { return }
      logger.error("Error loading more starter packs: \(error.localizedDescription)")
      loadMoreError = error
    }
  }

  // MARK: - Recent Searches Management (G05)

  public func saveRecentSearch(
    _ search: String,
    filters: SearchFilterState = SearchFilterState(),
    contentType: ContentType? = nil
  ) {
    let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    let userDID = appState.userDID
    searchHistoryManager.saveRecentSearch(
      query: trimmed,
      filters: filters,
      contentType: contentType,
      userDID: userDID
    )
    loadRecentSearches()
  }

  public func clearRecentSearches() {
    searchHistoryManager.clearRecentSearches(for: appState.userDID)
    loadRecentSearches()
  }

  public func deleteRecentSearch(_ entry: RecentSearchEntry) {
    searchHistoryManager.deleteRecentSearch(entry.id, userDID: appState.userDID)
    loadRecentSearches()
  }

  public func loadRecentSearches() {
    recentSearchEntries = searchHistoryManager.loadRecentSearches(for: appState.userDID)
  }

  public func applyRecentSearchEntry(
    _ entry: RecentSearchEntry,
    client: ATProtoClient,
    onQueryLoaded: (String) -> Void
  ) {
    searchQuery = entry.query
    filterState = entry.filters
    filtersCameFromEntry = true
    selectedContentType = entry.resolvedContentType
    onQueryLoaded(entry.query)
    commitSearch(client: client)
  }

  // MARK: - Recent Profiles Management

  public func addRecentProfileSearch(profile: AppBskyActorDefs.ProfileView) {
    insertRecentProfileSearch(RecentProfileSearch(from: profile), did: profile.did.didString())
  }

  public func addRecentProfileSearchBasic(profile: AppBskyActorDefs.ProfileViewBasic) {
    insertRecentProfileSearch(
      RecentProfileSearch(
        did: profile.did,
        handle: profile.handle,
        displayName: profile.displayName,
        avatarURL: profile.avatar?.uriString(),
        labels: profile.labels
      ),
      did: profile.did.didString()
    )
  }

  public func clearRecentProfileSearches() {
    recentProfileSearches = []
    let key = recentProfileSearchesKey()
    UserDefaults(suiteName: AppGroupConstants.suiteName)?.removeObject(forKey: key)
  }

  private func loadRecentProfileSearches() {
    let key = recentProfileSearchesKey()
    if let data = UserDefaults(suiteName: AppGroupConstants.suiteName)?.data(forKey: key),
       let decoded = try? JSONDecoder().decode([RecentProfileSearch].self, from: data)
    {
      recentProfileSearches = decoded
    } else {
      recentProfileSearches = []
    }
  }

  private func recentProfileSearchesKey() -> String {
    let userDID = appState.userDID
    if !userDID.isEmpty {
      return "recentProfileSearches_\(userDID)"
    }
    return "recentProfileSearches_default"
  }

  // MARK: - Saved Searches Management

  public func saveCurrentSearch(name: String) {
    let savedSearch = SavedSearch(
      name: name,
      query: searchQuery,
      filters: filterState,
      contentType: selectedContentType
    )
    let userDID = appState.userDID
    searchHistoryManager.saveSearch(savedSearch, userDID: userDID)
    loadSavedSearches()
  }

  public func saveSearch(_ savedSearch: SavedSearch) {
    let userDID = appState.userDID
    searchHistoryManager.saveSearch(savedSearch, userDID: userDID)
    loadSavedSearches()
  }

  public func deleteSavedSearch(_ id: UUID) {
    let userDID = appState.userDID
    searchHistoryManager.deleteSavedSearch(id, userDID: userDID)
    loadSavedSearches()
  }

  @ObservationIgnored private var lastLoadedSavedSearchesDID: String?
  @ObservationIgnored private var lastLoadedSavedSearchesData: Data?

  public func loadSavedSearches() {
    let userDID = appState.userDID
    let rawData = searchHistoryManager.savedSearchesData(for: userDID)
    if lastLoadedSavedSearchesDID == userDID, lastLoadedSavedSearchesData == rawData {
      return
    }
    lastLoadedSavedSearchesDID = userDID
    lastLoadedSavedSearchesData = rawData
    let loaded = searchHistoryManager.decodeSavedSearches(from: rawData)
    if savedSearches != loaded {
      savedSearches = loaded
    }
  }

  public func loadAndApplySavedSearch(
    _ savedSearch: SavedSearch,
    client: ATProtoClient,
    onQueryLoaded: (String) -> Void
  ) {
    searchQuery = savedSearch.query
    filterState = savedSearch.filters
    filtersCameFromEntry = true
    selectedContentType = savedSearch.resolvedContentType
    onQueryLoaded(savedSearch.query)
    searchHistoryManager.updateLastUsed(savedSearch.id, userDID: appState.userDID)
    commitSearch(client: client)
  }

  // MARK: - Private Helpers

  private func fetchTypeahead(query: String, client: ATProtoClient) async {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    guard trimmed != lastFetchedTypeaheadTerm else { return }
    do {
      let input = AppBskyActorSearchActorsTypeahead.Parameters(
        term: trimmed,
        limit: 8
      )
      let (_, profileResponse) = try await client.app.bsky.actor.searchActorsTypeahead(input: input)
      guard !Task.isCancelled, query == searchQuery, !isCommittedSearch else { return }
      lastFetchedTypeaheadTerm = trimmed
      if let profiles = profileResponse?.actors {
        if typeaheadProfiles != profiles {
          typeaheadProfiles = profiles
        }
      }
    } catch {
      logger.error("Error fetching typeahead: \(error.localizedDescription)")
    }
  }

  private func clearSearchResults() {
    postResults = []
    replyParentAuthors = [:]
    profileResults = []
    feedResults = []
    starterPackResults = []
    detectedQueryLanguages = []
  }

  /// Extracts the parent author's DID from a post's reply record, if it is a reply.
  nonisolated static func replyParentDID(for post: AppBskyFeedDefs.PostView) -> String? {
    guard
      let feedPost = post.record.decoded(AppBskyFeedPost.self),
      let authority = feedPost.reply?.parent.uri.authority,
      !authority.isEmpty
    else { return nil }
    return authority
  }

  /// Returns the resolved parent author profile for a reply post, if available.
  public func replyParentAuthor(for post: AppBskyFeedDefs.PostView) -> AppBskyActorDefs.ProfileViewBasic? {
    guard let parentDID = Self.replyParentDID(for: post) else { return nil }
    return replyParentAuthors[parentDID]
  }

  /// Seeds `replyParentAuthors` with any authors already present in the fetched posts
  /// (for example, self-replies or replies to another author in the same result page).
  private func seedKnownReplyParentAuthors(from posts: [AppBskyFeedDefs.PostView]) {
    var knownByDID: [String: AppBskyActorDefs.ProfileViewBasic] = [:]
    for post in posts {
      knownByDID[post.author.did.didString()] = post.author
    }
    for post in posts {
      guard
        let parentDID = Self.replyParentDID(for: post),
        replyParentAuthors[parentDID] == nil,
        let author = knownByDID[parentDID]
      else { continue }
      replyParentAuthors[parentDID] = author
    }
  }

  /// Batch-fetches parent author profiles for reply posts in search results so `PostView`
  /// can render "In reply to @handle".
  private func resolveReplyParentAuthors(
    for posts: [AppBskyFeedDefs.PostView],
    client: ATProtoClient,
    request: SearchRequestSnapshot
  ) async {
    let userDID = appState.userDID
    var missingDIDs: [String] = []
    var seen: Set<String> = []

    for post in posts {
      guard
        let parentDID = Self.replyParentDID(for: post),
        parentDID != userDID,
        replyParentAuthors[parentDID] == nil,
        seen.insert(parentDID).inserted
      else { continue }
      missingDIDs.append(parentDID)
    }

    guard !missingDIDs.isEmpty else { return }

    let identifiers = missingDIDs.compactMap { try? ATIdentifier(string: $0) }
    guard !identifiers.isEmpty else { return }

    for start in stride(from: 0, to: identifiers.count, by: 25) {
      guard requestGeneration.accepts(request), !Task.isCancelled else { return }
      let chunk = Array(identifiers[start..<min(start + 25, identifiers.count)])
      guard
        let (code, output) = try? await client.app.bsky.actor.getProfiles(
          input: AppBskyActorGetProfiles.Parameters(actors: chunk)
        ),
        (200..<300).contains(code),
        let profiles = output?.profiles
      else { continue }

      guard requestGeneration.accepts(request), !Task.isCancelled else { return }
      for profile in profiles {
        replyParentAuthors[profile.did.didString()] = AppBskyActorDefs.ProfileViewBasic(
          did: profile.did,
          handle: profile.handle,
          displayName: profile.displayName,
          pronouns: profile.pronouns,
          avatar: profile.avatar,
          associated: profile.associated,
          viewer: profile.viewer,
          labels: profile.labels,
          createdAt: profile.createdAt,
          verification: profile.verification,
          status: profile.status,
          debug: profile.debug
        )
      }
    }
  }

  private static let maxFilteredEmptyPages = 3

  /// Applies language preferences and the user's moderation settings (muted accounts and words,
  /// hidden labels) to a page of post search results.
  private func filterPostResults(
    _ posts: [AppBskyFeedDefs.PostView],
    request: SearchRequestSnapshot
  ) async -> [AppBskyFeedDefs.PostView] {
    var results = posts
    if request.filters.language == nil
      && appState.appSettings.hideNonPreferredLanguages
      && !appState.appSettings.contentLanguages.isEmpty
    {
      results = applyLanguageFiltering(to: results)
    }
    let filterSettings = await appState.buildFilterSettings()
    return await contentFilterService.filterSearchPostViews(results, settings: filterSettings)
  }

  private func resetPaginationCursors() {
    postCursor = nil
    profileCursor = nil
    feedCursor = nil
    starterPackCursor = nil
  }
  private func syncSortWithScope() {
    switch selectedContentType {
    case .top:
      filterState.sort = .top
    case .latest:
      filterState.sort = .latest
    case .people, .feeds, .starterPacks:
      break
    }
  }

  private func insertRecentProfileSearch(_ entry: RecentProfileSearch, did: String) {
    if let index = recentProfileSearches.firstIndex(where: { $0.did.didString() == did }) {
      recentProfileSearches.remove(at: index)
    }
    recentProfileSearches.insert(entry, at: 0)
    if recentProfileSearches.count > 10 {
      recentProfileSearches = Array(recentProfileSearches.prefix(10))
    }
    let key = recentProfileSearchesKey()
    if let encoded = try? JSONEncoder().encode(recentProfileSearches) {
      UserDefaults(suiteName: AppGroupConstants.suiteName)?.set(encoded, forKey: key)
    }
  }

  private func invalidateSearchRequests(resetCursors: Bool) {
    searchExecutionTask?.cancel()
    searchExecutionTask = nil
    requestGeneration.invalidate()
    activeSearchRequest = nil
    isSearchInFlight = false
    if resetCursors { resetPaginationCursors() }
  }

  private func beginSearchRequest() -> SearchRequestSnapshot {
    searchExecutionTask?.cancel()
    syncSortWithScope()
    let request = requestGeneration.begin(query: searchQuery, filters: filterState)
    activeSearchRequest = request
    resetPaginationCursors()
    return request
  }

  private func applyLanguageFiltering(to posts: [AppBskyFeedDefs.PostView]) -> [AppBskyFeedDefs.PostView] {
    let preferredSet = Set(appState.appSettings.contentLanguages)
    var filteredPosts: [AppBskyFeedDefs.PostView] = []
    filteredPosts.reserveCapacity(posts.count)

    for post in posts {
      guard let feedPost = post.record.decoded(AppBskyFeedPost.self)
      else {
        filteredPosts.append(post)
        continue
      }

      guard let postLanguages = feedPost.langs, !postLanguages.isEmpty else {
        filteredPosts.append(post)
        continue
      }

      let hasPreferredLanguage = postLanguages.contains { postLangContainer in
        let postLangCode =
          postLangContainer.lang.languageCode?.identifier
          ?? postLangContainer.lang.minimalIdentifier
        return preferredSet.contains(postLangCode)
      }

      if hasPreferredLanguage {
        filteredPosts.append(post)
      }
    }

    return filteredPosts
  }

  // MARK: - StateInvalidationSubscriber

  func isInterestedIn(_ event: StateInvalidationEvent) -> Bool {
    switch event {
    case .accountSwitched:
      return true
    default:
      return false
    }
  }

  func handleStateInvalidation(_ event: StateInvalidationEvent) async {
    switch event {
    case .accountSwitched:
      await MainActor.run {
        searchTask?.cancel()
        lastFetchedTypeaheadTerm = nil
        typeaheadProfiles = []
        trendingTopics = []
        clusterTrends = []
        isClusterTrendsAvailable = false
        hasLoadedClusterTrends = false
        ephemeralTrendSource = nil
        ephemeralTrendSourceAccountDID = nil
        trendingVideos = []
        hasLoadedTrendingTopics = false
        appliedTrendsVersion = nil
        appliedTrendsFetchedAt = nil
        appliedClusterTrendsVersion = nil
        appliedClusterTrendsFetchedAt = nil
        appliedVideosVersion = nil
        appliedVideosFetchedAt = nil
        needsTrendingReload = false
        appliedHardInvalidationVersion = appState.trendingTopicMediaStore.lists.hardInvalidationVersion
        lastLoadedSavedSearchesDID = nil
        lastLoadedSavedSearchesData = nil
        loadRecentSearches()
        loadRecentProfileSearches()
        loadSavedSearches()
      }
    default:
      break
    }
  }
}
