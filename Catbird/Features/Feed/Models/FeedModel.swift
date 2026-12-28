import Observation
import Accelerate
import OSLog
import Petrel
import SwiftData
import SwiftUI

/// Defines different strategies for loading feed data
enum FeedLoadStrategy {
  /// Complete refresh - replaces all posts
  case fullRefresh
  /// Background refresh - loads new data but preserves UI state until complete
  case backgroundRefresh
  /// A pull requests the newer range and leaves the reader's rows in place.
  case keepPlace
  /// Only load if necessary (e.g., empty feed)
  case loadIfNeeded
}

/// Observable model for managing feed data and state
@Observable
final class FeedModel: StateInvalidationSubscriber {
  // MARK: - Properties

  private let logger = Logger(OSLog.feedModel)
  let feedManager: FeedManager
  private let appState: AppState
  private let feedTuner = FeedTuner()
  private let contentFilterService = ContentFilterService()
  @ObservationIgnored @MainActor private var confirmedFilterPreferences: FeedPreferenceSnapshot?
  @ObservationIgnored @MainActor private var settingsRefreshGate: SettingsFeedRefreshGate?
  @ObservationIgnored @MainActor private var readingFilterSignature: ReadingLanguageFilterSignature
  @ObservationIgnored private var settingsObservers: [NSObjectProtocol] = []
  @ObservationIgnored private var smartFilterObservers: [NSObjectProtocol] = []
  @ObservationIgnored private let smartFilterCoordinator: SmartFilterCoordinator
  @ObservationIgnored private let smartFilterNotificationCenter: NotificationCenter
  @ObservationIgnored private let prepareSlices: @Sendable ([FeedSlice]) async throws -> [PreparedFeedSlice]
  @ObservationIgnored private let settingsAccountContextProvider: (@MainActor () -> SettingsFeedRefreshContext?)?
  @ObservationIgnored private let settingsReloadOverride: (@MainActor () async -> Void)?

  /// Whether this feed's generator accepts interaction feedback, and its DID for proxy routing.
  /// Nil for non-custom feeds and until the generator info for the current feed is known.
  private(set) var generatorInteractionInfo: FeedGeneratorInteractionInfo?
  private func cacheKey(for feedIdentifier: String) -> String {
    let account = appState.userDID ?? "unknown-account"
    return "\(account)-\(feedIdentifier)"
  }
  
  @ObservationIgnored @MainActor var onPostsChanged: (@MainActor () -> Void)?

  @MainActor var posts: [CachedFeedViewPost] = [] {
    didSet {
      cachedGapIndex = nil
      contentRevision &+= 1
      onPostsChanged?()
    }
  }
  @ObservationIgnored @MainActor private var cachedGapIndex: [String: Int]?
  @MainActor private var contentRevision: UInt64 = 0
  @MainActor var currentContentRevision: UInt64 { contentRevision }
  @MainActor private(set) var lastPersistedRevision: UInt64 = 0
  @MainActor var hasUnsavedChanges: Bool { contentRevision != lastPersistedRevision }
  @MainActor func markPersisted() { lastPersistedRevision = contentRevision }
  // State tracking
  @MainActor private(set) var isLoading = false
  @MainActor private(set) var isLoadingMore = false
  @MainActor private(set) var isBackgroundRefreshing = false
  @MainActor private(set) var hasMore = true
  /// Restored rows with no cursor that continues after them (a truncated
  /// restore). Paginating from here would fetch page 1 and append the newest
  /// posts below older ones, so the next head load replaces these rows instead.
  @MainActor private(set) var restoredRowsLackCursor = false
  @ObservationIgnored @MainActor private(set) var retainedHeadID: String?
  /// Only valid for the exact head that supplied it, never for a different account or a cached page.
  private struct RefreshBoundary {
    let feedKey: String
    let firstID: String
    let cursor: String
  }
  @ObservationIgnored @MainActor private var refreshBoundary: RefreshBoundary?
  @MainActor var followingBoundary: String? {
    guard lastFeedType == .timeline, !restoredRowsLackCursor, let refreshBoundary,
      refreshBoundary.feedKey == cacheKey(for: lastFeedType.identifier),
      refreshBoundary.firstID == posts.first?.id
    else { return nil }
    return refreshBoundary.cursor
  }

  /// Posts a background refresh could not yet connect to the retained rows.
  @MainActor private(set) var headGaps: [FeedHeadGap] = []
  @MainActor private var isFillingHeadGap = false
  @MainActor private(set) var error: Error?
  /// The failure of the most recent page request, cleared when the next one starts.
  @MainActor private(set) var loadMoreError: Error?
  @MainActor private(set) var lastRefreshTime = Date.distantPast

  /// A cache miss or a canceled load is not a successful empty response.
  @MainActor private var successfulResponseFeedKey: String?
  @MainActor var hasLoadedInitialResponse: Bool {
    successfulResponseFeedKey == cacheKey(for: lastFeedType.identifier)
  }

  /// Number of raw posts returned by the server (or prewarmed/cached input) before `FeedTuner` filtering
  /// for the active feed generation. Lets callers distinguish genuinely empty feeds from filtered-empty feeds.
  @MainActor private(set) var lastRawFetchedCount: Int = 0

  // Pagination
  @MainActor private(set) var cursor: String? {
    // Any real cursor means the rows now have a valid continuation.
    didSet { if cursor != nil { restoredRowsLackCursor = false } }
  }
  
  // A generator can return an entire page without a visible post. Only a
  // successful response advances the cursor. A failed request can retry it.
  enum PageAction: Equatable {
    case loadMore
    case refresh

    var title: String {
      switch self {
      case .loadMore: String(localized: "Load More", comment: "Read the next page of a community feed")
      case .refresh: String(localized: "Refresh", comment: "Restart a community feed after a repeated cursor")
      }
    }
  }

  @MainActor var usesCommunityPagination: Bool {
    #if os(iOS)
      guard case .feed(let uri) = lastFeedType else { return false }
      return uri.uriString() == OnboardingFirstPartyFeeds.discoverFeedURI
        || OnboardingFirstPartyFeeds.isTopicFeed(uri.uriString()) || ClusterTrendItem.isClusterTrendFeedURI(uri)
    #else
      return false
    #endif
  }

  @ObservationIgnored @MainActor private var pageCursors: Set<String> = []
  @MainActor private var pageOwner: String?
  @MainActor private var pausedPage: PageAction?
  @MainActor var pageAction: PageAction? {
    guard pageOwner == cacheKey(for: lastFeedType.identifier), usesCommunityPagination else { return nil }
    return pausedPage ?? (posts.isEmpty && cursor != nil ? .loadMore : nil)
  }

  @MainActor
  private func publishCursor(_ next: String?, addedPosts: Bool, replacing: Bool) {
    cursor = next
    hasMore = next != nil
    if replacing {
      pageCursors.removeAll()
      pageOwner = nil
      pausedPage = nil
    }
    guard usesCommunityPagination else { return }
    pageOwner = cacheKey(for: lastFeedType.identifier)
    loadMoreError = nil
    pausedPage = nil
    guard let next else { return }
    guard !next.isEmpty, pageCursors.insert(next).inserted else {
      cursor = nil
      hasMore = false
      pausedPage = .refresh
      return
    }
    if !addedPosts { pausedPage = .loadMore }
  }

  // A replacement or account reset invalidates work suspended in preparation.
  @MainActor private var publicationGeneration: UInt64 = 0

  /// Persistence and shadow hydration for the most recently published first page.
  @ObservationIgnored @MainActor private var postPublicationWork: Task<Void, Never>?

  /// Background fetch for the current custom feed's generator interaction metadata.
  @ObservationIgnored private var generatorInfoTask: Task<Void, Never>?
  @ObservationIgnored private var smartFilterRefreshTask: Task<Void, Never>?
  @ObservationIgnored private var smartFilterPatchTask: Task<Void, Never>?
  @ObservationIgnored private var smartFilterPacingReconcileTask: Task<Void, Never>?
  @ObservationIgnored @MainActor private var pendingSmartFilterPatchCIDs: Set<String> = []
  @ObservationIgnored @MainActor private(set) var smartFilterPatchRevision: UInt64 = 0
  @ObservationIgnored @MainActor private(set) var lastSmartFilterChangedPostIDs: Set<String> = []
  /// Timeline posts a Smart Filter hid, kept so they return if the rule is edited or removed.
  @ObservationIgnored private var smartFilterHeldPosts: [CachedFeedViewPost] = []
  @ObservationIgnored private var smartFilterHeldGeneration: UInt64 = 0
  private static let smartFilterHeldLimit = 300

  @MainActor var smartFilterHeldPostsForTesting: [CachedFeedViewPost] {
    smartFilterHeldPosts
  }

  @MainActor
  @inline(__always)
  private static func samePostInstances(_ lhs: [CachedFeedViewPost], _ rhs: [CachedFeedViewPost]) -> Bool {
    guard lhs.count == rhs.count else { return false }
    for idx in lhs.indices where lhs[idx] !== rhs[idx] {
      return false
    }
    return true
  }

  private struct PublicationIdentity {
    let generation: UInt64
    let feedKey: String
    let fetchIdentifier: String
    let trendListVersion: UInt64?
  }

  @MainActor
  private func beginFeedGeneration() {
    retainedHeadID = nil
    publicationGeneration &+= 1
    generatorInfoTask?.cancel()
    generatorInfoTask = nil
    smartFilterRefreshTask?.cancel()
    smartFilterRefreshTask = nil
    smartFilterPatchTask?.cancel()
    smartFilterPatchTask = nil
    smartFilterPacingReconcileTask?.cancel()
    smartFilterPacingReconcileTask = nil
    pendingSmartFilterPatchCIDs.removeAll(keepingCapacity: true)
    isLoading = false
    isLoadingMore = false
    isBackgroundRefreshing = false
    lastRawFetchedCount = 0
  }

  @MainActor
  private func publicationIdentity(for fetch: FetchType) -> PublicationIdentity {
    PublicationIdentity(
      generation: publicationGeneration,
      feedKey: cacheKey(for: fetch.identifier),
      fetchIdentifier: fetch.identifier,
      trendListVersion: fetch.isClusterTrend
        ? appState.trendingTopicMediaStore.cachedClusterTrends(for: appState.userDID)?.version : nil
    )
  }

  @MainActor
  private func checkPublication(_ identity: PublicationIdentity) throws {
    try Task.checkCancellation()
    guard identity.generation == publicationGeneration,
      !usesCommunityPagination || !appState.isAccountSwitchSuspended,
          identity.feedKey == cacheKey(for: identity.fetchIdentifier),
          identity.fetchIdentifier == lastFeedType.identifier,
          identity.fetchIdentifier == feedManager.fetchType.identifier else {
      throw CancellationError()
    }
  }

  /// Serialization runs on the concurrent executor; SwiftData models are
  /// created only after returning to the main actor and checking ownership.
  @MainActor
  /// Every load, page, cache restore and re-filter publishes through here, so Smart Filters
  /// (Home only) apply on all of them. Hidden slices are dropped; collapsed and pending ones are flagged.
  private func prepareCachedPosts(
    _ slices: [FeedSlice],
    publication: PublicationIdentity,
    smartFilterDecisions suppliedDecisions: [String: FeedFilterDecision]? = nil
  ) async throws -> [CachedFeedViewPost] {
    try checkPublication(publication)
    let smartFilterDecisions: [String: FeedFilterDecision]
    if let suppliedDecisions {
      smartFilterDecisions = suppliedDecisions
    } else if publication.fetchIdentifier == FetchType.timeline.identifier {
      smartFilterDecisions = await smartFilterCoordinator.decisions(for: slices, accountDID: appState.userDID)
    } else {
      smartFilterDecisions = [:]
    }
    var visibleSlices: [FeedSlice] = []
    var hiddenSlices: [FeedSlice] = []
    for slice in slices {
      if case .hidden = smartFilterDecisions[slice.id] {
        hiddenSlices.append(slice)
      } else {
        visibleSlices.append(slice)
      }
    }
    if !hiddenSlices.isEmpty {
      let held = try await prepareSlices(hiddenSlices)
      try checkPublication(publication)
      holdSmartFilterHidden(
        held.map { CachedFeedViewPost(prepared: $0, feedType: publication.feedKey) },
        generation: publication.generation
      )
    }
    // Slow Down counts only what is left after every other filter, Smart Filters included.
    if let pacing = timelinePacing(for: publication) {
      visibleSlices = pacing.pace(visibleSlices, viewerDID: appState.userDID)
    }
    let prepared = try await prepareSlices(visibleSlices)
    try checkPublication(publication)
    let cachedPosts = prepared.map { preparedSlice in
      let cached = CachedFeedViewPost(prepared: preparedSlice, feedType: publication.feedKey)
      switch smartFilterDecisions[preparedSlice.slice.id] {
      case .collapsed(let ruleID):
        cached.smartFilterCollapseRuleID = ruleID.uuidString
      case .pending:
        cached.isSmartFilterPending = true
      default:
        break
      }
      return cached
    }
    return cachedPosts
  }

  /// The Slow Down ledger when it applies to this publication (Following, feeds and lists).
  @MainActor
  private func timelinePacing(for publication: PublicationIdentity) -> TimelinePacingLedger? {
    guard lastFeedType.identifier == publication.fetchIdentifier, lastFeedType.appliesTimelineAuthorChoices
    else { return nil }
    let ledger = appState.feedFilterSettings.timelinePacingLedger
    return ledger.isEmpty ? nil : ledger
  }

  @MainActor
  private func holdSmartFilterHidden(_ hidden: [CachedFeedViewPost], generation: UInt64) {
    if smartFilterHeldGeneration != generation {
      smartFilterHeldGeneration = generation
      smartFilterHeldPosts = []
    }
    let newIDs = Set(hidden.map(\.id))
    smartFilterHeldPosts.removeAll { newIDs.contains($0.id) }
    smartFilterHeldPosts.append(contentsOf: hidden)
    if smartFilterHeldPosts.count > Self.smartFilterHeldLimit {
      smartFilterHeldPosts.removeFirst(smartFilterHeldPosts.count - Self.smartFilterHeldLimit)
    }
  }

  /// The loaded timeline plus posts Smart Filters held back, newest first, for a full re-filter.
  @MainActor
  private func feedViewPostsForRefilter(generation: UInt64) -> [AppBskyFeedDefs.FeedViewPost] {
    let loaded = posts.compactMap { (try? $0.feedViewPostBox)?.value }
    guard smartFilterHeldGeneration == generation, !smartFilterHeldPosts.isEmpty else { return loaded }
    let loadedIDs = Set(posts.map(\.id))
    let held = smartFilterHeldPosts
      .filter { !loadedIDs.contains($0.id) }
      .compactMap { (try? $0.feedViewPostBox)?.value }
      .sorted { TimelineItemOwner($0).date > TimelineItemOwner($1).date }
    guard !held.isEmpty else { return loaded }
    var merged: [AppBskyFeedDefs.FeedViewPost] = []
    merged.reserveCapacity(loaded.count + held.count)
    var heldIndex = held.startIndex
    for item in loaded {
      let date = TimelineItemOwner(item).date
      while heldIndex < held.endIndex, TimelineItemOwner(held[heldIndex]).date > date {
        merged.append(held[heldIndex])
        heldIndex += 1
      }
      merged.append(item)
    }
    // Held posts older than everything loaded wait for paging to reach them.
    return merged
  }

  // Navigation state
  @MainActor var isReturningFromNavigation = false

  // Feed type tracking
  private(set) var lastFeedType: FetchType

  // MARK: - Initialization

  init(
    feedManager: FeedManager,
    appState: AppState,
    prepareSlices: @escaping @Sendable ([FeedSlice]) async throws -> [PreparedFeedSlice] = PreparedFeedSlice.prepare,
    settingsAccountContextProvider: (@MainActor () -> SettingsFeedRefreshContext?)? = nil,
    settingsReloadOverride: (@MainActor () async -> Void)? = nil,
    smartFilterCoordinator: SmartFilterCoordinator = .shared,
    smartFilterNotificationCenter: NotificationCenter = .default
  ) {
    self.prepareSlices = prepareSlices
    self.settingsAccountContextProvider = settingsAccountContextProvider
    self.settingsReloadOverride = settingsReloadOverride
    self.smartFilterCoordinator = smartFilterCoordinator
    self.smartFilterNotificationCenter = smartFilterNotificationCenter
    self.feedManager = feedManager
    self.appState = appState
    self.lastFeedType = feedManager.fetchType
    self.readingFilterSignature = ReadingLanguageFilterSignature(
      hideOtherLanguages: appState.appSettings.hideNonPreferredLanguages
        || appState.feedFilterSettings.isFilterEnabled(name: "Filter by Language"),
      preferredLanguages: appState.appSettings.contentLanguages)
    
    // Subscribe to social graph changes (mute/block/follow changes), scoped to account (P011, C10)
    let graphToken = NotificationCenter.default.addObserver(
      forName: NSNotification.Name("UserGraphChanged"),
      object: nil,
      queue: .main
    ) { [weak self] notification in
      guard let self else { return }
      let originDID = notification.userInfo?["accountDID"] as? String
      guard originDID == nil || originDID == self.appState.userDID else { return }
      Task { @MainActor [weak self] in
        await self?.handleSocialGraphChange()
      }
    }
    settingsObservers.append(graphToken)
    
    // Settings edits use a separate scoped refresh; graph/intent behavior stays independent.
    for name in ["FeedPreferencesChanged", "FeedFiltersChanged", "LanguagePreferencesChanged", "AppSettingsChanged"] {
      let token = NotificationCenter.default.addObserver(
        forName: NSNotification.Name(name), object: nil, queue: .main
      ) { [weak self] notification in
        let originDID = notification.userInfo?["accountDID"] as? String
        let preferenceType = notification.userInfo?["preferenceType"] as? String
        let isNoOp = notification.userInfo?["isNoOp"] as? Bool ?? false
        let settingsIdentity = (notification.object as? AppSettings).map(ObjectIdentifier.init)
        MainActor.assumeIsolated {
          self?.handleSettingsPreferenceChange(
            originDID: originDID,
            settingsIdentity: settingsIdentity,
            isAppSettingsChange: name == "AppSettingsChanged",
            preferenceType: preferenceType,
            isNoOp: isNoOp
          )
        }
      }
      settingsObservers.append(token)
    }

    // A policy change only re-filters the posts already loaded. The policy is local state, so unlike
    // a preference edit it does not reload the feed.
    settingsObservers.append(NotificationCenter.default.addObserver(
      forName: .moderationPolicyDidChange, object: nil, queue: .main
    ) { [weak self] notification in
      let originDID = notification.userInfo?["accountDID"] as? String
      MainActor.assumeIsolated { self?.handleModerationPolicyChange(originDID: originDID) }
    })

    // Subscribe to post visibility changes (hide/unhide) to re-filter immediately (P0)
    let visibilityToken = NotificationCenter.default.addObserver(
      forName: Notification.Name.feedPostVisibilityChanged,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        let filtered = self.applyFilters(withSettings: self.appState.feedFilterSettings)
        if !Self.samePostInstances(self.posts, filtered) { self.posts = filtered }
      }
    }
    settingsObservers.append(visibilityToken)

    // Smart Filter rule edits re-run Home's full refilter (restoring eligible held posts and pacing).
    let rulesObserver = smartFilterNotificationCenter.addObserver(
      forName: .smartFiltersDidChange,
      object: nil,
      queue: .main
    ) { [weak self] notification in
      let originDID = notification.object as? String
      MainActor.assumeIsolated {
        guard let self else { return }
        guard originDID == nil || originDID == self.appState.userDID else { return }
        self.scheduleSmartFilterRefresh()
      }
    }
    smartFilterObservers.append(rulesObserver)

    // Finished on-device classifications incrementally patch only matching loaded Home posts.
    let featuresObserver = smartFilterNotificationCenter.addObserver(
      forName: .smartFilterFeaturesDidChange,
      object: nil,
      queue: .main
    ) { [weak self] notification in
      let completedCIDs: Set<String>
      if let batch = notification.object as? Set<String> {
        completedCIDs = batch
      } else if let batch = notification.userInfo?[SmartFilterNotificationKey.completedCIDs] as? Set<String> {
        completedCIDs = batch
      } else if let single = notification.object as? String {
        completedCIDs = [single]
      } else {
        return
      }
      guard !completedCIDs.isEmpty else { return }
      MainActor.assumeIsolated {
        self?.handleSmartFilterFeaturesDidChange(completedCIDs: completedCIDs)
      }
    }
    smartFilterObservers.append(featuresObserver)
  }
  
  deinit {
    generatorInfoTask?.cancel()
    smartFilterRefreshTask?.cancel()
    smartFilterPatchTask?.cancel()
    smartFilterPacingReconcileTask?.cancel()
    // Remove all block-based NotificationCenter observers
    settingsObservers.forEach(NotificationCenter.default.removeObserver)
    for observer in smartFilterObservers {
      smartFilterNotificationCenter.removeObserver(observer)
    }
    NotificationCenter.default.removeObserver(self)
  }
  // MARK: - Feed Generator Info
  
  /// Fetch feed generator information for custom feeds through the shared single-flight cache.
  private func fetchFeedGeneratorInfo(
    for feedURI: ATProtocolURI,
    client: ATProtoClient
  ) async -> AppBskyFeedDefs.GeneratorView? {
    // Retry logic for fetching generator info
    for attempt in 1...3 {
      guard !Task.isCancelled else { return nil }
      do {
        let view = try await appState.feedGeneratorInfoCache.generator(for: feedURI, client: client)
        guard !Task.isCancelled else { return nil }
        logger.debug("Fetched feed generator info for \(feedURI.uriString()): \(view.displayName)")
        return view
      } catch FeedGeneratorFetchError.invalidResponse(let statusCode) {
        logger.warning("Failed to fetch feed generator info (attempt \(attempt)): HTTP \(statusCode)")
      } catch {
        if error.isCancellation || Task.isCancelled {
          return nil
        }
        logger.error("Error fetching feed generator info for \(feedURI.uriString()) (attempt \(attempt)): \(error.localizedDescription)")
      }

      // Wait before retrying
      if attempt < 3 {
        do {
          try await Task.sleep(nanoseconds: 500_000_000) // 500ms
        } catch {
          return nil
        }
      }
    }

    return nil
  }
  
  // MARK: - Data Restoration
  
  @MainActor
  func restorePersistedPosts(_ posts: [CachedFeedViewPost], cursor: String?) async {
    guard !lastFeedType.isClusterTrend else { return }
    guard self.posts.isEmpty else {
      logger.debug("Posts already loaded, skipping restoration")
      return
    }
    
    let settings = appState.makeFilterSettings(
      snapshot: retainedFilterPreferenceSnapshot(),
      localFilters: appState.feedFilterSettings,
      feedType: lastFeedType
    )
    let visiblePosts = filterCachedPosts(
      posts,
      settings: settings,
      hideDuplicateParents: appState.feedFilterSettings.isFilterEnabled(name: "Hide Duplicate Posts")
    )
    self.posts = visiblePosts
    markPersisted()
    // Without a cursor, loadMore reloads the head instead of appending page 1.
    publishCursor(cursor, addedPosts: !visiblePosts.isEmpty, replacing: true)
    self.restoredRowsLackCursor = cursor == nil && !posts.isEmpty
    if restoredRowsLackCursor { hasMore = true }
    
    logger.debug("Restored \(visiblePosts.count) persisted posts to FeedModel (from \(posts.count) cached)")

    // Refresh shadows for restored posts
    let feedViewPosts = visiblePosts.compactMap { (try? $0.feedViewPostBox)?.value }
    await refreshPostShadows(feedViewPosts, authoritative: false)
  }
  
  /// Applies pre-warmed feed data from account switching for smooth transition
  @MainActor
  private func applyPrewarmedData(
    _ prewarmData: [AppBskyFeedDefs.FeedViewPost],
    publication: PublicationIdentity,
    isBackgroundOperation: Bool
  ) async {
    let filterSettings = await getFilterSettings()
    let tunedPosts = await feedTuner.tune(prewarmData, filterSettings: filterSettings)
    let cachedPosts: [CachedFeedViewPost]
    do {
      cachedPosts = try await prepareCachedPosts(tunedPosts, publication: publication)
    } catch {
      guard (try? checkPublication(publication)) != nil, !error.isCancellation else { return }
      if posts.isEmpty || error.shouldShowToUser(isBackgroundOperation: isBackgroundOperation) {
        self.error = error
      }
      return
    }

    self.lastRawFetchedCount = prewarmData.count
    self.posts = cachedPosts
    self.successfulResponseFeedKey = publication.feedKey
    self.cursor = nil  // Will be set on next loadMore
    self.isLoadingMore = false
    self.hasMore = true
    self.lastRefreshTime = Date()
    
    // Refresh post shadows for pre-warmed data
    await refreshPostShadows(prewarmData, authoritative: false)
    guard (try? checkPublication(publication)) != nil else { return }

    logger.info("Applied \(cachedPosts.count) pre-warmed posts to feed from \(prewarmData.count) raw posts")
    
    // If aggressive filtering left us with too few posts, do a normal fetch
    let minPostsThreshold = 10
    if cachedPosts.count < minPostsThreshold {
      logger.warning("Only \(cachedPosts.count) posts after filtering prewarmed data - fetching more")
      
      // Keep the accepted page visible while supplementing it.
      self.isLoading = true
      
      do {
        let (fetchedPosts, newCursor) = try await feedManager.fetchFeed(fetchType: lastFeedType, cursor: nil)
        try checkPublication(publication)

        await appState.storePrefetchedFeed(fetchedPosts, cursor: newCursor, for: lastFeedType)
        
        // Process with FeedTuner
        let slices = await feedTuner.tune(fetchedPosts, filterSettings: filterSettings)
        let newPosts = try await prepareCachedPosts(slices, publication: publication)
        
        self.lastRawFetchedCount = fetchedPosts.count
        self.posts = newPosts
        self.successfulResponseFeedKey = publication.feedKey
        self.cursor = newCursor
        self.isLoading = false
        self.hasMore = newCursor != nil
        self.lastRefreshTime = Date()
        
        await refreshPostShadows(fetchedPosts)
        
        logger.info("Fetched \(newPosts.count) additional posts after insufficient prewarmed data")
      } catch {
        guard (try? checkPublication(publication)) != nil, !error.isCancellation else { return }
        logger.error("Failed to fetch additional posts after prewarming: \(error)")
        self.isLoading = false
        if posts.isEmpty || error.shouldShowToUser(isBackgroundOperation: isBackgroundOperation) {
          self.error = error
        }
        // The accepted prewarmed page remains visible on failure.
        self.posts = cachedPosts
      }
    }
  }

  // MARK: - Feed Loading

  @MainActor
  func loadFeed(
    fetch: FetchType,
    forceRefresh: Bool = true,
    strategy: FeedLoadStrategy = .fullRefresh,
    isUserInitiated: Bool = false,
    followingV2: Bool = false
  ) async {
    guard !Task.isCancelled else { return }
    let isBackgroundOperation = (strategy == .backgroundRefresh) && !isUserInitiated
    if lastFeedType != fetch {
      beginFeedGeneration()
      successfulResponseFeedKey = nil
    }
    self.lastFeedType = fetch
    feedManager.updateFetchType(fetch)
    if isLoading || (strategy == .loadIfNeeded && !posts.isEmpty) {
      return
    }

    beginFeedGeneration()
    let publication = publicationIdentity(for: fetch)
    defer {
      if publication.generation == publicationGeneration {
        isLoading = false
        isBackgroundRefreshing = false
      }
    }

    // Loading includes generator metadata and prewarmed-page preparation.
    if strategy == .backgroundRefresh {
      isBackgroundRefreshing = true
    } else {
      isLoading = true
    }
    error = nil

    let anchoredFollowing = followingV2 && fetch == .timeline
    let keepPlace =
      (strategy == .keepPlace && fetch.supportsReadingPosition)
      || (anchoredFollowing && strategy == .backgroundRefresh)
    // Check for pre-warmed data from account switch
    if case .timeline = fetch, let prewarmData = appState.prewarmingFeedData, forceRefresh,
      !keepPlace || posts.isEmpty
    {
      refreshBoundary = nil
      logger.info("Using pre-warmed feed data for smooth account transition")
      await applyPrewarmedData(
        prewarmData,
        publication: publication,
        isBackgroundOperation: isBackgroundOperation
      )
      guard (try? checkPublication(publication)) != nil else { return }
      appState.prewarmingFeedData = nil  // Clear after use
      return
    }

    // Resolve whether a custom feed's generator accepts feedback. A fresh cached
    // answer applies immediately; on a cache miss, fetch concurrently so posts
    // load without waiting on metadata and cells reconfigure reactively on arrival.
    // Gateway-routed localized cluster trend feeds (`did:web:intel.catbird.blue/app.bsky.feed.generator/trend-*`)
    // are not public Bluesky feed generators, so skip `getFeedGenerator`.
    if case .feed(let generatorUri) = fetch {
      let feedURI = generatorUri.uriString()
      if ClusterTrendItem.parseTrendFeedURI(feedURI) != nil {
        generatorInteractionInfo = nil
      } else if let cached = appState.feedGeneratorInfoCache.info(for: feedURI) {
        if generatorInteractionInfo != cached {
          generatorInteractionInfo = cached
        }
      } else {
        if generatorInteractionInfo?.feedURI != feedURI {
          generatorInteractionInfo = nil
        }
        if let client = appState.atProtoClient {
          generatorInfoTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let generatorInfo = await self.fetchFeedGeneratorInfo(for: generatorUri, client: client)
            guard (try? self.checkPublication(publication)) != nil else { return }
            if let generatorInfo {
              let stored =
                self.appState.feedGeneratorInfoCache.info(for: feedURI)
                ?? self.appState.feedGeneratorInfoCache.store(generatorInfo, forFeedURI: feedURI)
              if self.generatorInteractionInfo != stored {
                self.generatorInteractionInfo = stored
              }
            } else if self.generatorInteractionInfo?.feedURI != feedURI {
              self.logger.warning("No feed generator info for \(feedURI); feedback stays off")
              self.generatorInteractionInfo = nil
            }
          }
        }
      }
    } else if generatorInteractionInfo != nil {
      generatorInteractionInfo = nil
    }

    guard appState.atProtoClient != nil else {
      logger.warning("🔥 FEED MODEL: No AT Proto client available - cannot load feed data for \(fetch.identifier)")
      error = FeedError.clientNotAvailable
      if strategy == .backgroundRefresh {
        isBackgroundRefreshing = false
      } else {
        isLoading = false
      }
      return
    }

    do {
      // Flush any queued seen/feedback events for this feed before fetching a refreshed
      // custom feed so the feed generator immediately excludes just-seen posts.
      if forceRefresh, case .feed(let generatorUri) = fetch {
        await appState.feedFeedbackManager.flushInteractions(forFeedURI: generatorUri.uriString())
        try checkPublication(publication)
      }
      let since =
        keepPlace
          && !restoredRowsLackCursor && refreshBoundary?.feedKey == publication.feedKey
          && refreshBoundary?.firstID == posts.first?.id ? refreshBoundary?.cursor : nil
      let page = try await feedManager.fetchPage(
        fetchType: fetch, cursor: nil, since: since,
        limit: anchoredFollowing && since != nil ? FollowingRefreshPolicy.prependLimit : 50
      )
      let (fetchedPosts, newCursor) = (page.posts, page.continuation(since: since))
      try checkPublication(publication)

      // A delta is not a complete first page for a subsequent launch.
      if since == nil, !fetch.isClusterTrend {
        await appState.storePrefetchedFeed(fetchedPosts, cursor: newCursor, for: fetch)
      }

      // Process posts using FeedTuner (following React Native pattern)
      logger.debug("🔍 About to call feedTuner.tune() with \(fetchedPosts.count) posts")
      let filterSettings = await getFilterSettings(for: fetch)
      let slices = await feedTuner.tune(fetchedPosts, filterSettings: filterSettings)
      logger.debug("🔍 FeedTuner returned \(slices.count) slices")
      let newPosts = try await prepareCachedPosts(slices, publication: publication)

      self.lastRefreshTime = Date()
      self.lastRawFetchedCount = fetchedPosts.count
      self.successfulResponseFeedKey = publication.feedKey

      var didReplacePosts = true
      var publishedFetchedPosts = fetchedPosts
      let mergeOnRefresh = strategy == .backgroundRefresh && !restoredRowsLackCursor
      if !fetch.isClusterTrend, !posts.isEmpty, keepPlace || mergeOnRefresh {
        if keepPlace || forceRefresh || FeedHeadMerge.isSignificant(fresh: newPosts, existing: posts) {
          let tracksGaps = fetch.isChronological || keepPlace
          let head = try await connectRefreshedHead(
            newPosts, cursor: newCursor, since: since,
            tracksGaps: tracksGaps && !(anchoredFollowing && since != nil && !newPosts.isEmpty),
            publication: publication)
          publishedFetchedPosts += head.fetchedPosts
          let merge = FeedHeadMerge.merge(
            fresh: head.posts, freshCursor: head.cursor, above: posts,
            gaps: headGaps, tracksGaps: tracksGaps, since: since)
          // A truncated cache or prewarmed page has no usable tail cursor.
          // Continue from the overlapping server page and let pagination deduplicate.
          if cursor == nil && hasMore {
            publishCursor(head.cursor, addedPosts: !head.posts.isEmpty, replacing: true)
            restoredRowsLackCursor = false
          }
          retainedHeadID = posts.first?.id
          posts = merge.posts
          headGaps = merge.gaps
        } else {
          didReplacePosts = false
        }
      } else {
        self.posts = newPosts
        self.headGaps = []
        publishCursor(newCursor, addedPosts: !newPosts.isEmpty, replacing: true)
        self.restoredRowsLackCursor = false
      }

      if didReplacePosts {
        if fetch.supportsReadingPosition, let start = page.startCursor, let firstID = posts.first?.id {
          refreshBoundary = RefreshBoundary(feedKey: publication.feedKey, firstID: firstID, cursor: start)
        } else if since == nil || !fetchedPosts.isEmpty {
          refreshBoundary = nil
        }
      }

      logger.debug("🔍 loadFeed completed - loaded \(self.posts.count) posts, cursor: \(newCursor ?? "nil"), hasMore: \(self.hasMore)")

      // The filtered page is published above; persistence, shadow hydration and
      // widget updates follow without holding the caller's refresh open.
      schedulePostPublicationWork(
        postsToPersist: didReplacePosts ? self.posts : nil,
        cursor: self.cursor,
        fetchedPosts: publishedFetchedPosts,
        widgetPosts: since == nil ? newPosts : Array(posts.prefix(50)),
        fetch: fetch,
        publication: publication
      )
    } catch {
      // Use standardized error handling
      error.logError(context: "Feed load for \(fetch.identifier)", operation: "loadFeed")
      
      // An empty feed must expose a failed first page, including transient errors.
      guard (try? checkPublication(publication)) != nil, !error.isCancellation else { return }
      if withdrawMissingTrend(error, publication: publication) { return }
      if posts.isEmpty || error.shouldShowToUser(isBackgroundOperation: isBackgroundOperation) {
        self.error = error
      }
    }

  }

  /// Persists a published first page and hydrates its shadows and widget data.
  /// Runs after the page is visible; each run waits for the previous one so
  /// cache writes land in publication order.
  @MainActor
  private func schedulePostPublicationWork(
    postsToPersist: [CachedFeedViewPost]?,
    cursor: String?,
    fetchedPosts: [AppBskyFeedDefs.FeedViewPost],
    widgetPosts: [CachedFeedViewPost],
    fetch: FetchType,
    publication: PublicationIdentity
  ) {
    let capturedRevision = contentRevision
    let recordsToPersist = fetch.isClusterTrend ? nil : postsToPersist?.map { $0.asRecord() }
    let previousWork = postPublicationWork
    postPublicationWork = Task { @MainActor [weak self] in
      await previousWork?.value
      if let recordsToPersist {
        await PersistentFeedStateManager.shared.saveFeedRecords(
          recordsToPersist,
          for: publication.feedKey,
          cursor: cursor
        )
        if let self {
          self.lastPersistedRevision = max(self.lastPersistedRevision, capturedRevision)
        }
      }
      guard let self, (try? self.checkPublication(publication)) != nil else { return }
      await self.refreshPostShadows(fetchedPosts)
      guard !fetch.isClusterTrend, (try? self.checkPublication(publication)) != nil else { return }
      FeedWidgetDataProvider.shared.updateWidgetData(from: widgetPosts, feedType: fetch)
    }
  }

  @MainActor
  func setCachedFeed(_ cachedPosts: [AppBskyFeedDefs.FeedViewPost], cursor: String?) async {
    guard !Task.isCancelled, !lastFeedType.isClusterTrend else { return }
    beginFeedGeneration()
    refreshBoundary = nil
    let publication = publicationIdentity(for: lastFeedType)
    let filterSettings = await getFilterSettings()
    let slices = await feedTuner.tune(cachedPosts, filterSettings: filterSettings)
    guard let prepared = try? await prepareCachedPosts(slices, publication: publication) else { return }
    self.lastRawFetchedCount = cachedPosts.count
    self.posts = prepared
    publishCursor(cursor, addedPosts: !prepared.isEmpty, replacing: true)
    FeedWidgetDataProvider.shared.updateWidgetData(from: self.posts, feedType: lastFeedType)
  }

  @MainActor
  func loadMore() async {
    guard !Task.isCancelled else { return }
    guard !isLoading && !isLoadingMore && hasMore else {
        logger.debug("🔍 loadMore skipped - isLoading: \(self.isLoading), isLoadingMore: \(self.isLoadingMore), hasMore: \(self.hasMore), cursor: \(self.cursor ?? "nil")")
      return
    }
    if restoredRowsLackCursor {
      // A nil cursor would fetch page 1 and append it below older restored rows.
      loadMoreError = nil
      await loadFeed(
        fetch: lastFeedType,
        forceRefresh: true,
        strategy: .backgroundRefresh,
        isUserInitiated: true
      )
      if !Task.isCancelled, let error = self.error {
        self.loadMoreError = error
      }
      return
    }

    guard canContinuePagination else { return }
    let publication = publicationIdentity(for: feedManager.fetchType)
    defer {
      if publication.generation == publicationGeneration { isLoadingMore = false }
    }
    isLoadingMore = true
    loadMoreError = nil
      logger.debug("🔍 Starting loadMore with cursor: \(self.cursor ?? "nil")")

    guard appState.atProtoClient != nil else {
      logger.warning("🔥 No AT Proto client available for loadMore")
      if usesCommunityPagination { loadMoreError = FeedError.clientNotAvailable }
      isLoadingMore = false
      return
    }

    let fetchType = feedManager.fetchType

    do {
      let (fetchedPosts, newCursor) = try await feedManager.fetchFeed(
        fetchType: fetchType,
        cursor: cursor
      )

      try checkPublication(publication)
      // Process new posts using FeedTuner
      let filterSettings = await getFilterSettings(for: fetchType)
      let newSlices = await feedTuner.tune(fetchedPosts, filterSettings: filterSettings)
      let newCachedPosts = try await prepareCachedPosts(newSlices, publication: publication)
      let existingIds = Set(posts.map { $0.id })
      let uniqueNewPosts = newCachedPosts.filter { !existingIds.contains($0.id) }

      self.lastRawFetchedCount = max(self.lastRawFetchedCount, fetchedPosts.count)
      self.posts.append(contentsOf: uniqueNewPosts)
      publishCursor(newCursor, addedPosts: !uniqueNewPosts.isEmpty, replacing: false)
      // Release isLoadingMore immediately after appending/publishing (P055)
      if publication.generation == publicationGeneration {
        isLoadingMore = false
      }

      try checkPublication(publication)
      logger.debug("🔍 loadMore completed - added \(uniqueNewPosts.count) posts, newCursor: \(newCursor ?? "nil"), hasMore: \(self.hasMore)")

      scheduleLoadMorePostPublicationWork(
        newPostsToPersist: uniqueNewPosts,
        cursor: cursor,
        fetchedPosts: fetchedPosts,
        publication: publication
      )
    } catch {
      handlePaginationError(error, for: fetchType, publication: publication)
    }
  }

  @MainActor private var canContinuePagination: Bool {
    guard usesCommunityPagination else { return true }
    return !isBackgroundRefreshing && !appState.isAccountSwitchSuspended
      && pageOwner == cacheKey(for: lastFeedType.identifier) && cursor != nil
  }

  /// Called only after the request passes the account and generation checks.
  /// A removed trend must retry from the first page, even after a failed continuation.
  @MainActor
  private func withdrawMissingTrend(_ error: Error, publication: PublicationIdentity) -> Bool {
    guard error is ClusterTrendNotFoundError, lastFeedType.isClusterTrend else { return false }
    TrendingFeedContent.withdrawTrend(for: lastFeedType, version: publication.trendListVersion, appState: appState)
    beginFeedGeneration()
    successfulResponseFeedKey = nil
    headGaps = []
    refreshBoundary = nil
    publishCursor(nil, addedPosts: false, replacing: true)
    self.error = error
    posts = []
    return true
  }

  @MainActor
  private func handlePaginationError(_ error: Error, for fetchType: FetchType, publication: PublicationIdentity) {
    error.logError(context: "Load more for \(fetchType.identifier)", operation: "loadMore")
    guard (try? checkPublication(publication)) != nil, !error.isCancellation else { return }
    if withdrawMissingTrend(error, publication: publication) { return }
    if usesCommunityPagination {
      // Keep the first page successful so an empty-screen retry continues
      // at this cursor instead of reloading the head.
      loadMoreError = error
    } else if error.shouldShowToUser(isBackgroundOperation: false) {
      self.error = error
      self.loadMoreError = error
    }
  }

  // MARK: - Head Gaps

  /// Pages back from a refreshed chronological head until it reaches the rows
  /// already loaded, so the refresh publishes one contiguous list in a single
  /// update while the reader's row keeps its place. Stops after
  /// `FeedHeadMerge.maxConnectingPages`; the rest stays a gap.
  @MainActor
  private func connectRefreshedHead(
    _ fresh: [CachedFeedViewPost], cursor freshCursor: String?, since: String?,
    tracksGaps: Bool, publication: PublicationIdentity
  ) async throws -> (posts: [CachedFeedViewPost], cursor: String?, fetchedPosts: [AppBskyFeedDefs.FeedViewPost]) {
    let fetch = lastFeedType
    var head = fresh
    var headCursor = freshCursor
    var fetched: [AppBskyFeedDefs.FeedViewPost] = []
    guard tracksGaps else { return (head, headCursor, fetched) }
    for _ in 0..<FeedHeadMerge.maxConnectingPages {
      guard let cursor = headCursor, !FeedHeadMerge.overlaps(head, posts) else { break }
      let response = try await feedManager.fetchPage(fetchType: fetch, cursor: cursor, since: since)
      let pagePosts = response.posts
      let pageCursor = response.continuation(since: since)
      try checkPublication(publication)
      let filterSettings = await getFilterSettings(for: fetch)
      let slices = await feedTuner.tune(pagePosts, filterSettings: filterSettings)
      let page = try await prepareCachedPosts(slices, publication: publication)
      let headIDs = Set(head.map(\.id))
      head += page.filter { !headIDs.contains($0.id) }
      headCursor = pageCursor
      fetched += pagePosts
    }
    return (head, headCursor, fetched)
  }

  @MainActor
  private func headGap(near postID: String) -> FeedHeadGap? {
    guard !headGaps.isEmpty else { return nil }
    if cachedGapIndex == nil {
      cachedGapIndex = FeedHeadMerge.indexByID(for: posts)
    }
    return FeedHeadMerge.gap(near: postID, in: posts, gaps: headGaps, indexByID: cachedGapIndex)
  }

  /// Whether a gap is close enough to `postID` that showing it should fill the gap.
  @MainActor
  func hasHeadGap(near postID: String) -> Bool {
    !isFillingHeadGap && headGap(near: postID) != nil
  }

  /// Loads one page of the posts missing between a refreshed head and the rows
  /// the reader kept, and inserts them where they belong.
  @MainActor
  func fillHeadGap(near postID: String) async {
    guard !Task.isCancelled, !isFillingHeadGap, !isLoading,
      let gap = headGap(near: postID) else { return }
    let fetchType = feedManager.fetchType
    let publication = publicationIdentity(for: fetchType)
    isFillingHeadGap = true
    defer { isFillingHeadGap = false }

    do {
      let response = try await feedManager.fetchPage(
        fetchType: fetchType, cursor: gap.cursor, since: gap.since)
      let pagePosts = response.posts
      let pageCursor = response.continuation(since: gap.since)
      try checkPublication(publication)
      let filterSettings = await getFilterSettings(for: fetchType)
      let slices = await feedTuner.tune(pagePosts, filterSettings: filterSettings)
      let page = try await prepareCachedPosts(slices, publication: publication)
      try checkPublication(publication)

      let fill = FeedHeadMerge.fill(gap, with: page, pageCursor: pageCursor, in: posts)
      var remainingGaps = headGaps.filter { $0 != gap }
      if let remaining = fill.remainingGap { remainingGaps.insert(remaining, at: 0) }
      posts = fill.posts
      headGaps = remainingGaps.filter { $0.insertionIndex(in: fill.posts) != nil }
      logger.debug("Filled head gap from a \(page.count)-row page; gap closed: \(fill.remainingGap == nil)")

      schedulePostPublicationWork(
        postsToPersist: posts, cursor: cursor, fetchedPosts: pagePosts,
        widgetPosts: posts, fetch: fetchType, publication: publication)
    } catch {
      error.logError(context: "Head gap fill for \(fetchType.identifier)", operation: "fillHeadGap")
    }
  }

  @MainActor
  private func scheduleLoadMorePostPublicationWork(
    newPostsToPersist: [CachedFeedViewPost],
    cursor: String?,
    fetchedPosts: [AppBskyFeedDefs.FeedViewPost],
    publication: PublicationIdentity
  ) {
    let capturedRevision = contentRevision
    let newRecordsToPersist = lastFeedType.isClusterTrend ? [] : newPostsToPersist.map { $0.asRecord() }
    let previousWork = postPublicationWork
    postPublicationWork = Task { @MainActor [weak self] in
      await previousWork?.value
      if !newRecordsToPersist.isEmpty {
        await PersistentFeedStateManager.shared.appendFeedRecords(
          newRecordsToPersist,
          for: publication.feedKey,
          cursor: cursor
        )
        if let self {
          self.lastPersistedRevision = max(self.lastPersistedRevision, capturedRevision)
        }
      }
      guard let self, (try? self.checkPublication(publication)) != nil else { return }
      await self.refreshPostShadows(fetchedPosts)
    }
  }

  func prefetchNextPage() async {
    let cursorValue = await MainActor.run { cursor }
    let shouldPrefetch = await MainActor.run { hasMore && !isLoadingMore && !isLoading }

    guard let cursor = cursorValue, shouldPrefetch else { return }

    let fetchType = feedManager.fetchType

    do {
      let (fetchedPosts, _) = try await feedManager.fetchFeed(
        fetchType: fetchType,
        cursor: cursor
      )
      await refreshPostShadows(fetchedPosts)
    } catch {
      // Ignore prefetch errors
    }
  }

  /// Hydrate post shadows in a single batched actor hop (zero per-post TaskGroup churn).
  ///
  /// - Parameter authoritative: Pass `true` only for pages just fetched from the
  ///   network. Restored or prewarmed pages may predate an interaction the shadow
  ///   already holds, so they must not be allowed to clear it.
  private func refreshPostShadows(_ posts: [AppBskyFeedDefs.FeedViewPost], authoritative: Bool = true) async {
    guard !posts.isEmpty else { return }
    let postsToDonate = posts.map(\.post)
    let viewerDID = appState.userDID
    Task(priority: .utility) {
      await SpotlightEntityDonator.shared.donateFeed(posts: postsToDonate, viewerDID: viewerDID)
    }

    await appState.postShadowManager.batchHydrateFromServer(posts, authoritative: authoritative)

    // Every fetched page funnels through this method regardless of load
    // path (initial load, load-more, prefetch, prewarm, restore), making it
    // the single seam to batch-warm blocked-author identity for this page's
    // threadgate-hidden reply parents/roots — mirrors the per-thread-page
    // prefetch in UIKitThreadView.processThreadData().
    prefetchBlockedAuthors(from: posts)
  }

  /// Collects blocked-author DIDs from `.appBskyFeedDefsBlockedPost` reply
  /// parents/roots in a fetched feed page and fires ONE hydrator prefetch,
  /// so blocked-reply tombstone cards can render handles/avatars without a
  /// per-card fetch stampede. Per-card hydration already coalesces within
  /// 100ms, so this is a purely additive optimization — safe to no-op.
  private func prefetchBlockedAuthors(from posts: [AppBskyFeedDefs.FeedViewPost]) {
    var blockedDids: [String] = []
    for post in posts {
      if case .appBskyFeedDefsBlockedPost(let blocked) = post.reply?.parent {
        blockedDids.append(blocked.author.did.didString())
      }
      if case .appBskyFeedDefsBlockedPost(let blocked) = post.reply?.root {
        blockedDids.append(blocked.author.did.didString())
      }
    }
    guard !blockedDids.isEmpty else { return }
    Task { await appState.blockedAuthorHydrator?.prefetch(dids: blockedDids) }
  }

  @MainActor
  func shouldRefreshFeed(minInterval: TimeInterval = 300) -> Bool {
    return Date().timeIntervalSince(lastRefreshTime) > minInterval
  }

  @MainActor
  func refreshIfNeeded(fetch: FetchType, minInterval: TimeInterval = 300) async -> Bool {
    if shouldRefreshFeed(minInterval: minInterval) {
      await loadFeed(
        fetch: fetch,
        forceRefresh: false,
        strategy: FeedLoadStrategy.backgroundRefresh
      )
      return true
    }
    return false
  }

  // MARK: - Public Loading State Management
  
  @MainActor
  func markAsNeedingInitialLoad() {
    isLoading = true
  }

  // MARK: - Helper Methods for MainActor properties

  @MainActor
  private func setLastFeedType(_ type: FetchType) {
    lastFeedType = type
  }

  @MainActor
  private func setIsLoading(_ value: Bool) {
    isLoading = value
  }

  @MainActor
  private func setIsLoadingMore(_ value: Bool) {
    isLoadingMore = value
  }

  @MainActor
  private func setIsBackgroundRefreshing(_ value: Bool) {
    isBackgroundRefreshing = value
  }

  @MainActor
  func currentCursor() -> String? {
    cursor
  }

  @MainActor
  private func setError(_ error: Error?) {
    self.error = error
  }

  @MainActor
  private func setCursor(_ cursor: String?) {
    self.cursor = cursor
  }

  @MainActor
  private func setHasMore(_ value: Bool) {
    hasMore = value
  }

  @MainActor
  private func setLastRefreshTime(_ time: Date) {
    lastRefreshTime = time
  }

  @MainActor
  private func appendPosts(_ newPosts: [CachedFeedViewPost]) {
    posts.append(contentsOf: newPosts)
  }

  /// Returns true when the fresh page replaced every row, so its cursor now
  /// continues the list; a merged or skipped refresh keeps the tail cursor.
  @MainActor
  private func updatePosts(
    _ filteredPosts: [CachedFeedViewPost], strategy: FeedLoadStrategy, forceRefresh: Bool
  ) -> Bool {
    if strategy == .backgroundRefresh && !posts.isEmpty && !lastFeedType.isClusterTrend {
      if forceRefresh || FeedHeadMerge.isSignificant(fresh: filteredPosts, existing: posts) {
        // This path does not page toward the retained rows, so it records no gap.
        posts = FeedHeadMerge.merge(
          fresh: filteredPosts, freshCursor: nil, above: posts, gaps: headGaps, tracksGaps: false
        ).posts
      }
      return false
    }
    posts = filteredPosts
    headGaps = []
    return true
  }

  // MARK: - Feed Filtering Extensions

  // Helper function to deduplicate posts
  @MainActor
  private func deduplicatePosts(_ postsToFilter: [CachedFeedViewPost]) -> [CachedFeedViewPost] {
    guard postsToFilter.count > 1 else { return postsToFilter }
    var parentPostURIs = Set<String>()

    // First pass: collect all parent post URIs
    for cachedPost in postsToFilter {
      guard let box = try? cachedPost.feedViewPostBox,
            let reply = box.value.reply,
            case .appBskyFeedDefsPostView(let parentView) = reply.parent else { continue }
      parentPostURIs.insert(parentView.uri.uriString())
    }
    guard !parentPostURIs.isEmpty else { return postsToFilter }

    // Second pass: filter out standalone posts that are also parents in replies
    var result: [CachedFeedViewPost] = []
    result.reserveCapacity(postsToFilter.count)
    for cachedPost in postsToFilter {
      guard let box = try? cachedPost.feedViewPostBox else { continue }
      if box.value.reply == nil, let postURI = cachedPost.postURIString, parentPostURIs.contains(postURI) {
        continue
      }
      result.append(cachedPost)
    }
    return result
  }

  /// Keep the feed generator context and ordering while replacing the old CID across
  /// top-level posts, nested reply parents/roots, and thread slice items.
  @MainActor
  private func applyConfirmedEdit(_ updated: AppBskyFeedDefs.PostView) {
    guard updated.author.did.didString() == appState.userDID else { return }
    var refreshed = posts
    var changed = false
    for (index, cached) in posts.enumerated() {
      guard let replacement = cached.applyingPostEdit(updated) else { continue }
      refreshed[index] = replacement
      changed = true
    }
    if changed {
      posts = applyFilters(withSettings: appState.feedFilterSettings, candidates: refreshed)
    }
  }

  // Filter the current posts and return filtered posts, applying deduplication if active
  @MainActor
  func applyFilters(withSettings filterSettings: FeedFilterSettings) -> [CachedFeedViewPost] {
    applyFilters(withSettings: filterSettings, candidates: posts)
  }

  @MainActor
  private func applyFilters(withSettings filterSettings: FeedFilterSettings, candidates: [CachedFeedViewPost])
    -> [CachedFeedViewPost]
  {
    let settings = appState.makeFilterSettings(
      snapshot: retainedFilterPreferenceSnapshot(),
      localFilters: filterSettings,
      feedType: lastFeedType
    )
    return filterCachedPosts(
      candidates, settings: settings,
      hideDuplicateParents: filterSettings.isFilterEnabled(name: "Hide Duplicate Posts"))
  }

  /// The same immutable predicate is used by ordinary and cached feed entries.
  @MainActor
  private func filterCachedPosts(_ candidates: [CachedFeedViewPost], settings: FeedTunerSettings,
                                hideDuplicateParents: Bool) -> [CachedFeedViewPost] {
    guard !candidates.isEmpty else { return [] }
    var visible: [CachedFeedViewPost] = []
    visible.reserveCapacity(candidates.count)
    for cached in candidates {
      guard let box = try? cached.feedViewPostBox else { continue }
      if contentFilterService.shouldShowFeedViewPost(box.value, settings: settings) {
        visible.append(cached)
      }
    }
    return hideDuplicateParents ? deduplicatePosts(visible) : visible
  }

  // Process and filter posts when loading, applying deduplication if active
  @MainActor
  func processAndFilterPosts(
    fetchedPosts: [AppBskyFeedDefs.FeedViewPost],
    newCursor: String?,
    filterSettings: FeedFilterSettings,
    feedType: FetchType
  ) async throws -> [CachedFeedViewPost] {
    let publication = publicationIdentity(for: feedType)
    // First process posts using FeedTuner (following React Native pattern)
    logger.debug("🔍 processAndFilterPosts: About to call feedTuner.tune() with \(fetchedPosts.count) posts")
    let tunerSettings = await getFilterSettings(for: feedType)
    let slices = await feedTuner.tune(fetchedPosts, filterSettings: tunerSettings)
    logger.debug("🔍 processAndFilterPosts: FeedTuner returned \(slices.count) slices")

    // Smart Filters (Home only) are applied inside prepareCachedPosts.
    let newCachedPosts = try await prepareCachedPosts(slices, publication: publication)

    return newCachedPosts
  }

  // Enhanced loadFeed method with filtering capabilities
  @MainActor
  func loadFeedWithFiltering(
    fetch: FetchType,
    forceRefresh: Bool = true,
    strategy: FeedLoadStrategy = .fullRefresh,
    filterSettings: FeedFilterSettings
  ) async {
    guard !Task.isCancelled else { return }
    // Update feed type
    if lastFeedType != fetch {
      beginFeedGeneration()
      successfulResponseFeedKey = nil
    }
    lastFeedType = fetch
    feedManager.updateFetchType(fetch)

    // Check if we should skip loading
    if isLoading || (strategy == .loadIfNeeded && !posts.isEmpty) {
      return
    }

    beginFeedGeneration()
    let publication = publicationIdentity(for: fetch)
    defer {
      if publication.generation == publicationGeneration {
        if strategy == .backgroundRefresh {
          isBackgroundRefreshing = false
        } else {
          isLoading = false
        }
      }
    }

    // Set loading state
    if strategy == .backgroundRefresh {
      isBackgroundRefreshing = true
    } else {
      isLoading = true
    }

    // Reset error state
    error = nil

    // Check for client availability
    guard appState.atProtoClient != nil else {
      logger.warning("🔥 FEED MODEL: No AT Proto client available - cannot load feed data for \(fetch.identifier)")
      error = FeedError.clientNotAvailable
      if strategy == .backgroundRefresh {
        isBackgroundRefreshing = false
      } else {
        isLoading = false
      }
      return
    }

    do {
      // Fetch posts
      let (fetchedPosts, newCursor) = try await feedManager.fetchFeed(fetchType: fetch, cursor: nil)
      try checkPublication(publication)

      if !fetch.isClusterTrend {
        await appState.storePrefetchedFeed(fetchedPosts, cursor: newCursor, for: fetch)
      }

      // Process and filter posts (this now includes deduplication logic)
      let filteredPosts = try await processAndFilterPosts(
        fetchedPosts: fetchedPosts,
        newCursor: newCursor,
        filterSettings: filterSettings,
        feedType: fetch
      )
      try checkPublication(publication)

      // Update posts list
      let replacedAllRows = updatePosts(filteredPosts, strategy: strategy, forceRefresh: forceRefresh)
      self.lastRawFetchedCount = fetchedPosts.count
      successfulResponseFeedKey = publication.feedKey

      if replacedAllRows {
        publishCursor(newCursor, addedPosts: !filteredPosts.isEmpty, replacing: true)
      }
      lastRefreshTime = Date()

      // Update shadows
      await refreshPostShadows(fetchedPosts)
    } catch {
      guard (try? checkPublication(publication)) != nil, !error.isCancellation,
        !withdrawMissingTrend(error, publication: publication)
      else { return }
      self.error = error
    }

  }

  // Enhanced loadMore method with filtering capabilities
  @MainActor
  func loadMoreWithFiltering(filterSettings: FeedFilterSettings) async {
    if usesCommunityPagination {
      await loadMore()
      return
    }
    guard !Task.isCancelled else { return }
    // Check if we can load more
    guard !isLoading && !isLoadingMore && hasMore && cursor != nil else {
      return
    }

    let publication = publicationIdentity(for: feedManager.fetchType)
    defer {
      if publication.generation == publicationGeneration { isLoadingMore = false }
    }
    // Set loading state
    isLoadingMore = true

    // Check for client availability
    guard appState.atProtoClient != nil else {
      isLoadingMore = false
      return
    }

    // Get current fetch type
    let fetchType = feedManager.fetchType

    do {
      // Get current cursor
      let currentCursor = cursor

      // Fetch more posts
      let (fetchedPosts, newCursor) = try await feedManager.fetchFeed(
        fetchType: fetchType,
        cursor: currentCursor
      )
      try checkPublication(publication)

      // Process and filter posts (this now includes deduplication logic)
      let filteredNewPosts = try await processAndFilterPosts(
        fetchedPosts: fetchedPosts,
        newCursor: newCursor,
        filterSettings: filterSettings,
        feedType: fetchType
      )
      try checkPublication(publication)

      // Filter out duplicates based on ID before appending
      let existingIds = Set(posts.map { $0.id })
      let uniqueNewPosts = filteredNewPosts.filter { !existingIds.contains($0.id) }

      // Append unique posts
      self.lastRawFetchedCount = max(self.lastRawFetchedCount, fetchedPosts.count)
      posts.append(contentsOf: uniqueNewPosts)

      // Update pagination state
      cursor = newCursor
      hasMore = newCursor != nil

      // Update shadows
      await refreshPostShadows(fetchedPosts)
    } catch {
      if publication.generation == publicationGeneration, !Task.isCancelled, !error.isCancellation {
        self.error = error
      }
    }

  }
  
  // MARK: - State Invalidation Handling
  
  /// Handle state invalidation events from the central event bus
  func handleStateInvalidation(_ event: StateInvalidationEvent) async {
      logger.debug("Handling state invalidation event: \(String(describing: event))")
    
    switch event {
    case .postCreated(let post):
      // Add new post optimistically to timeline feeds
      if lastFeedType == .timeline {
        await addPostOptimistically(post)
      }

    case .postEdited(let updated):
      applyConfirmedEdit(updated)
      
    case .replyCreated(_, let parentUri):
      // For timeline feeds, we might want to show the reply
      if lastFeedType == .timeline {
        // Check if the parent post is visible in the current feed without copying 7.5 KB structs
        let parentVisible = await MainActor.run {
          posts.contains { $0.postURIString == parentUri }
        }
        
        if parentVisible {
          // If parent is visible, refresh to show the reply in context
          await refreshFeedAfterEvent()
        }
        // Otherwise, ignore - the reply will appear when timeline refreshes naturally
      }
      
    case .accountSwitched:
      // Clear and reload feed when account is switched
      await clearAndReloadFeed()
      
    case .authenticationCompleted:
      // Authentication completed - reload feed if it's empty
        Task { @MainActor in

        if posts.isEmpty {
                await clearAndReloadFeed()
            }
      }
      
    case .feedUpdated(let fetchType):
      // Refresh if this is the same feed type
      if lastFeedType.identifier == fetchType.identifier {
        await refreshFeedAfterEvent()
      }
      
    case .profileUpdated:
      // Refresh if this is a profile feed
      if case .author = lastFeedType {
        await refreshFeedAfterEvent()
      }
      
    case .threadUpdated:
      // Thread updates don't typically affect feed views
      break
      
    case .chatMessageReceived, .notificationsUpdated:
      // These don't affect feed content
      break
      
    case .postLiked, .postUnliked, .postReposted, .postUnreposted:
      // These are handled by PostShadowManager, no feed refresh needed
      break
    case .feedListChanged:
      // Feed list changes don't affect individual feed content,
      // this is handled at the feeds management level
      break
    case .mlsConversationListChanged:
      // MLS conversation list changes don't affect feed content
      break
    }
  }
  
  /// Refresh the feed in response to a state invalidation event
  @MainActor
  private func refreshFeedAfterEvent() async {
    // Only refresh if we're not already loading
    guard !isLoading && !isLoadingMore else {
      return
    }
    
    // Use background refresh to avoid disrupting the user if we have posts,
    // otherwise do a full refresh to populate empty feed
    let strategy: FeedLoadStrategy = posts.isEmpty ? .fullRefresh : .backgroundRefresh
    await loadFeed(fetch: lastFeedType, forceRefresh: true, strategy: strategy)
  }
  
  /// Clear the current feed and reload it completely
  @MainActor
  private func clearAndReloadFeed() async {
    beginFeedGeneration()
    successfulResponseFeedKey = nil
    // Clear current posts
    posts.removeAll()
    publishCursor(nil, addedPosts: false, replacing: true)
    restoredRowsLackCursor = false
    hasMore = true
    error = nil
    
    // Reload the feed
    await loadFeed(fetch: lastFeedType, forceRefresh: true, strategy: .fullRefresh)
  }
  
  /// Add a new post optimistically to the feed
  @MainActor
  private func addPostOptimistically(_ post: AppBskyFeedDefs.PostView) async {
    logger.info("Adding post optimistically to feed: \(post.uri.uriString())")
    
    // Create a FeedViewPost wrapper
    let feedViewPost = AppBskyFeedDefs.FeedViewPost(
      post: post,
      reply: nil,
      reason: nil,
      feedContext: nil,
      reqId: nil
    )
    
    // Create a cached post with temporary flag
    let feedKey = cacheKey(for: lastFeedType.identifier)
    guard let cachedPost = CachedFeedViewPost(from: feedViewPost, feedType: feedKey) else {
      logger.error("Failed to create cached post for optimistic insert")
      return
    }
    cachedPost.isTemporary = true

    // Insert at the beginning of the feed
    posts.insert(cachedPost, at: 0)
    
    // Update post shadow for the new post
    await appState.postShadowManager.updateShadow(forUri: post.uri.uriString()) { shadow in
      // Mark as created by current user
      shadow.isOptimistic = true
    }
    
    // Schedule a background refresh to get the real post data
    Task {
      try? await Task.sleep(for: .seconds(1))
      await refreshFeedAfterEvent()
    }
  }
  
  /// Rule edits coalesce into a full re-filter so held posts and pacing recompute cleanly.
  @MainActor
  private func scheduleSmartFilterRefresh() {
    guard lastFeedType == .timeline, smartFilterRefreshTask == nil else { return }
    smartFilterRefreshTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(400))
      guard let self else { return }
      self.smartFilterRefreshTask = nil
      guard !Task.isCancelled else { return }
      await self.handleSocialGraphChange()
    }
  }

  /// Queues completed classification CIDs for incremental patching on Home without full refiltering.
  @MainActor
  private func handleSmartFilterFeaturesDidChange(completedCIDs: Set<String>) {
    guard lastFeedType == .timeline, !completedCIDs.isEmpty else { return }
    pendingSmartFilterPatchCIDs.formUnion(completedCIDs)
    guard smartFilterPatchTask == nil else { return }
    smartFilterPatchTask = Task { @MainActor [weak self] in
      await self?.drainSmartFilterPatchQueue()
    }
  }

  @MainActor
  private func drainSmartFilterPatchQueue() async {
    defer { smartFilterPatchTask = nil }
    while !Task.isCancelled, !pendingSmartFilterPatchCIDs.isEmpty {
      let batch = pendingSmartFilterPatchCIDs
      pendingSmartFilterPatchCIDs.removeAll(keepingCapacity: true)
      await applyIncrementalSmartFilterPatch(completedCIDs: batch)
    }
  }

  /// Incrementally evaluates and patches only loaded Home posts whose CID is in `completedCIDs`.
  ///
  /// Untouched `CachedFeedViewPost` instances and their `serializedPost` CoW buffers are reused verbatim.
  @MainActor
  func applyIncrementalSmartFilterPatch(completedCIDs: Set<String>) async {
    guard lastFeedType == .timeline, !posts.isEmpty, !completedCIDs.isEmpty else { return }
    let publication = publicationIdentity(for: lastFeedType)

    var candidates: [(id: String, candidate: FeedFilterCandidate)] = []
    for post in posts {
      guard let cid = post.postCIDString, completedCIDs.contains(cid) else { continue }
      guard let fvp = (try? post.feedViewPostBox)?.value,
        let candidate = SmartFilterCoordinator.candidate(from: fvp)
      else { continue }
      candidates.append((id: post.id, candidate: candidate))
    }
    guard !candidates.isEmpty else { return }

    let decisions = await smartFilterCoordinator.incrementalDecisions(
      for: candidates,
      accountDID: appState.userDID
    )
    guard lastFeedType == .timeline, (try? checkPublication(publication)) != nil else { return }
    guard !decisions.isEmpty else { return }

    var updatedPosts: [CachedFeedViewPost] = []
    updatedPosts.reserveCapacity(posts.count)
    var newlyHidden: [CachedFeedViewPost] = []
    var changedPostIDs: Set<String> = []

    for post in posts {
      guard let decision = decisions[post.id] else {
        updatedPosts.append(post)
        continue
      }
      switch decision {
      case .unaffected:
        if post.isSmartFilterPending || post.smartFilterCollapseRuleID != nil {
          post.isSmartFilterPending = false
          post.smartFilterCollapseRuleID = nil
          changedPostIDs.insert(post.id)
        }
        updatedPosts.append(post)
      case .collapsed(let ruleID):
        let ruleIDString = ruleID.uuidString
        if post.smartFilterCollapseRuleID != ruleIDString || post.isSmartFilterPending {
          post.smartFilterCollapseRuleID = ruleIDString
          post.isSmartFilterPending = false
          changedPostIDs.insert(post.id)
        }
        updatedPosts.append(post)
      case .hidden:
        post.isSmartFilterPending = false
        post.smartFilterCollapseRuleID = nil
        newlyHidden.append(post)
        changedPostIDs.insert(post.id)
      case .pending:
        // Fail open if a completed CID ever returned pending.
        if post.isSmartFilterPending || post.smartFilterCollapseRuleID != nil {
          post.isSmartFilterPending = false
          post.smartFilterCollapseRuleID = nil
          changedPostIDs.insert(post.id)
        }
        updatedPosts.append(post)
      }
    }

    guard !changedPostIDs.isEmpty else { return }
    if !newlyHidden.isEmpty {
      holdSmartFilterHidden(newlyHidden, generation: publication.generation)
    }
    lastSmartFilterChangedPostIDs = changedPostIDs
    smartFilterPatchRevision &+= 1
    posts = updatedPosts

    if !newlyHidden.isEmpty, timelinePacing(for: publication) != nil {
      scheduleDeferredPacingReconciliation(for: publication)
    }
  }

  /// Coalesces incremental hides into a single deferred pacing reconciliation when Slow Down is active.
  @MainActor
  private func scheduleDeferredPacingReconciliation(for publication: PublicationIdentity) {
    guard smartFilterPacingReconcileTask == nil else { return }
    smartFilterPacingReconcileTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(350))
      guard let self else { return }
      self.smartFilterPacingReconcileTask = nil
      guard !Task.isCancelled,
        self.lastFeedType == .timeline,
        (try? self.checkPublication(publication)) != nil
      else { return }
      await self.handleSocialGraphChange()
    }
  }

  /// Handle social graph changes (mute/block/follow state changes)
  @MainActor
  func handleSocialGraphChange() async {
    logger.debug("Social graph changed, refiltering feed content")
    let publication = publicationIdentity(for: lastFeedType)
    let filterSettings = await getFilterSettings()

    while !Task.isCancelled {
      guard (try? checkPublication(publication)) != nil, !posts.isEmpty else { return }
      let revision = contentRevision
      let validFeedViewPosts = feedViewPostsForRefilter(generation: publication.generation)
      guard !validFeedViewPosts.isEmpty else { return }

      let tunedSlices = await feedTuner.tune(validFeedViewPosts, filterSettings: filterSettings)
      guard let reprocessedPosts = try? await prepareCachedPosts(tunedSlices, publication: publication) else { return }

      guard (try? checkPublication(publication)) != nil else { return }
      // Pagination and optimistic insertions keep the generation. Retry from
      // the latest posts if either changed the content while filtering awaited.
      guard revision == contentRevision else { continue }

      let currentIds = posts.map { $0.id }
      let newIds = reprocessedPosts.map { $0.id }
      let currentSmart = posts.map { "\($0.smartFilterCollapseRuleID ?? "")|\($0.isSmartFilterPending)" }
      let newSmart = reprocessedPosts.map { "\($0.smartFilterCollapseRuleID ?? "")|\($0.isSmartFilterPending)" }
      if currentIds != newIds || currentSmart != newSmart {
        posts = reprocessedPosts
        logger.debug("Feed content updated after social graph change: \(currentIds.count) -> \(newIds.count) posts")
      }
      let shownIDs = Set(newIds)
      smartFilterHeldPosts.removeAll { shownIDs.contains($0.id) }
      return
    }
  }

  // MARK: - Helper Methods

  @MainActor
  private func handleModerationPolicyChange(originDID: String?) {
    guard originDID == appState.userDID else { return }
    let filtered = applyFilters(withSettings: appState.feedFilterSettings)
    if !Self.samePostInstances(posts, filtered) { posts = filtered }
  }

  @MainActor
  private func activeSettingsAccountContext() -> SettingsFeedRefreshContext? {
    if let settingsAccountContextProvider {
      return settingsAccountContextProvider()
    }
    let manager = AppStateManager.shared
    guard manager.lifecycle.isAuthenticated, manager.lifecycle.appState === appState,
          manager.lifecycle.userDID == appState.userDID else { return nil }
    return SettingsFeedRefreshContext(
      accountDID: appState.userDID,
      accountRevision: manager.settingsAccountContextRevision,
      clientIdentity: appState.atProtoClient.map(ObjectIdentifier.init)
    )
  }

  @MainActor
  private func handleSettingsPreferenceChange(
    originDID: String?,
    settingsIdentity: ObjectIdentifier?,
    isAppSettingsChange: Bool,
    preferenceType: String? = nil,
    isNoOp: Bool = false
  ) {
    guard !isNoOp else { return }
    guard originDID == appState.userDID,
          let context = activeSettingsAccountContext(),
          context.accountDID == appState.userDID else { return }

    // Scoped invalidation (P011, C10):
    // Local-only / tightening edits (hiddenPosts, mutedWords) only re-filter posts locally without network reload
    if preferenceType == "hiddenPosts" || preferenceType == "mutedWords" {
      let filtered = applyFilters(withSettings: appState.feedFilterSettings)
      if !Self.samePostInstances(posts, filtered) { posts = filtered }
      return
    }

    let signature = ReadingLanguageFilterSignature(
      hideOtherLanguages: appState.appSettings.hideNonPreferredLanguages
        || appState.feedFilterSettings.isFilterEnabled(name: "Filter by Language"),
      preferredLanguages: appState.appSettings.contentLanguages)
    if isAppSettingsChange {
      guard settingsIdentity == ObjectIdentifier(appState.appSettings), signature != readingFilterSignature else { return }
    }
    readingFilterSignature = signature
    if settingsRefreshGate == nil { settingsRefreshGate = SettingsFeedRefreshGate() }
    settingsRefreshGate?.request(context: context, isCurrentContext: { [weak self] context in
      guard let self else { return false }
      return self.activeSettingsAccountContext() == context
    }, isLoading: { [weak self] in
      guard let self else { return false }
      return self.isLoading || self.isLoadingMore || self.isBackgroundRefreshing
    }, prepare: { [weak self] isCurrent in
      guard let self else { return }
      _ = await self.getFilterSettings(for: self.lastFeedType)
      guard isCurrent() else { return }
      let filtered = self.applyFilters(withSettings: self.appState.feedFilterSettings)
      if !Self.samePostInstances(self.posts, filtered) { self.posts = filtered }
    }, reload: { [weak self] in
      guard let self else { return }
      if let settingsReloadOverride = self.settingsReloadOverride {
        await settingsReloadOverride()
        return
      }
      // The existing loader owns generations, pagination, caps and publication.
      await self.loadFeed(fetch: self.lastFeedType, forceRefresh: true, strategy: .fullRefresh)
    })
  }
  
  /// Failures retain confirmed account preferences and still honor local/graph filters.
  @MainActor
  private func getFilterSettings(for feedType: FetchType? = nil) async -> FeedTunerSettings {
    let effectiveFeedType = feedType ?? lastFeedType
    let accountDID = appState.userDID
    let clientIdentity = appState.atProtoClient.map(ObjectIdentifier.init)
    let accountRevision = AppStateManager.shared.settingsAccountContextRevision
    func isCurrentRead() -> Bool {
      !Task.isCancelled && appState.userDID == accountDID
        && appState.atProtoClient.map(ObjectIdentifier.init) == clientIdentity
        && AppStateManager.shared.settingsAccountContextRevision == accountRevision
    }
    _ = retainedFilterPreferenceSnapshot()
    do {
      if try appState.preferencesManager.confirmedFeedFilterPreferences() == nil {
        // A synthesized default empty row is not a confirmed empty mute policy.
        _ = try await appState.preferencesManager.refreshSettingsPreferences(sharingQueuedRead: true)
        guard isCurrentRead() else {
          return appState.makeFilterSettings(snapshot: confirmedFilterPreferences, feedType: effectiveFeedType)
        }
        _ = retainedFilterPreferenceSnapshot()
      }
    } catch {
      logger.warning("Couldn’t read feed preferences; retaining confirmed account filters: \(error)")
    }
    return appState.makeFilterSettings(snapshot: confirmedFilterPreferences, feedType: effectiveFeedType)
  }

  /// Read-only local authority lookup is also safe at synchronous publication seams.
  @MainActor
  private func retainedFilterPreferenceSnapshot() -> FeedPreferenceSnapshot? {
    let confirmed = (try? appState.preferencesManager.confirmedFeedFilterPreferences()).map(FeedPreferenceSnapshot.init)
    let retainedLocal = confirmed == nil
      ? (try? appState.preferencesManager.retainedLocalFeedFilterPreferences()).map(FeedPreferenceSnapshot.init) : nil
    confirmedFilterPreferences = FeedPreferenceSnapshotStore.shared.resolve(accountDID: appState.userDID,
      confirmed: confirmed, retainedLocal: retainedLocal)
    return confirmedFilterPreferences
  }

}
