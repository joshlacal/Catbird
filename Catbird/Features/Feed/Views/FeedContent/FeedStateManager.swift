//
//  FeedStateManager.swift
//  Catbird
//
//  Created by Claude on 7/18/25.
//
//  @Observable state manager that coordinates feed data and persistent ViewModels
//

import Foundation
import Observation
import SwiftUI
import Petrel
import os
#if os(iOS)
import UIKit
#endif

extension Notification.Name {
    /// Posted after a post is hidden or unhidden, so open feeds re-filter immediately.
    static let feedPostVisibilityChanged = Notification.Name("FeedPostVisibilityChanged")
    /// Posted after the user deletes one of their posts. `object` is the post's URI string.
    static let feedPostDeleted = Notification.Name("FeedPostDeleted")
}

@MainActor @Observable
final class FeedStateManager: StateInvalidationSubscriber {
    // MARK: - Types
    
    enum LoadingState: Equatable {
        case idle
        case loading
        case refreshing
        case loadingMore
        case error(Error)
        
        static func == (lhs: LoadingState, rhs: LoadingState) -> Bool {
            switch (lhs, rhs) {
            case (.idle, .idle), (.loading, .loading), (.refreshing, .refreshing), (.loadingMore, .loadingMore):
                return true
            case (.error, .error):
                return true // Compare error messages if needed
            default:
                return false
            }
        }
    }
    
    // MARK: - Published Properties
    
    /// Current posts in the feed
    private(set) var posts: [CachedFeedViewPost] = [] {
        didSet {
            postIndexByID = nil
        }
    }
    @ObservationIgnored private var postIndexByID: [String: Int]?
    @ObservationIgnored private var lastSyncedModelRevision: UInt64?
  @ObservationIgnored private var lastSyncedSmartFilterPatchRevision: UInt64 = 0
  @ObservationIgnored private var pendingSmartFilterChangedPostIDs: Set<String> = []

  /// Consumes post IDs whose Smart Filter state changed incrementally since the last snapshot.
  func consumeSmartFilterChangedPostIDs() -> Set<String> {
    guard !pendingSmartFilterChangedPostIDs.isEmpty else { return [] }
    let ids = pendingSmartFilterChangedPostIDs
    pendingSmartFilterChangedPostIDs.removeAll(keepingCapacity: true)
    return ids
  }

    @inline(__always)
    private static func samePosts(_ lhs: [CachedFeedViewPost], _ rhs: [CachedFeedViewPost]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var allIdenticalRefs = true
        for idx in lhs.indices where lhs[idx] !== rhs[idx] {
            allIdenticalRefs = false
            break
        }
        if allIdenticalRefs { return true }
        return lhs == rhs
    }

    @inline(__always)
    private func resolvedPostIndexByID() -> [String: Int] {
        if let cached = postIndexByID { return cached }
        var map = Dictionary<String, Int>(minimumCapacity: posts.count)
        for (idx, post) in posts.enumerated() where map[post.id] == nil {
            map[post.id] = idx
        }
        postIndexByID = map
        return map
    }
    
    /// Current loading state
    private(set) var loadingState: LoadingState = .idle {
        didSet {
            if case .error(let error) = loadingState {
                let isPathSatisfied = appState.networkMonitor.isConnected
                reconnectRetryState.requestFailed(
                    error,
                    allowsAutomaticRetry: reconnectRetryTask == nil,
                    isPathSatisfied: isPathSatisfied
                )
            }
        }
    }
    
    /// Whether we've reached the end of the feed
    var hasReachedEnd = false
    
    /// Error message for display
    private(set) var errorMessage: String?

    /// The failure of the most recent page request, shown in the feed's footer.
    private(set) var paginationError: Error?

    /// Count of raw posts returned by the server (or retained in `feedModel`) before local/synced filtering.
    /// Used to distinguish a genuinely empty feed from one where active filters hid every fetched post.
    private(set) var rawFetchedCount: Int = 0
    
    /// Shared full-screen presentation for UIKit and SwiftUI feeds.
    var contentState: FeedContentState {
        FeedContentState(
            hasPosts: !posts.isEmpty,
            hasLoadedInitialResponse: feedModel.hasLoadedInitialResponse,
            isLoading: isLoading || feedModel.isLoading || feedModel.isLoadingMore || feedModel.isBackgroundRefreshing,
            hasError: feedLoadError != nil,
            hasFilteredOutPosts: (feedModel.lastRawFetchedCount > 0 || rawFetchedCount > 0) && posts.isEmpty
        )
    }

    /// A failed refresh keeps existing rows visible; an empty feed exposes the error.
    var feedLoadError: Error? {
        if case .error(let error) = loadingState { return error }
        return feedModel.error
    }

    /// Empty content is only established by a successful initial response.
    var isEmpty: Bool {
        contentState == .empty
    }
    
    /// New posts tracking for indicator
    static let minScrollOffsetForNewPosts: CGFloat = 160
    static let scrollDismissNewPostsThreshold: CGFloat = 80
    static let headPeekLimit: Int = 15

    private(set) var newPostsCount: Int = 0
    private(set) var newPostsAuthorAvatars: [String] = []
    private(set) var hasNewPosts: Bool = false
  private(set) var insertedPostsAreVisible = false
    private(set) var isScrolledAwayFromTop: Bool = false
    private var newPostsDetectedTime: Date?
    @ObservationIgnored private var latestNewPostURI: String?
    @ObservationIgnored private var dismissedTopPostURI: String?
    @ObservationIgnored private var lastIndicatorDismissDate: Date = .distantPast
    @ObservationIgnored var newPostsCooldownInterval: TimeInterval = 3.0
    @ObservationIgnored var headPeekInterval: TimeInterval = FeedConstants.newPostsCheckInterval
    @ObservationIgnored var headPeekProvider: (@Sendable (FetchType, Int) async throws -> [AppBskyFeedDefs.FeedViewPost])?
    @ObservationIgnored private var headPeekTask: Task<Void, Never>?
  @ObservationIgnored private var followingLastCheck: (boundary: String, date: Date)?
  @ObservationIgnored private var followingCheckInFlight = false

    var isHeadPeekMonitoringActive: Bool {
        guard let headPeekTask else { return false }
        return !headPeekTask.isCancelled
    }
    
    /// Whether any loading operation is in progress
    var isLoading: Bool {
        switch loadingState {
        case .loading, .refreshing, .loadingMore:
            return true
        case .idle, .error:
            return false
        }
    }
    
    /// Current feed type being managed
    var currentFeedType: FetchType {
        return feedType
    }

    /// Where "Show More/Less Like This" and implicit interactions for this feed go.
    /// Nil unless this is a custom feed whose generator accepts feedback; stays nil
    /// while the generator info is loading.
    var feedInteractionTarget: FeedInteractionTarget? {
        FeedInteractionPolicy.target(for: feedType, info: feedModel.generatorInteractionInfo)
    }

    /// Whether this feed offers "Show More/Less Like This"
    var supportsFeedInteractions: Bool {
        feedInteractionTarget != nil
    }
    
    // MARK: - Private Properties
    
    /// Cached ViewModels keyed by post ID
    private var viewModelCache: [String: FeedPostViewModel] = [:]
    
    /// Dependencies
    let appState: AppState
    let feedModel: FeedModel
    private var feedType: FetchType
    
    /// Account-scoped cache identifier for persistence helpers
    private var feedCacheIdentifier: String {
        "\(appState.userDID)-\(feedType.identifier)"
    }

    var cacheKey: String {
        let account = appState.userDID ?? "unknown-account"
        return "\(account)-\(feedType.identifier)"
    }
    
    /// Debouncing and coordination
    private var refreshTask: Task<Void, Error>?
    private var loadMoreTask: Task<Void, Error>?
    private var updateTask: Task<Void, Error>?
    nonisolated(unsafe) private var notificationTokens: [NSObjectProtocol] = []
    /// Automatic refresh coordination
    private var autoRefreshTask: Task<Void, Never>?
    private var reconnectRetryTask: Task<Void, Never>?
    private var reconnectRetryToken: UUID?
    private var reconnectRetryState: FeedReconnectRetryState

    var reconnectRetryKey: FeedReconnectRetryKey {
        FeedReconnectRetryKey(
            restorationGeneration: appState.networkMonitor.restorationGeneration,
            failureRevision: reconnectRetryState.failureRevision,
            isEligible: !isAppInBackground && isAutoRefreshEligible && !isCleanedUp)
    }

    /// Only the feed the user most recently opened refreshes itself in the
    /// background; FeedStateStore moves this flag as feeds are switched.
    private var isAutoRefreshEligible = true
    
    /// Only FeedStateStore's aggregate scene lifecycle may suspend shared work.
    private var isAppInBackground = false
    private(set) var isCleanedUp = false

    /// Initial loads run in their caller's task, not one of the cancellable slots.
    private var isLoadingInitialData = false
    
    /// User action tracking to prevent unwanted automatic refreshes
    private var lastUserAction: Date = Date.distantPast
    private var isUserInitiatedAction = false
    private let userActionCooldownInterval: TimeInterval = 2.0 // 2 seconds
    
    /// New posts tracking
    private var postsBeforeRefresh: [CachedFeedViewPost] = []
    private var isTrackingNewPosts = false // Prevent multiple tracking calls
    
    // MARK: - Logging
    
    private let logger = Logger(subsystem: "blue.catbird", category: "FeedStateManager")
    
    // MARK: - Initialization
    
    init(appState: AppState, feedModel: FeedModel, feedType: FetchType,
         initialScenePhase: ScenePhase = .active) {
        self.appState = appState
        self.feedModel = feedModel
        self.feedType = feedType
        self.isAppInBackground = initialScenePhase == .background
        self.reconnectRetryState = FeedReconnectRetryState(
            restorationGeneration: appState.networkMonitor.restorationGeneration)
        
        // Initialize with current feed data
        self.posts = feedModel.posts
        self.lastSyncedModelRevision = feedModel.currentContentRevision
    self.lastSyncedSmartFilterPatchRevision = feedModel.smartFilterPatchRevision
        feedModel.onPostsChanged = { [weak self] in
            guard let self, !self.isCleanedUp else { return }
            let modelRev = self.feedModel.currentContentRevision
      let patchRev = self.feedModel.smartFilterPatchRevision
      let smartFilterPatched = self.lastSyncedSmartFilterPatchRevision != patchRev
      guard self.lastSyncedModelRevision != modelRev || smartFilterPatched else { return }
            let modelPosts = self.feedModel.posts
            self.lastSyncedModelRevision = modelRev
      self.lastSyncedSmartFilterPatchRevision = patchRev
      if smartFilterPatched {
        let changedIDs = self.feedModel.lastSmartFilterChangedPostIDs
        self.pendingSmartFilterChangedPostIDs.formUnion(changedIDs)
        for post in modelPosts where changedIDs.contains(post.id) {
          if let existing = self.viewModelCache[post.id] {
            existing.updatePost(post)
          }
        }
      }
      if smartFilterPatched || !Self.samePosts(self.posts, modelPosts) {
                self.posts = modelPosts
                self.cleanupViewModels()
            }
        }
        
        // Set up observers for feed model changes
        setupObservers()
        
        // Subscribe to state invalidation events
        appState.stateInvalidationBus.subscribe(self)

        trendingCacheObserverID = appState.trendingTopicMediaStore.lists.addObserver(owner: self) { [weak self] accountDID in
            self?.handleSharedTrendingCacheUpdate(for: accountDID)
        }
        
        // Start automatic refresh and lightweight head peek monitoring
        startAutomaticRefreshMonitoring()
        startHeadPeekMonitoring()
        logger.debug("FeedStateManager initialized for feed type: \(feedType.identifier)")
    }

    // MARK: - Setup
    
    private func setupObservers() {
    let experienceToken = NotificationCenter.default.addObserver(
      forName: .followingExperienceDidChange, object: nil, queue: .main
    ) { [weak self] notification in
      guard let account = notification.object as? String else { return }
      Task { @MainActor in
        guard let self, self.appState.userDID == account, self.feedType == .timeline,
          !self.isCleanedUp
        else { return }
        self.stopHeadPeekMonitoring()
        self.followingLastCheck = nil
        self.clearNewPostsIndicator()
        self.startHeadPeekMonitoring(trigger: .focus)
      }
    }
    notificationTokens.append(experienceToken)

    let deleteToken = NotificationCenter.default.addObserver(
            forName: Notification.Name.feedPostDeleted,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let uri = notification.object as? String else { return }
            Task { @MainActor in
                self?.removePost(withURI: uri)
            }
        }
        notificationTokens.append(deleteToken)

        // Filter edits, quick filters and hidden posts take effect immediately on screen (P0)
        let filterToken = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("FeedFiltersChanged"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.reapplyFilters()
            }
        }
        notificationTokens.append(filterToken)

        let visibilityToken = NotificationCenter.default.addObserver(
            forName: Notification.Name.feedPostVisibilityChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.reapplyFilters()
            }
        }
        notificationTokens.append(visibilityToken)

        let graphToken = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("UserGraphChanged"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            let originDID = notification.userInfo?["accountDID"] as? String
            guard originDID == nil || originDID == self.appState.userDID else { return }
            Task { @MainActor in
                await self.reapplyFilters()
            }
        }
        notificationTokens.append(graphToken)

        let prefToken = NotificationCenter.default.addObserver(
            forName: NSNotification.Name("FeedPreferencesChanged"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            let originDID = notification.userInfo?["accountDID"] as? String
            guard originDID == nil || originDID == self.appState.userDID else { return }
            let prefType = notification.userInfo?["preferenceType"] as? String
            guard prefType == "hiddenPosts" || prefType == "mutedWords" else { return }
            Task { @MainActor in
                await self.reapplyFilters()
            }
        }
        notificationTokens.append(prefToken)
    }
    
    // MARK: - ViewModel Management

    @inline(__always)
    private static func sharesDataStorage(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        if lhs.isEmpty { return true }
        return lhs.withUnsafeBytes { lBuf in
            rhs.withUnsafeBytes { rBuf in
                lBuf.baseAddress != nil && lBuf.baseAddress == rBuf.baseAddress
            }
        }
    }

    @inline(__always)
    private static func sharesOptionalDataStorage(_ lhs: Data?, _ rhs: Data?) -> Bool {
        switch (lhs, rhs) {
        case (.none, .none):
            return true
        case (.some(let l), .some(let r)):
            return sharesDataStorage(l, r)
        default:
            return false
        }
    }

    @inline(__always)
    private static func viewModelMatchesUnchangedPost(_ viewModel: FeedPostViewModel, post: CachedFeedViewPost) -> Bool {
        guard viewModel.post === post else { return false }
        let sig = viewModel.contentSignature
        return sig.isTemporary == post.isTemporary
            && sig.isPartOfThread == post.isPartOfThread
            && sig.isIncompleteThread == post.isIncompleteThread
            && sig.isRepost == post.isRepost
            && sig.isSmartFilterPending == post.isSmartFilterPending
            && sig.threadPostCount == post.threadPostCount
            && sig.threadHiddenCount == post.threadHiddenCount
            && sig.repostIndexedAt == post.repostIndexedAt
            && sig.threadDisplayMode == post.threadDisplayMode
            && sig.smartFilterCollapseRuleID == post.smartFilterCollapseRuleID
            && sharesDataStorage(sig.serializedPost, post.serializedPost)
            && sharesOptionalDataStorage(sig.serializedSliceItems, post.serializedSliceItems)
    }

    /// Gets or creates a ViewModel for a post, preserving existing UI state
    func viewModel(for post: CachedFeedViewPost) -> FeedPostViewModel {
        if let existing = viewModelCache[post.id] {
            // Fast O(1) CoW storage + scalar check avoids SipHashing 8-25 KB payloads on warm cell reuses
            if !Self.viewModelMatchesUnchangedPost(existing, post: post) {
                existing.updatePost(post)
            }
            return existing
        }

        // Create new ViewModel
        let viewModel = FeedPostViewModel(post: post, appState: appState)
        viewModelCache[post.id] = viewModel

        logger.debug("Created new FeedPostViewModel for post: \(post.id)")
        return viewModel
    }
    
    /// Clears ViewModels for posts that are no longer in the feed
    private func cleanupViewModels() {
        guard !viewModelCache.isEmpty else { return }
        let indexMap = resolvedPostIndexByID()
        var removedCount = 0

        for postID in Array(viewModelCache.keys) where indexMap[postID] == nil {
            viewModelCache.removeValue(forKey: postID)
            removedCount += 1
        }

        // Retained rows keep their decoded and presentation caches. Their
        // content signature invalidates only the rows whose data actually changed.
        for viewModel in viewModelCache.values {
            viewModel.invalidateRelativeTime()
        }
        if removedCount > 0 {
            logger.debug("Cleaned up \(removedCount) ViewModels")
        }
    }
    
    // MARK: - Data Loading
    
    /// Waits for account availability with retries
    private func waitForAccountAvailability(maxAttempts: Int = 10) async -> Bool {
        // First check if client exists
        guard let client = appState.atProtoClient else {
            return false
        }

        // Check if account is available (with retry for transient state issues)
        for attempt in 1...maxAttempts {
            guard !Task.isCancelled, !isCleanedUp, !appState.isAccountSwitchSuspended else { return false }
            let validSession = await client.hasValidSession()
            if validSession {
                // Also check if we can get the handle, which confirms the session is truly usable
                if let _ = try? await client.getHandle() {
                    return true
                }
            }
            
            if attempt < maxAttempts {
                // Exponential backoff: 100ms, 200ms, 400ms... capped at 1s
                let delay = UInt64(min(100_000_000.0 * pow(2.0, Double(attempt - 1)), 1_000_000_000.0))
                do { try await Task.sleep(nanoseconds: delay) } catch { return false }
            }
        }
        
        return await client.hasValidSession()
    }
    
  private var readingPosition: FeedReadingPosition {
    FeedReadingPosition(account: appState.userDID, window: nil, feed: feedType.identifier)
  }

  var usesFollowingV2: Bool { readingPosition.usesFollowingV2 }

  // Cached rows can arrive while the first request is suspended. Decide before
  // starting the request so its eventual publication also keeps those rows.
  private var keepsReadingPosition: Bool {
    #if os(iOS)
      feedType.supportsReadingPosition && readingPosition.isEnabled
    #else
      false
    #endif
  }

    /// Requests the first page and waits until it settles, asking once more when the
    /// request ends with no rows, no error and no response (a superseded or dropped load).
    private func loadFirstPage() async -> Bool {
        for _ in 0..<2 {
      await feedModel.loadFeed(
        fetch: feedType,
        forceRefresh: true,
        strategy: keepsReadingPosition ? .keepPlace : .fullRefresh,
        followingV2: usesFollowingV2
      )
            await waitForModelLoad()
            guard !Task.isCancelled, !isCleanedUp, !appState.isAccountSwitchSuspended else { return false }
      if firstPageHasOutcome {
        offerRestoredFollowingPosts()
        return true
      }
        }
        return true
    }

    /// Waits for a model load this call joined or was superseded by.
    private func waitForModelLoad() async {
        let deadline = ContinuousClock.now + .seconds(30)
        while feedModel.isLoading || feedModel.isBackgroundRefreshing, ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
    }

    private var firstPageHasOutcome: Bool {
        !feedModel.posts.isEmpty || feedModel.error != nil || feedModel.hasLoadedInitialResponse
    }

    /// An empty feed whose first page ended without a response shows Try Again instead of a spinner.
    private var unresolvedFirstPageError: Error? {
        guard posts.isEmpty, !firstPageHasOutcome, !feedModel.isLoading else { return nil }
        return FeedError.noResponse
    }

    /// Performs initial load of the feed
    @MainActor
    func loadInitialData() async {
        guard !isLoadingInitialData else { return }
        switch loadingState {
        case .idle, .error:
            break
        case .loading, .refreshing, .loadingMore:
            return
        }
        guard await beginFeedRequest(), !isLoadingInitialData, !isLoading else { return }
        isLoadingInitialData = true
        defer {
            isLoadingInitialData = false
            if Task.isCancelled || isCleanedUp || appState.isAccountSwitchSuspended,
               loadingState == .loading { loadingState = .idle }
        }

        // Restored or previously loaded rows stay on screen while the head refreshes behind them.
        // A manager that has never reached the network always refreshes its restored rows.
        if !posts.isEmpty && !isUserInitiatedAction {
      // A replacement controller may attach while its scene is already suspended.
      guard !isAppInBackground else { return }
            if feedModel.lastRefreshTime != Date.distantPast {
                let shouldRefresh = await PersistentFeedStateManager.shared.shouldRefreshFeed(
                    feedIdentifier: feedCacheIdentifier,
                    lastUserRefresh: nil,
                    appBecameActiveTime: nil
                )

                guard shouldRefresh else {
                    logger.debug("Skipping initial refresh - cached feed is fresh enough to display without flashing")
                    return
                }
            }

            loadingState = .refreshing
            await feedModel.loadFeed(
                fetch: feedType,
                forceRefresh: false,
        strategy: keepsReadingPosition ? .keepPlace : .backgroundRefresh,
        followingV2: usesFollowingV2
            )
            await updatePostsFromModel()
      offerRestoredFollowingPosts()
            loadingState = .idle
            return
        }

        markUserAction()

        loadingState = .loading
        errorMessage = nil
        rawFetchedCount = 0
        hasReachedEnd = false  // Reset when loading fresh data
        
        // Wait for account to be ready
        if !(await waitForAccountAvailability()) {
            guard !Task.isCancelled, !isCleanedUp, !appState.isAccountSwitchSuspended else { return }
            logger.error("❌ Cannot load initial data: Account unavailable after retries")
            errorMessage = String(localized: "Account unavailable. Please try again.", comment: "Error message when feed loading fails because the account is not ready")
            loadingState = .error(NSError(domain: "FeedStateManager", code: -2, userInfo: [NSLocalizedDescriptionKey: String(localized: "Account unavailable", comment: "Error description when the user account is unavailable")]))
            return
        }

        guard await loadFirstPage() else { return }

        // Accepted cached/prewarmed rows survive a failed supplemental request.
        if posts != feedModel.posts {
            posts = feedModel.posts
            cleanupViewModels()
        }
        // Check if feed load encountered an error
        if let error = feedModel.error ?? unresolvedFirstPageError {
            logger.error("Initial load failed: \(error.localizedDescription)")
            errorMessage = UserFacingError.message(
                for: error,
                action: String(localized: "load this feed", comment: "Action phrase when initial feed load fails")
            )
            loadingState = .error(error)
            return
        }

        await updatePostsFromModel()
        refreshRawFetchedCount()

        // Check if feed has more data after initial load
        if !feedModel.hasMore {
            hasReachedEnd = true
            logger.debug("Initial load indicates no more data available")
        }

        loadingState = .idle
        logger.debug("Initial data loaded successfully - posts: \(self.posts.count), hasMore: \(self.feedModel.hasMore)")
    }
    
    /// Load initial data with system flag - bypasses user-initiated check for post-authentication loading
    func loadInitialDataWithSystemFlag() async {
        guard !isLoadingInitialData, case .idle = loadingState else { return }
        guard await beginFeedRequest(), !isLoadingInitialData, !isLoading else { return }
        isLoadingInitialData = true
        defer {
            isLoadingInitialData = false
            if Task.isCancelled || isCleanedUp || appState.isAccountSwitchSuspended,
               loadingState == .loading { loadingState = .idle }
        }

        logger.debug("Loading initial data with system flag - post-authentication")

        loadingState = .loading
        errorMessage = nil
        rawFetchedCount = 0
        hasReachedEnd = false  // Reset when loading fresh data
        
        // Wait for account to be ready
        if !(await waitForAccountAvailability()) {
            guard !Task.isCancelled, !isCleanedUp, !appState.isAccountSwitchSuspended else { return }
            logger.error("❌ Cannot load system initial data: Account unavailable after retries")
            errorMessage = String(localized: "Account unavailable. Please try again.", comment: "Error message when feed loading fails because the account is not ready")
            loadingState = .error(NSError(domain: "FeedStateManager", code: -2, userInfo: [NSLocalizedDescriptionKey: String(localized: "Account unavailable", comment: "Error description when the user account is unavailable")]))
            return
        }

        // For system-initiated loads (like post-auth), always force refresh even if posts exist
        guard await loadFirstPage() else { return }

        // Accepted cached/prewarmed rows survive a failed supplemental request.
        if posts != feedModel.posts {
            posts = feedModel.posts
            cleanupViewModels()
        }
        // Check if feed load encountered an error
        if let error = feedModel.error ?? unresolvedFirstPageError {
            logger.error("System initial load failed: \(error.localizedDescription)")
            errorMessage = UserFacingError.message(
                for: error,
                action: String(localized: "load this feed", comment: "Action phrase when system initial feed load fails")
            )
            loadingState = .error(error)
            return
        }

        await updatePostsFromModel()
        refreshRawFetchedCount()

        // Check if feed has more data after initial load
        if !feedModel.hasMore {
            hasReachedEnd = true
            logger.debug("Initial load indicates no more data available")
        }

        loadingState = .idle
        logger.debug("System-initiated initial data loaded successfully - posts: \(self.posts.count), hasMore: \(self.feedModel.hasMore)")
    }
    
    /// Refreshes the feed data (user-initiated via pull-to-refresh or button).
    @MainActor
  func refreshUserInitiated(displayScale: CGFloat, keepPlace: Bool = false) async {
        logger.debug("🔄 User-initiated refresh")

        // A pull that lands during another load must not be dropped: wait for that
        // load, then either publish its fresh first page or run this refresh.
        let postsBeforeWait = posts
        let refreshTimeBeforeWait = feedModel.lastRefreshTime
        if hasInFlightLoad {
            logger.debug("🔄 User refresh waiting for in-flight feed load")
            await waitForInFlightLoad()
            guard !Task.isCancelled, !isCleanedUp, !isAppInBackground,
                  !appState.isAccountSwitchSuspended else { return }
        }

        if !hasInFlightLoad, feedModel.lastRefreshTime != refreshTimeBeforeWait, feedModel.error == nil {
            // The in-flight load fetched the top of the feed while we waited.
            markUserAction()
            postsBeforeRefresh = postsBeforeWait
            isTrackingNewPosts = false
            await updatePostsFromModel(immediate: true)
            refreshRawFetchedCount()
            hasReachedEnd = !feedModel.hasMore
            if case .error = loadingState {
                errorMessage = nil
                loadingState = .idle
            }
            await trackNewPostsAfterRefresh()
        } else {
      await refresh(keepPlace: keepPlace)
        }

        // Pull-to-refresh is the explicit "show me something new" gesture, so it
        // also replaces the trending set the feed is currently showing. It loads
        // independently so the refresh control ends as soon as posts are applied.
        if let trendingRequestID {
            trendingInvalidated = true
            trendingRefreshTask?.cancel()
            trendingRefreshTask = Task { [weak self] in
                await self?.loadTrendingIfNeeded(requestID: trendingRequestID, displayScale: displayScale, force: true)
            }
        }
    }

    /// Whether a load owned by this manager or its model is still running.
    private var hasInFlightLoad: Bool {
        isLoadingInitialData || isLoading || feedModel.isLoading || feedModel.isBackgroundRefreshing
    }

    /// Waits up to `timeout` for the in-flight load to finish.
    private func waitForInFlightLoad(timeout: Duration = .seconds(5)) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while hasInFlightLoad, clock.now < deadline {
            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                return
            }
        }
    }
    
    /// Refreshes the feed data (user-initiated)
    @MainActor
  func refresh(keepPlace: Bool = false) async {
        guard !isLoadingInitialData, !isLoading,
              !feedModel.isLoading, !feedModel.isBackgroundRefreshing else { return }
        // Don't start new tasks if app is in background
        guard !isAppInBackground else {
            logger.debug("Skipping refresh - app is in background")
            return
        }

        guard await beginFeedRequest() else { return }

        // Validate account state before attempting refresh
        guard let client = appState.atProtoClient else {
            logger.error("❌ Cannot refresh: No ATProto client available")
            errorMessage = String(localized: "Authentication required. Please restart the app.", comment: "Error message when refreshing a feed fails due to missing authentication")
            loadingState = .error(NSError(domain: "FeedStateManager", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "No client available", comment: "Error description when no AT Protocol client is available")]))
            return
        }

        // Check if account is available (with retry for transient state issues)
        if !(await waitForAccountAvailability(maxAttempts: 3)) {
            guard !Task.isCancelled, !isCleanedUp, !appState.isAccountSwitchSuspended else { return }
            logger.error("❌ Cannot refresh: Account manager state is inconsistent after retries")
            errorMessage = String(localized: "Account session lost. Please try again or restart the app.", comment: "Error message when account session state is lost during feed refresh")
            loadingState = .error(NSError(domain: "FeedStateManager", code: -2, userInfo: [NSLocalizedDescriptionKey: String(localized: "Account unavailable", comment: "Error description when the user account is unavailable")]))
            return
        }

        // Account validation can suspend; coalesce another refresh admitted meanwhile.
        guard !Task.isCancelled, !isCleanedUp, !isAppInBackground,
              !appState.isAccountSwitchSuspended, !isLoadingInitialData, !isLoading,
              !feedModel.isLoading, !feedModel.isBackgroundRefreshing else { return }

        // Mark this as a user-initiated action
        markUserAction()

        // Store posts before refresh to track new posts
        postsBeforeRefresh = posts
        isTrackingNewPosts = false // Reset tracking flag for new refresh
        logger.debug("🔍 NEW_POSTS_DEBUG: Stored \(self.postsBeforeRefresh.count) posts before refresh for comparison")
        logger.debug("🔍 NEW_POSTS_DEBUG: First 3 post IDs before refresh: \(self.postsBeforeRefresh.prefix(3).map { $0.id })")

        // Reserve the state before the task starts so simultaneous pulls coalesce.
        loadingState = .refreshing
        refreshTask?.cancel()

        refreshTask = Task {
            guard !Task.isCancelled && !isAppInBackground else { return }

            loadingState = .refreshing
            errorMessage = nil
            paginationError = nil
            rawFetchedCount = 0
            hasReachedEnd = false

      let merge = keepPlace && feedType.supportsReadingPosition && !posts.isEmpty
      await feedModel.loadFeed(
        fetch: feedType,
        forceRefresh: true,
        strategy: merge ? .keepPlace : .fullRefresh,
        isUserInitiated: true,
        followingV2: usesFollowingV2
      )

            guard !Task.isCancelled && !isAppInBackground else { return }

            if posts != feedModel.posts {
                posts = feedModel.posts
                cleanupViewModels()
            }
            // Check if feed load encountered an error
            if let error = feedModel.error {
                logger.error("Feed refresh failed: \(error.localizedDescription)")
                errorMessage = UserFacingError.message(
                    for: error,
                    action: String(localized: "refresh this feed", comment: "Action phrase when refreshing a feed fails")
                )
                loadingState = .error(error)
                return
            }

            await updatePostsFromModel(immediate: true)
            refreshRawFetchedCount()

            guard !Task.isCancelled && !isAppInBackground else { return }

            // Track new posts after refresh
            await trackNewPostsAfterRefresh()
            guard !Task.isCancelled && !isAppInBackground else { return }

            // Debug: Print current indicator state after tracking
            logger.debug("🔍 POST_TRACKING_FINAL: After trackNewPosts - hasNewPosts=\(self.hasNewPosts), count=\(self.newPostsCount), avatars=\(self.newPostsAuthorAvatars.count)")

            loadingState = .idle

            logger.debug("Feed refreshed successfully")
        }

        try? await refreshTask?.value
    }
    
    /// Loads more posts for infinite scroll (user-initiated)
    @MainActor
    func loadMore() async {
        // A reconnect owns the first-page request until its account task completes.
        guard reconnectRetryTask == nil,
              !isLoadingInitialData,
              loadingState != .loadingMore,
              !hasReachedEnd,
              !isAppInBackground else {
            logger.debug("loadMore skipped - state: \(String(describing: self.loadingState)), hasReachedEnd: \(self.hasReachedEnd)")
            return
        }
        
        // Mark this as a user-initiated action
        markUserAction()
        
        // Cancel any existing load more task
        loadMoreTask?.cancel()
        
        loadMoreTask = Task {
            guard !Task.isCancelled && !isAppInBackground else { return }
            
            loadingState = .loadingMore
            paginationError = nil
            
            let previousCount = posts.count
            
            await feedModel.loadMore()
            
            guard !Task.isCancelled && !isAppInBackground else { return }

            if let error = feedModel.loadMoreError {
                logger.error("Loading more posts failed: \(error.localizedDescription)")
                paginationError = error
            }

            await updatePostsFromModel(immediate: true)
            guard !Task.isCancelled && !isAppInBackground else { return }
            
            // Check if we've reached the end
            // Only set hasReachedEnd if feedModel says there's no more data
            if !feedModel.hasMore {
                hasReachedEnd = true
                logger.debug("Reached end of feed - no more cursor")
            } else if posts.count == previousCount {
                // Posts were filtered out, but there might be more
                logger.debug("No new posts after filtering, but more data available")
            }
            
            logger.debug("Loaded more posts successfully - total posts: \(self.posts.count)")
            
            // Always reset state to idle
            loadingState = .idle
        }
        
        try? await loadMoreTask?.value
    }
    
    /// Retries the last failed operation
    @MainActor
    func retry() async {
        guard feedLoadError != nil else { return }
        if posts.isEmpty {
            await loadInitialData()
        } else {
            await refresh()
        }
    }

    // MARK: - Connectivity Recovery

    private func beginFeedRequest() async -> Bool {
        let previousRetry = reconnectRetryTask
        let previousToken = reconnectRetryToken
        cancelReconnectRetry()
        await previousRetry?.value
        if reconnectRetryToken == previousToken {
            reconnectRetryToken = nil
            reconnectRetryTask = nil
        }
        guard !Task.isCancelled, !isCleanedUp, !appState.isAccountSwitchSuspended else { return false }
        reconnectRetryState.requestStarted(
            restorationGeneration: appState.networkMonitor.restorationGeneration)
        return true
    }

    private var canRetryAfterReconnect: Bool {
        !Task.isCancelled && !isCleanedUp && !isAppInBackground && isAutoRefreshEligible
            && !isLoadingInitialData && !isLoading
            && !feedModel.isLoading && !feedModel.isBackgroundRefreshing && !feedModel.isLoadingMore
            && !appState.isAccountSwitchSuspended
            && appState.networkMonitor.isConnected
            && AppStateManager.shared.lifecycle.appState === appState
            && appState.atProtoClient != nil
    }

    /// Called by the visible feed's task; ordinary requests are never path-gated.
    func retryAfterConnectionRestored() async {
        guard reconnectRetryTask == nil, canRetryAfterReconnect,
              case .error(let originalError) = loadingState,
              reconnectRetryState.consumeRestoration(appState.networkMonitor.restorationGeneration) else { return }

        let token = UUID()
        let expectedFeed = feedType.identifier
        reconnectRetryToken = token
        let task = appState.startAccountTask { [weak self] in
            guard let self else { return }
            defer {
                if self.reconnectRetryToken == token {
                    // Cancellation preserves the failed state and its manual retry action.
                    if self.loadingState == .loading || self.loadingState == .refreshing {
                        self.errorMessage = UserFacingError.message(
                            for: originalError,
                            action: String(localized: "load this feed", comment: "Action phrase when restoring a failed feed load after cancelled reconnect retry")
                        )
                        self.loadingState = .error(originalError)
                    }
                    self.reconnectRetryToken = nil
                    self.reconnectRetryTask = nil
                }
            }
            guard self.canRetryAfterReconnect, self.feedType.identifier == expectedFeed else { return }
            self.loadingState = self.posts.isEmpty ? .loading : .refreshing
            self.errorMessage = nil

            let previousRefreshTime = self.feedModel.lastRefreshTime
            // Stay inside account-owned work so account suspension cancels and drains the request.
            await self.feedModel.loadFeed(fetch: self.feedType, forceRefresh: true)
            guard !Task.isCancelled, self.reconnectRetryToken == token,
                  !self.isCleanedUp, !self.isAppInBackground, self.isAutoRefreshEligible,
                  !self.appState.isAccountSwitchSuspended,
                  AppStateManager.shared.lifecycle.appState === self.appState,
                  self.feedType.identifier == expectedFeed else { return }
            if self.posts != self.feedModel.posts {
                self.posts = self.feedModel.posts
                self.cleanupViewModels()
            }
            if let error = self.feedModel.error {
                self.logger.error("Reconnect retry feed load failed: \(error.localizedDescription)")
                self.errorMessage = UserFacingError.message(
                    for: error,
                    action: String(localized: "load this feed", comment: "Action phrase when retrying feed load after reconnect fails")
                )
                self.loadingState = .error(error)
                return
            }
            // A coalesced or superseded model request is not a successful retry.
            guard self.feedModel.lastRefreshTime != previousRefreshTime else { return }
            // Publish synchronously after the ownership checks; no unstructured debounce task.
            self.posts = self.feedModel.posts
            self.cleanupViewModels()
            self.hasReachedEnd = !self.feedModel.hasMore
            self.paginationError = nil
            self.loadingState = .idle
        }
        reconnectRetryTask = task
        guard let task else {
            reconnectRetryToken = nil
            return
        }
        defer {
            // Account suspension can cancel its wrapper before our operation starts.
            if reconnectRetryToken == token {
                reconnectRetryToken = nil
                reconnectRetryTask = nil
            }
        }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func cancelReconnectRetry() {
        reconnectRetryTask?.cancel()
        // Keep the task registered until it finishes; its defer releases the slot.
        reconnectRetryState.invalidate()
    }
    
    // MARK: - Trending Interstitial

    /// Trending topics and videos shown inside the feed. Owned here, not by the
    /// hosting view: that view's state is lost whenever the collection view is
    /// rebuilt (theme/font change, cell reuse), and `thevids` returns a different
    /// set on every request, so refetching on reappear visibly reshuffles videos.
    static let trendingContentDidChangeNotification = Notification.Name("FeedStateManager.trendingContentDidChange")

    private var trendingContent = TrendingFeedContent() {
        didSet {
            guard oldValue != trendingContent else { return }
            NotificationCenter.default.post(name: Self.trendingContentDidChangeNotification, object: self)
        }
    }
    private var trendingRequestID: String?
    private var trendingLoadedAt: Date?
    private var trendingTrendsVersion: UInt64?
    private var trendingTrendsFetchedAt: Date?
    private var trendingClusterTrendsVersion: UInt64?
    private var trendingClusterTrendsFetchedAt: Date?
    private var trendingVideosVersion: UInt64?
    private var trendingVideosFetchedAt: Date?
    private var trendingStoreInvalidationVersion: UInt64?
    private var trendingStoreHardInvalidationVersion: UInt64?
    private final class InFlightTrendingLoad {
        let requestID: String
        let hardInvalidationVersion: UInt64
        var waiterCount = 0
        var task: Task<Void, Never>?

        init(requestID: String, hardInvalidationVersion: UInt64) {
            self.requestID = requestID
            self.hardInvalidationVersion = hardInvalidationVersion
        }
    }

    private var trendingInvalidated = false
    private var activeTrendingLoads = 0
    private var trendingRefreshTask: Task<Void, Never>?
    private var lastTrendingDisplayScale: CGFloat?
    @ObservationIgnored private var inFlightTrendingLoad: InFlightTrendingLoad?
    @ObservationIgnored private var trendingCacheObserverID: UUID?

    /// How long a loaded trending set stays on screen before a reappear refetches it.
    static let trendingMaxAge: TimeInterval = 15 * 60

    /// The trending set for `requestID`, or empty when what's held belongs to a
    /// different account, feed, or trending settings.
    func trendingContent(for requestID: String) -> TrendingFeedContent {
        trendingRequestID == requestID ? trendingContent : TrendingFeedContent()
    }

    /// `force` (pull to refresh) fetches new lists even when Search or an earlier load fetched some within
    /// `TrendingTopicListCache.freshAge`. A pull whose load was cancelled still forces the next appear.
    func loadTrendingIfNeeded(requestID: String, displayScale: CGFloat, force: Bool = false) async {
        lastTrendingDisplayScale = displayScale
        guard await isTrendingEligibleFeed() else {
            guard !Task.isCancelled else { return }
            appState.cancelTopicPreviewPrefetch(owner: .timeline)
            if trendingRequestID == requestID {
                resetTrendingState()
            }
            return
        }
        guard !Task.isCancelled else { return }
        let now = Date()
        let force = force || trendingInvalidated
        if !force {
            adoptCachedTrending(for: requestID, displayScale: displayScale, now: now)
        }
        guard force || shouldReloadTrending(for: requestID, now: now) else {
            prefetchActiveTimelinePreviews(for: trendingContent, displayScale: displayScale)
            TrendingFeedContent.refreshClusterTrendsInBackgroundIfNeeded(
                appState: appState, displayScale: displayScale, force: false
            )
            return
        }

        let seededTrends = (!force && trendingRequestID == requestID) ? trendingContent.trends : []
        let seededTrendsVersion = (!force && trendingRequestID == requestID) ? trendingTrendsVersion : nil
        let seededTrendsFetchedAt = (!force && trendingRequestID == requestID) ? trendingTrendsFetchedAt : nil
        let seededClusterTrends = (!force && trendingRequestID == requestID) ? trendingContent.clusterTrends : []
        let seededClusterTrendsVersion = (!force && trendingRequestID == requestID) ? trendingClusterTrendsVersion : nil
        let seededClusterTrendsFetchedAt = (!force && trendingRequestID == requestID) ? trendingClusterTrendsFetchedAt : nil
        let seededVideos = (!force && trendingRequestID == requestID) ? trendingContent.videos : []
        let seededVideosVersion = (!force && trendingRequestID == requestID) ? trendingVideosVersion : nil
        let seededVideosFetchedAt = (!force && trendingRequestID == requestID) ? trendingVideosFetchedAt : nil

        let startHardInvalidation = appState.trendingTopicMediaStore.lists.hardInvalidationVersion
        if force {
            inFlightTrendingLoad?.task?.cancel()
            inFlightTrendingLoad = nil
            await executeTrendingLoad(
                requestID: requestID,
                displayScale: displayScale,
                force: true,
                startHardInvalidation: startHardInvalidation,
                seededTrends: seededTrends,
                seededTrendsVersion: seededTrendsVersion,
                seededTrendsFetchedAt: seededTrendsFetchedAt,
                seededClusterTrends: seededClusterTrends,
                seededClusterTrendsVersion: seededClusterTrendsVersion,
                seededClusterTrendsFetchedAt: seededClusterTrendsFetchedAt,
                seededVideos: seededVideos,
                seededVideosVersion: seededVideosVersion,
                seededVideosFetchedAt: seededVideosFetchedAt
            )
            return
        }

        if let existing = inFlightTrendingLoad,
           existing.requestID == requestID,
           existing.hardInvalidationVersion == startHardInvalidation {
            await awaitInFlightTrendingLoad(existing)
            return
        }

        let box = InFlightTrendingLoad(
            requestID: requestID,
            hardInvalidationVersion: startHardInvalidation
        )
        inFlightTrendingLoad = box
        activeTrendingLoads += 1
        box.task = Task { @MainActor [weak self] in
            defer {
                if let self {
                    self.activeTrendingLoads -= 1
                    if self.inFlightTrendingLoad === box {
                        self.inFlightTrendingLoad = nil
                    }
                }
            }
            guard let self else { return }
            await self.executeTrendingLoadBody(
                requestID: requestID,
                displayScale: displayScale,
                force: false,
                startHardInvalidation: startHardInvalidation,
                seededTrends: seededTrends,
                seededTrendsVersion: seededTrendsVersion,
                seededTrendsFetchedAt: seededTrendsFetchedAt,
                seededClusterTrends: seededClusterTrends,
                seededClusterTrendsVersion: seededClusterTrendsVersion,
                seededClusterTrendsFetchedAt: seededClusterTrendsFetchedAt,
                seededVideos: seededVideos,
                seededVideosVersion: seededVideosVersion,
                seededVideosFetchedAt: seededVideosFetchedAt
            )
        }
        await awaitInFlightTrendingLoad(box)
    }

    private func awaitInFlightTrendingLoad(_ box: InFlightTrendingLoad) async {
        guard let task = box.task else { return }
        box.waiterCount += 1
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor [weak self] in
                box.waiterCount -= 1
                if box.waiterCount <= 0 {
                    box.task?.cancel()
                    if let self, self.inFlightTrendingLoad === box {
                        self.inFlightTrendingLoad = nil
                    }
                }
            }
        }
    }

    private func executeTrendingLoad(
        requestID: String,
        displayScale: CGFloat,
        force: Bool,
        startHardInvalidation: UInt64,
        seededTrends: [AppBskyUnspeccedDefs.TrendView],
        seededTrendsVersion: UInt64?,
        seededTrendsFetchedAt: Date?,
        seededClusterTrends: [ClusterTrendItem],
        seededClusterTrendsVersion: UInt64?,
        seededClusterTrendsFetchedAt: Date?,
        seededVideos: [AppBskyFeedDefs.FeedViewPost],
        seededVideosVersion: UInt64?,
        seededVideosFetchedAt: Date?
    ) async {
        activeTrendingLoads += 1
        defer { activeTrendingLoads -= 1 }
        await executeTrendingLoadBody(
            requestID: requestID,
            displayScale: displayScale,
            force: force,
            startHardInvalidation: startHardInvalidation,
            seededTrends: seededTrends,
            seededTrendsVersion: seededTrendsVersion,
            seededTrendsFetchedAt: seededTrendsFetchedAt,
                seededClusterTrends: seededClusterTrends,
                seededClusterTrendsVersion: seededClusterTrendsVersion,
                seededClusterTrendsFetchedAt: seededClusterTrendsFetchedAt,
                seededVideos: seededVideos,
            seededVideosVersion: seededVideosVersion,
            seededVideosFetchedAt: seededVideosFetchedAt
        )
    }

    private func executeTrendingLoadBody(
        requestID: String,
        displayScale: CGFloat,
        force: Bool,
        startHardInvalidation: UInt64,
        seededTrends: [AppBskyUnspeccedDefs.TrendView],
        seededTrendsVersion: UInt64?,
        seededTrendsFetchedAt: Date?,
        seededClusterTrends: [ClusterTrendItem],
        seededClusterTrendsVersion: UInt64?,
        seededClusterTrendsFetchedAt: Date?,
        seededVideos: [AppBskyFeedDefs.FeedViewPost],
        seededVideosVersion: UInt64?,
        seededVideosFetchedAt: Date?
    ) async {
        let outcome = await TrendingFeedContent.loadOutcome(
            appState: appState, displayScale: displayScale, force: force
        )
        guard !Task.isCancelled else { return }

        let viewerDID = appState.userDID
        let store = appState.trendingTopicMediaStore
        guard store.lists.hardInvalidationVersion == startHardInvalidation else {
            // A mute, block, or labeler change landed while this request was in flight: drop the pre-mute result.
            trendingContent = TrendingFeedContent()
            trendingRequestID = requestID
            trendingLoadedAt = nil
            trendingTrendsVersion = nil
            trendingTrendsFetchedAt = nil
            trendingClusterTrendsVersion = nil
            trendingClusterTrendsFetchedAt = nil
            trendingVideosVersion = nil
            trendingVideosFetchedAt = nil
            trendingStoreInvalidationVersion = nil
            trendingStoreHardInvalidationVersion = store.lists.hardInvalidationVersion
            return
        }
        let cachedTrends = appState.isAccountSwitchSuspended ? nil : store.cachedTrends(for: viewerDID)
        let cachedClusterTrends = appState.isAccountSwitchSuspended ? nil : store.cachedClusterTrends(for: viewerDID)
        let cachedVideos = appState.isAccountSwitchSuspended ? nil : store.cachedVideos(for: viewerDID)

        var resolved = outcome.content
        var trendsVersion: UInt64?
        var trendsFetchedAt: Date?
        var trendsSucceeded = !outcome.trendsFailed

        if trendsSucceeded, appState.appSettings.showTrendingTopics,
           let cachedTrends,
           cachedTrends.trends == resolved.trends {
            trendsVersion = cachedTrends.version
            trendsFetchedAt = cachedTrends.fetchedAt
        } else if outcome.trendsFailed,
                  !force,
                  appState.appSettings.showTrendingTopics,
                  !seededTrends.isEmpty,
                  let cachedTrends,
                  cachedTrends.trends == seededTrends {
            // Keep disk-seeded trends visible when a cold-launch refresh fails offline, while
            // leaving `trendingLoadedAt = nil` so the next appear retries once connectivity returns.
            resolved.trends = seededTrends
            trendsVersion = seededTrendsVersion ?? cachedTrends.version
            trendsFetchedAt = seededTrendsFetchedAt ?? cachedTrends.fetchedAt
            trendsSucceeded = false
        }

        var clusterTrendsVersion: UInt64?
        var clusterTrendsFetchedAt: Date?
        if appState.appSettings.showTrendingTopics {
            if let cachedClusterTrends {
                let mutedWords = (try? appState.preferencesManager.getLocalPreferences())?.mutedWords ?? []
                let prepared = ClusterTrendFilter.prepare(cachedClusterTrends.trends, mutedWords: mutedWords)
                resolved.clusterTrends = prepared
                clusterTrendsVersion = cachedClusterTrends.version
                clusterTrendsFetchedAt = cachedClusterTrends.fetchedAt
                if !prepared.isEmpty {
                    store.registerClusterTrends(prepared)
                }
            } else if !force, !seededClusterTrends.isEmpty {
                resolved.clusterTrends = seededClusterTrends
                clusterTrendsVersion = seededClusterTrendsVersion
                clusterTrendsFetchedAt = seededClusterTrendsFetchedAt
            }
        } else {
            resolved.clusterTrends = []
        }

        var videosVersion: UInt64?
        var videosFetchedAt: Date?
        var videosSucceeded = !outcome.videosFailed

        if videosSucceeded, appState.appSettings.showTrendingVideos,
           let cachedVideos,
           TrendingVideoModeration.listed(cachedVideos.videos, policy: appState.moderationPolicy) == resolved.videos {
            videosVersion = cachedVideos.version
            videosFetchedAt = cachedVideos.fetchedAt
        } else if outcome.videosFailed,
                  !force,
                  appState.appSettings.showTrendingVideos,
                  !seededVideos.isEmpty,
                  let cachedVideos,
                  TrendingVideoModeration.listed(cachedVideos.videos, policy: appState.moderationPolicy) == seededVideos {
            resolved.videos = seededVideos
            videosVersion = seededVideosVersion ?? cachedVideos.version
            videosFetchedAt = seededVideosFetchedAt ?? cachedVideos.fetchedAt
            videosSucceeded = false
        }

        trendingContent = resolved
        trendingRequestID = requestID
        trendingTrendsVersion = trendsVersion
        trendingTrendsFetchedAt = trendsFetchedAt
        trendingClusterTrendsVersion = clusterTrendsVersion
        trendingClusterTrendsFetchedAt = clusterTrendsFetchedAt
        trendingVideosVersion = videosVersion
        trendingVideosFetchedAt = videosFetchedAt
        trendingStoreInvalidationVersion = store.lists.invalidationVersion
        trendingStoreHardInvalidationVersion = store.lists.hardInvalidationVersion
        trendingLoadedAt = (trendsSucceeded && videosSucceeded) ? Date() : nil
        trendingInvalidated = false
        prefetchActiveTimelinePreviews(for: resolved, displayScale: displayScale)
    }

    private func handleSharedTrendingCacheUpdate(for accountDID: String) {
        guard !isCleanedUp,
              !appState.isAccountSwitchSuspended,
              accountDID == appState.userDID,
              !trendingInvalidated,
              activeTrendingLoads == 0,
              let requestID = trendingRequestID else {
            return
        }
        adoptCachedTrending(for: requestID, displayScale: lastTrendingDisplayScale, now: Date())
    }

    private func adoptCachedTrending(for requestID: String, displayScale: CGFloat?, now: Date) {
        guard !appState.isAccountSwitchSuspended else { return }
        let viewerDID = appState.userDID
        guard !viewerDID.isEmpty else { return }

        let lists = appState.trendingTopicMediaStore.lists
        let currentInvalidation = lists.invalidationVersion
        let currentHardInvalidation = lists.hardInvalidationVersion
        let isSameRequest = (trendingRequestID == requestID)
        let wasInvalidated = isSameRequest
            && (trendingStoreInvalidationVersion.map { $0 != currentInvalidation } ?? false)
        let wasHardInvalidated = isSameRequest
            && (trendingStoreHardInvalidationVersion.map { $0 != currentHardInvalidation } ?? false)

        var updated = (isSameRequest && !wasHardInvalidated) ? trendingContent : TrendingFeedContent()
        var trendsVersion = (isSameRequest && !wasHardInvalidated) ? trendingTrendsVersion : nil
        var trendsFetchedAt = (isSameRequest && !wasHardInvalidated) ? trendingTrendsFetchedAt : nil
        var clusterTrendsVersion = (isSameRequest && !wasHardInvalidated) ? trendingClusterTrendsVersion : nil
        var clusterTrendsFetchedAt = (isSameRequest && !wasHardInvalidated) ? trendingClusterTrendsFetchedAt : nil
        var videosVersion = (isSameRequest && !wasHardInvalidated) ? trendingVideosVersion : nil
        var videosFetchedAt = (isSameRequest && !wasHardInvalidated) ? trendingVideosFetchedAt : nil
        var trendsAreFresh = false
        var videosAreFresh = false
        var changed = wasHardInvalidated && !trendingContent.isEmpty

        if appState.appSettings.showTrendingTopics {
            if let cached = appState.trendingTopicMediaStore.cachedTrends(for: viewerDID) {
                let wouldDowngrade = !cached.isFresh
                    && (trendsFetchedAt.map { cached.fetchedAt < $0 } ?? false)
                let isNewer = (trendsVersion != cached.version)
                    || (trendsFetchedAt.map { cached.fetchedAt > $0 } ?? false)
                if !wouldDowngrade && isNewer {
                    updated.trends = cached.trends
                    trendsVersion = cached.version
                    trendsFetchedAt = cached.fetchedAt
                    changed = true
                }
                trendsAreFresh = cached.isFresh
            }
            if let cachedCluster = appState.trendingTopicMediaStore.cachedClusterTrends(for: viewerDID) {
                let wouldDowngrade = !cachedCluster.isFresh
                    && (clusterTrendsFetchedAt.map { cachedCluster.fetchedAt < $0 } ?? false)
                let isNewer = (clusterTrendsVersion != cachedCluster.version)
                    || (clusterTrendsFetchedAt.map { cachedCluster.fetchedAt > $0 } ?? false)
                if !wouldDowngrade && isNewer {
                    let mutedWords = (try? appState.preferencesManager.getLocalPreferences())?.mutedWords ?? []
                    let prepared = ClusterTrendFilter.prepare(cachedCluster.trends, mutedWords: mutedWords)
                    updated.clusterTrends = prepared
                    clusterTrendsVersion = cachedCluster.version
                    clusterTrendsFetchedAt = cachedCluster.fetchedAt
                    if !prepared.isEmpty {
                        appState.trendingTopicMediaStore.registerClusterTrends(prepared)
                    }
                    changed = true
                }
            }
        } else {
            if !updated.trends.isEmpty || !updated.clusterTrends.isEmpty { changed = true }
            updated.trends = []
            updated.clusterTrends = []
            trendsVersion = nil
            trendsFetchedAt = nil
            clusterTrendsVersion = nil
            clusterTrendsFetchedAt = nil
            trendsAreFresh = true
        }

        if appState.appSettings.showTrendingVideos {
            if let cached = appState.trendingTopicMediaStore.cachedVideos(for: viewerDID) {
                let wouldDowngrade = !cached.isFresh
                    && (videosFetchedAt.map { cached.fetchedAt < $0 } ?? false)
                let isNewer = (videosVersion != cached.version)
                    || (videosFetchedAt.map { cached.fetchedAt > $0 } ?? false)
                if !wouldDowngrade && isNewer {
                    updated.videos = TrendingVideoModeration.listed(cached.videos, policy: appState.moderationPolicy)
                    videosVersion = cached.version
                    videosFetchedAt = cached.fetchedAt
                    changed = true
                }
                videosAreFresh = cached.isFresh
            }
        } else {
            if !updated.videos.isEmpty { changed = true }
            updated.videos = []
            videosVersion = nil
            videosFetchedAt = nil
            videosAreFresh = true
        }

        guard changed || !isSameRequest || wasInvalidated else { return }

        if trendingContent != updated {
            trendingContent = updated
        }
        trendingRequestID = requestID
        trendingTrendsVersion = trendsVersion
        trendingTrendsFetchedAt = trendsFetchedAt
        trendingClusterTrendsVersion = clusterTrendsVersion
        trendingClusterTrendsFetchedAt = clusterTrendsFetchedAt
        trendingVideosVersion = videosVersion
        trendingVideosFetchedAt = videosFetchedAt

        let allEnabledFresh = trendsAreFresh && videosAreFresh
        if allEnabledFresh && !updated.isEmpty {
            trendingLoadedAt = now
            trendingStoreInvalidationVersion = currentInvalidation
            trendingStoreHardInvalidationVersion = currentHardInvalidation
        } else if !isSameRequest || wasInvalidated {
            trendingLoadedAt = nil
            trendingStoreHardInvalidationVersion = currentHardInvalidation
            if wasHardInvalidated {
                trendingStoreInvalidationVersion = nil
            }
        }

        prefetchActiveTimelinePreviews(for: updated, displayScale: displayScale)
    }

    private func prefetchActiveTimelinePreviews(for content: TrendingFeedContent, displayScale: CGFloat?) {
        if !content.trends.isEmpty {
            appState.prefetchTrendingFeedGenerators(for: content.trends)
        }
        if !content.clusterTrends.isEmpty {
            appState.trendingTopicMediaStore.registerClusterTrends(content.clusterTrends)
        }
        guard let displayScale else { return }
        let effectiveSource = ClusterTrendFilter.effectiveSource(
            requested: appState.appSettings.resolvedTrendingTopicsSource,
            clusterTrends: content.clusterTrends,
            isClusterTrendsAvailable: !content.clusterTrends.isEmpty
        )
        switch effectiveSource {
        case .communities where !content.clusterTrends.isEmpty:
            appState.prefetchTopicPreviews(clusterTrends: content.clusterTrends, displayScale: displayScale, owner: .timeline)
        case .communities, .global:
            if !content.trends.isEmpty {
                appState.prefetchTopicPreviews(trends: content.trends, displayScale: displayScale, owner: .timeline)
            }
        }
    }

    private func resetTrendingState() {
        trendingRefreshTask?.cancel()
        trendingRefreshTask = nil
        trendingContent = TrendingFeedContent()
        trendingRequestID = nil
        trendingLoadedAt = nil
        trendingTrendsVersion = nil
        trendingTrendsFetchedAt = nil
        trendingClusterTrendsVersion = nil
        trendingClusterTrendsFetchedAt = nil
        trendingVideosVersion = nil
        trendingVideosFetchedAt = nil
        trendingStoreInvalidationVersion = nil
        trendingStoreHardInvalidationVersion = nil
        trendingInvalidated = false
    }

    /// Whether the current feed is the user's default (first pinned) feed, the only
    /// feed that carries the trending card. See `TrendingFeedEligibility`.
    private func isTrendingEligibleFeed() async -> Bool {
        let pinnedFeeds = (try? await appState.preferencesManager.getPreferences().pinnedFeeds) ?? []
        return TrendingFeedEligibility.isEligible(feed: currentFeedType, pinnedFeeds: pinnedFeeds)
    }

    private func shouldReloadTrending(for requestID: String, now: Date) -> Bool {
        guard trendingRequestID == requestID, let trendingLoadedAt, !trendingInvalidated else { return true }
        if trendingStoreInvalidationVersion != appState.trendingTopicMediaStore.lists.invalidationVersion {
            return true
        }
        // An empty set is what a failed load produces; retry it on the next appear.
        if trendingContent.isEmpty { return true }
        return now.timeIntervalSince(trendingLoadedAt) > Self.trendingMaxAge
    }

    // MARK: - Data Updates
    
    @MainActor
    private func syncPostsFromModelNow() {
        let modelRev = feedModel.currentContentRevision
    let patchRev = feedModel.smartFilterPatchRevision
    let smartFilterPatched = lastSyncedSmartFilterPatchRevision != patchRev
    guard lastSyncedModelRevision != modelRev || smartFilterPatched else { return }
        let modelPosts = feedModel.posts
        lastSyncedModelRevision = modelRev
    lastSyncedSmartFilterPatchRevision = patchRev
        refreshRawFetchedCount()
    if smartFilterPatched {
      let changedIDs = feedModel.lastSmartFilterChangedPostIDs
      pendingSmartFilterChangedPostIDs.formUnion(changedIDs)
      for post in modelPosts where changedIDs.contains(post.id) {
        if let existing = viewModelCache[post.id] {
          existing.updatePost(post)
        }
      }
    }
    guard smartFilterPatched || !Self.samePosts(posts, modelPosts) else { return }
        let oldCount = posts.count
        posts = modelPosts
        cleanupViewModels()
        logger.debug("Updated posts from model: \(oldCount) -> \(self.posts.count) posts")
    }

    /// Updates posts from the feed model, debounced unless `immediate` (user-initiated refresh).
    @MainActor
    private func updatePostsFromModel(immediate: Bool = false) async {
        updateTask?.cancel()
        updateTask = nil

        // Fast O(1) exit when `onPostsChanged` already published the current model revision
    if lastSyncedModelRevision == feedModel.currentContentRevision
      && lastSyncedSmartFilterPatchRevision == feedModel.smartFilterPatchRevision
    {
            return
        }

        if immediate {
            syncPostsFromModelNow()
            return
        }

        updateTask = Task {
            try await Task.sleep(nanoseconds: 50_000_000) // 50ms
            guard !Task.isCancelled else { return }
            syncPostsFromModelNow()
        }

        try? await updateTask?.value
    }

    @MainActor
    func refreshRawFetchedCount() {
        rawFetchedCount = max(feedModel.lastRawFetchedCount, feedModel.posts.count)
    }

    @MainActor
    func clearQuickFiltersAndReload() async {
        let hadQuickFilters = QuickFilterSheet.hasActiveQuickFilters(in: appState.feedFilterSettings)
        QuickFilterSheet.clearQuickFilters(in: appState.feedFilterSettings)
        await reapplyFilters()
        if posts.isEmpty {
            await refresh()
        }
        if !hadQuickFilters && posts.isEmpty {
            appState.toastManager.show(
                ToastItem(
                    message: String(
                        localized: "No quick filters are active. Check Feed Filtering in Settings.",
                        comment: "Toast shown when user taps Clear Quick Filters but posts are hidden by synced or Settings filters"
                    ),
                    icon: "slider.horizontal.3"
                )
            )
        }
    }

    /// Re-applies current filter settings to existing posts
    /// This allows filters to take effect immediately without needing to refresh from server
    @MainActor
    func reapplyFilters() async {
        logger.debug("Reapplying filters to \(self.feedModel.posts.count) posts")

    // The old offer may contain an avatar or count the new policy hides.
    if usesFollowingV2, insertedPostsAreVisible { clearNewPostsIndicator() }
        // Trigger FeedModel to re-process its posts with current filter settings
        let filteredPosts = feedModel.applyFilters(withSettings: appState.feedFilterSettings)
        refreshRawFetchedCount()
        guard !Self.samePosts(posts, filteredPosts) else { return }

        lastSyncedModelRevision = nil
        posts = filteredPosts
        cleanupViewModels()

        logger.debug("Filter reapplication complete - now showing \(self.posts.count) posts")
    }

    /// Drops a deleted post from this feed without waiting for a refresh.
    @MainActor
    private func removePost(withURI uri: String) {
        let matches: (CachedFeedViewPost) -> Bool = { cached in
            cached.postURIString == uri
        }
        guard posts.contains(where: matches) else { return }
        feedModel.posts.removeAll(where: matches)
        if posts.contains(where: matches) {
            lastSyncedModelRevision = nil
            posts.removeAll(where: matches)
            cleanupViewModels()
        }
        logger.debug("Removed deleted post from feed")
    }

    // MARK: - Utility Methods

    /// Gets a post by ID in O(1)
    func post(withID postID: String) -> CachedFeedViewPost? {
        guard let idx = resolvedPostIndexByID()[postID], idx < posts.count else { return nil }
        return posts[idx]
    }

    /// Gets the index of a post by ID in O(1)
    func index(of postID: String) -> Int? {
        resolvedPostIndexByID()[postID]
    }

    /// Checks if a post exists in the current feed in O(1)
    func contains(postID: String) -> Bool {
        resolvedPostIndexByID()[postID] != nil
    }
    
    // MARK: - Data Restoration
    
    /// Restores persisted posts without triggering network requests
    @MainActor
    func restorePersistedPosts(_ posts: [CachedFeedViewPost], cursor: String?) async {
        guard self.posts.isEmpty else {
            logger.debug("Posts already loaded, skipping restoration")
            return
        }
        
        self.posts = posts
        // Restoration races the initial network load; cached rows may show early, but
        // must not mark that in-flight load idle (which lets a duplicate load start).
        if !isLoadingInitialData { self.loadingState = .idle }
        self.hasReachedEnd = false
        
        // Update feed model's posts to match
        await feedModel.restorePersistedPosts(posts, cursor: cursor)
        
        logger.debug("Restored \(posts.count) persisted posts")
    }
    
    // MARK: - iOS 18+ Smart Refresh Methods
    
  /// Smart refresh that preserves scroll position and UI state
  @MainActor
  func smartRefresh() async {
    if usesFollowingV2, feedModel.followingBoundary != nil {
      await checkFollowing(.returned, now: Date())
      return
    }
    // Don't start new tasks if app is in background
    guard !isAppInBackground, !isLoadingInitialData, !isLoading else {
      logger.debug("Skipping smart refresh - app is backgrounded or already loading")
      return
    }

    guard await beginFeedRequest(), !isLoadingInitialData, !isLoading,
      !feedModel.isLoading, !feedModel.isBackgroundRefreshing
    else { return }

    // Cancel any existing tasks
    refreshTask?.cancel()

    // Snapshot current posts before refresh to detect genuinely new posts
    postsBeforeRefresh = posts
    isTrackingNewPosts = false

    refreshTask = Task { await performSmartRefresh() }
    try? await refreshTask?.value
  }

  @MainActor
  private func performSmartRefresh() async {
    guard !Task.isCancelled && !isAppInBackground else { return }

    // Use background refresh strategy to preserve UI continuity
    loadingState = .refreshing
    errorMessage = nil
    hasReachedEnd = false

    logger.debug("Starting smart refresh for feed: \(self.feedType.identifier)")

    // Load fresh data using the feed model
    await feedModel.loadFeed(fetch: feedType, forceRefresh: true, strategy: .backgroundRefresh)

    guard !Task.isCancelled && !isAppInBackground else { return }

    if posts != feedModel.posts {
      posts = feedModel.posts
      cleanupViewModels()
    }
    // Check if feed load encountered an error
    if let error = feedModel.error {
      logger.error("Smart refresh failed: \(error.localizedDescription)")
      errorMessage = UserFacingError.message(
        for: error,
        action: String(localized: "refresh this feed", comment: "Action phrase when smart feed refresh fails")
      )
      loadingState = .error(error)
      return
    }

    // Update posts from the model
    await updatePostsFromModel()
    guard !Task.isCancelled && !isAppInBackground else { return }

    await trackNewPostsAfterRefresh()
    guard !Task.isCancelled && !isAppInBackground else { return }

    // Reset pagination state if needed
    if !feedModel.hasMore {
      hasReachedEnd = true
    }

    logger.debug("Smart refresh completed successfully for feed: \(self.feedType.identifier)")

    if !Task.isCancelled {
      loadingState = .idle
    }
  }

    /// Background refresh that doesn't disrupt the current UI state
    @MainActor
    func backgroundRefresh() async {
    if usesFollowingV2, feedModel.followingBoundary != nil {
      await checkFollowing(.returned, now: Date())
      return
    }
        // Don't start if already refreshing or app is in background
        guard !isAppInBackground, !isLoadingInitialData,
              loadingState != .refreshing,
              loadingState != .loading else {
            logger.debug("Skipping background refresh - conditions not met")
            return
        }
        
        logger.debug("Starting background refresh for feed: \(self.feedType.identifier)")
        
        // Don't change UI loading state for background refresh
        let originalLoadingState = loadingState
        postsBeforeRefresh = posts
        isTrackingNewPosts = false
        
        // Use the feed model's background refresh capability
        await feedModel.loadFeed(fetch: feedType, forceRefresh: false, strategy: .backgroundRefresh)
        
        // Only update if we're not cancelled and app is still active
        guard !isAppInBackground else { return }
        
        // Update posts from the model (this will only update if there are significant changes)
        await updatePostsFromModel()
        guard !Task.isCancelled && !isAppInBackground else { return }

        await trackNewPostsAfterRefresh()
        
        logger.debug("Background refresh completed for feed: \(self.feedType.identifier)")
        
        // Restore original loading state if it wasn't changed by user action
        if loadingState == originalLoadingState {
            loadingState = .idle
        }
    }
    
    /// Whether showing `postID` should load posts a background refresh left
    /// missing between the fresh rows and the rows the reader kept.
    @MainActor
    func hasFeedGap(near postID: String) -> Bool {
        !isAppInBackground && !isCleanedUp && feedModel.hasHeadGap(near: postID)
    }

    /// Loads the missing posts next to `postID` and publishes them in place.
    @MainActor
    func fillFeedGap(near postID: String) async {
        guard hasFeedGap(near: postID) else { return }
        await feedModel.fillHeadGap(near: postID)
        guard !Task.isCancelled, !isAppInBackground, !isCleanedUp else { return }
        await updatePostsFromModel(immediate: true)
    }

    // MARK: - New Posts Tracking
    
    /// Tracks new posts that were added after a refresh
    @MainActor
    private func trackNewPostsAfterRefresh() async {
        logger.debug("🔍 NEW_POSTS_DEBUG: trackNewPostsAfterRefresh called - postsBeforeRefresh.count=\(self.postsBeforeRefresh.count), currentPosts.count=\(self.posts.count), isTrackingNewPosts=\(self.isTrackingNewPosts)")
        
        // Don't show new posts indicator for non-chronological feeds
        guard currentFeedType.isChronological else {
            logger.debug("🔍 NEW_POSTS_DEBUG: Non-chronological feed - skipping new posts tracking")
            clearNewPostsIndicator()
            postsBeforeRefresh.removeAll()
            return
        }
        
        // Prevent multiple calls during the same refresh cycle
        guard !isTrackingNewPosts else {
            logger.debug("🔍 NEW_POSTS_DEBUG: Already tracking new posts - skipping duplicate call")
            return
        }
        
        guard !postsBeforeRefresh.isEmpty else {
            // First load, no previous posts to compare
            logger.debug("🔍 NEW_POSTS_DEBUG: No previous posts to compare - this is first load")
            return
        }
        
        isTrackingNewPosts = true
        defer {
            postsBeforeRefresh.removeAll()
            isTrackingNewPosts = false
        }

    if usesFollowingV2, let previous = postsBeforeRefresh.first {
      offerFollowingPosts(above: previous.id)
      return
    }

    let topFeedPosts = posts.prefix(20).compactMap { (try? $0.feedViewPostBox)?.value }
        let diff = FeedHeadPeekDiff.compute(
            peekedPosts: topFeedPosts,
            against: postsBeforeRefresh,
            maxAvatars: 3
        )

        if diff.newPostsCount > 0 && diff.newPostsCount < 15 {
            applyHeadPeekDiff(diff, now: Date())
            logger.debug("✅ NEW_POSTS_DEBUG: Tracked \(self.newPostsCount) new posts with \(self.newPostsAuthorAvatars.count) unique author avatars - hasNewPosts=\(self.hasNewPosts)")
        } else {
            if diff.newPostsCount >= 15 {
                logger.debug("🔍 NEW_POSTS_DEBUG: Too many new posts (\(diff.newPostsCount)) - likely entire feed changed, not showing indicator")
            } else {
                logger.debug("🔍 NEW_POSTS_DEBUG: No new posts found - clearing indicator")
            }
            clearNewPostsIndicator()
        }
    }

  private func offerRestoredFollowingPosts() {
    guard usesFollowingV2, !isCleanedUp, !isAppInBackground, !Task.isCancelled,
      !appState.isAccountSwitchSuspended, feedModel.error == nil,
      let previous = feedModel.retainedHeadID
    else { return }
    offerFollowingPosts(above: previous)
  }

  func offerFollowingPosts(above previousHead: String) {
    let diff = FollowingRefreshPolicy.offer(
      above: previousHead, posts: posts, policy: appState.moderationPolicy, accountDID: appState.userDID)
    guard diff.newPostsCount > 0 else { return }
    newPostsAuthorAvatars = diff.authorAvatars
    latestNewPostURI = diff.newestPostURI
    showInsertedPosts(count: diff.newPostsCount)
  }

  /// Unlike a speculative head peek, the full inserted range is already on screen.
  func showInsertedPosts(count: Int) {
    guard count > 0 else { return }
    // Even a single short post above the reader deserves a way to jump up.
    insertedPostsAreVisible = true
    isScrolledAwayFromTop = true
    newPostsCount = count
    hasNewPosts = true
    newPostsDetectedTime = Date()
  }

    /// Updates scroll-position awareness for lightweight head peek polling and auto-dismissal near the top.
    @MainActor
    func updateScrollPosition(distanceFromTop: CGFloat) {
        let clamped = max(0, distanceFromTop)
        if clamped >= Self.minScrollOffsetForNewPosts {
            if !isScrolledAwayFromTop {
                isScrolledAwayFromTop = true
            }
    } else if clamped <= newPostsDismissDistance {
            if isScrolledAwayFromTop {
                isScrolledAwayFromTop = false
            }
            if hasNewPosts {
                clearNewPostsIndicator()
            }
        }
    }

    /// Explicitly dismisses the indicator (for example via long-press) and starts the reappear cooldown.
    @MainActor
    func dismissNewPostsIndicator(now: Date = Date()) {
        lastIndicatorDismissDate = now
        dismissedTopPostURI = latestNewPostURI
        clearNewPostsIndicator()
    }
    
    /// Clears the new posts indicator
    @MainActor
    func clearNewPostsIndicator() {
        logger.debug("🔍 NEW_POSTS_DEBUG: clearNewPostsIndicator called - was hasNewPosts=\(self.hasNewPosts)")
        hasNewPosts = false
    insertedPostsAreVisible = false
        newPostsCount = 0
        newPostsAuthorAvatars.removeAll()
        newPostsDetectedTime = nil
        latestNewPostURI = nil
    }
    
  private var newPostsDismissDistance: CGFloat {
    guard insertedPostsAreVisible else { return Self.scrollDismissNewPostsThreshold }
    return usesFollowingV2 ? FollowingRefreshPolicy.settledDistance : 1
  }

    /// Checks if the new posts indicator should be dismissed based on distance from the top.
    @MainActor
    func shouldDismissNewPostsIndicator(for distanceFromTop: CGFloat) -> Bool {
        if let detectedTime = newPostsDetectedTime {
            let timeSinceDetection = Date().timeIntervalSince(detectedTime)
            if timeSinceDetection < 2.0 {
                return false
            }
        }
    return hasNewPosts && distanceFromTop <= newPostsDismissDistance
    }

    /// Applies a computed head peek diff while respecting dismissal cooldown.
    @MainActor
    private func applyHeadPeekDiff(_ diff: FeedHeadPeekDiffResult, now: Date) {
        guard diff.newPostsCount > 0 else {
            clearNewPostsIndicator()
            return
        }

        if let dismissedTopPostURI,
           let newestPostURI = diff.newestPostURI,
           newestPostURI == dismissedTopPostURI,
           now.timeIntervalSince(lastIndicatorDismissDate) < newPostsCooldownInterval {
            logger.debug("⏸️ Skipping new posts alert during dismissal cooldown for \(newestPostURI)")
            return
        }

    insertedPostsAreVisible = false
        newPostsCount = diff.newPostsCount
        newPostsAuthorAvatars = diff.authorAvatars
        hasNewPosts = true
        newPostsDetectedTime = now
        latestNewPostURI = diff.newestPostURI
    }
    
    /// DEBUG: Manually trigger new posts indicator for testing
    @MainActor
    public func debugTriggerNewPostsIndicator(count: Int = 3) {
        logger.debug("🐛 DEBUG: Manually triggering new posts indicator with count=\(count)")
        hasNewPosts = true
        newPostsCount = count
        
        // Use real avatars from current posts if available
        var avatars: [String] = []
        var seenAuthors: Set<String> = []
        for post in posts.prefix(5) {
            guard let feedPost = try? post.feedViewPost else { continue }
            let authorDid = feedPost.post.author.did.didString()
            if !seenAuthors.contains(authorDid) {
                seenAuthors.insert(authorDid)
                if let avatarURL = feedPost.post.author.avatar?.uriString() {
                    avatars.append(avatarURL)
                }
                if avatars.count >= 3 { break }
            }
        }
        
        // Fallback to example avatars if no real ones available
        if avatars.isEmpty {
            avatars = ["https://example.com/avatar1.jpg", "https://example.com/avatar2.jpg"]
        }
        
        newPostsAuthorAvatars = avatars
        logger.debug("🐛 DEBUG: Set hasNewPosts=\(self.hasNewPosts), newPostsCount=\(self.newPostsCount), avatars=\(self.newPostsAuthorAvatars.count)")
        
        // @Observable automatically tracks state changes, no manual notification needed
    }
    
    /// DEBUG: Get current new posts state for debugging
    @MainActor
    func debugGetNewPostsState() -> (hasNewPosts: Bool, count: Int, avatars: Int) {
        return (hasNewPosts: self.hasNewPosts, count: self.newPostsCount, avatars: self.newPostsAuthorAvatars.count)
    }
    
    /// DEBUG: Force refresh and track what happens with real API data
    @MainActor
    func debugForceRefreshAndTrack() async {
        logger.debug("🐛 DEBUG: Force refreshing to test real new posts tracking")
        await refresh()
    }
    
    // MARK: - Scene Phase Coordination (iOS 18+)
    
    /// Returns true only when this manager resumes work it actually suspended.
    /// An active callback after an interrupted persistence save is not a resumption.
    @MainActor
    func handleScenePhaseTransition(_ phase: ScenePhase) async -> Bool {
        guard !isCleanedUp else { return false }
        switch phase {
        case .background:
            guard !isAppInBackground else { return false }
            isAppInBackground = true
            cancelReconnectRetry()

            // Reset only a loading state owned by work canceled here. Initial
            // loads remain owned by their callers across background/active cycles.
            if !isLoadingInitialData {
                if loadingState == .refreshing, refreshTask != nil {
                    loadingState = .idle
                } else if loadingState == .loadingMore, loadMoreTask != nil {
                    loadingState = .idle
                }
                updateTask?.cancel()
                updateTask = nil
            }
            refreshTask?.cancel()
            refreshTask = nil
            loadMoreTask?.cancel()
            loadMoreTask = nil
            stopAutomaticRefreshMonitoring()
            stopHeadPeekMonitoring()
      // A staged range still belongs to this account when it becomes active again.
      if !insertedPostsAreVisible || !usesFollowingV2 { clearNewPostsIndicator() }
            logger.debug("Aggregate background suspended manager-owned feed work")
            return false
        case .active:
            let resumed = isAppInBackground
            isAppInBackground = false
            startAutomaticRefreshMonitoring()
      startHeadPeekMonitoring(trigger: resumed ? .returned : nil)
            // Never clear caller-owned loading state merely because a scene activated.
            return resumed
        case .inactive:
            // Control Center and other temporary interruptions preserve shared work.
            return false
        @unknown default:
            return false
        }
    }

    /// Get associated UIKit controller for restoration coordination
    func getAssociatedUIKitController() -> FeedCollectionViewControllerIntegrated? {
        // This would be set by the UIKit controller when it's created
        // Implementation depends on how you want to establish the connection
        return nil // Placeholder - would need proper implementation
    }
    
    // MARK: - User Action Tracking
    
    /// Marks a user-initiated action to prevent unwanted automatic refreshes
    private func markUserAction() {
        lastUserAction = Date()
        isUserInitiatedAction = true
        logger.debug("Marked user action at \(self.lastUserAction)")
        
        // Reset the flag after cooldown period
        Task {
            try? await Task.sleep(nanoseconds: UInt64(userActionCooldownInterval * 1_000_000_000))
            isUserInitiatedAction = false
        }
    }
    
    /// Checks if enough time has passed since last user action to allow automatic operations
    private func canPerformAutomaticAction() -> Bool {
        let timeSinceLastUserAction = Date().timeIntervalSince(lastUserAction)
        return timeSinceLastUserAction > userActionCooldownInterval
    }
    
    // MARK: - Automatic Refresh
    
    /// Enables or disables background auto-refresh for this feed. Feeds that are
    /// no longer the active one keep their posts but stop polling the network.
    func setAutomaticRefreshEligible(_ eligible: Bool) {
        guard isAutoRefreshEligible != eligible else { return }
        isAutoRefreshEligible = eligible
        if eligible {
            startAutomaticRefreshMonitoring()
      startHeadPeekMonitoring(trigger: .focus)
        } else {
            cancelReconnectRetry()
            stopAutomaticRefreshMonitoring()
            stopHeadPeekMonitoring()
      // A staged range still belongs to this account when it becomes active again.
      if !insertedPostsAreVisible || !usesFollowingV2 { clearNewPostsIndicator() }
        }
    }

    /// Starts at most one lightweight head-peek polling loop for active chronological feeds.
  private func startHeadPeekMonitoring(trigger: FollowingRefreshPolicy.Trigger? = nil) {
        guard headPeekTask == nil,
              isAutoRefreshEligible,
              !isAppInBackground,
              !isCleanedUp,
              currentFeedType.isChronological else { return }

        logger.debug("Starting lightweight head peek monitoring for \(self.feedType.identifier)")

        headPeekTask = Task { @MainActor [weak self] in
      if let trigger { await self?.checkFollowing(trigger, now: Date()) }
            while !Task.isCancelled {
                guard let self else { return }
                let interval = max(0.05, self.headPeekInterval)
                do {
                    try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                await self.performHeadPeekIfEligible()
            }
        }
    }

    private func stopHeadPeekMonitoring() {
        headPeekTask?.cancel()
        headPeekTask = nil
    }

  private var canCheckFollowing: Bool {
    !Task.isCancelled && !isAppInBackground && !isCleanedUp && isAutoRefreshEligible
      && !appState.isAccountSwitchSuspended && !hasInFlightLoad && !feedModel.isLoadingMore
      && !insertedPostsAreVisible && usesFollowingV2
  }

  /// Only commit an offer for the same account and top page that initiated the check.
  private func checkFollowing(_ trigger: FollowingRefreshPolicy.Trigger, now: Date) async {
    guard canCheckFollowing, !followingCheckInFlight, let boundary = feedModel.followingBoundary,
      let head = posts.first, let current = (try? head.feedViewPostBox)?.value,
      FollowingRefreshPolicy.due(
        trigger, now: now, fetchedAt: feedModel.lastRefreshTime,
        lastCheck: followingLastCheck?.boundary == boundary ? followingLastCheck?.date : nil,
        interval: headPeekInterval)
    else { return }

    followingCheckInFlight = true
    defer { followingCheckInFlight = false }
    let latest: AppBskyFeedDefs.FeedViewPost?
    do {
      if let headPeekProvider {
        latest = try await headPeekProvider(.timeline, 1).first
      } else {
        latest = try await feedModel.feedManager.peekFeedHead(fetchType: .timeline, limit: 1).first
      }
    } catch {
      // A failed peek must not advance the freshness clock.
      return
    }
    guard canCheckFollowing, feedModel.followingBoundary == boundary, posts.first?.id == head.id
    else { return }
    guard let latest, latest.post.uri != current.post.uri || latest.reason != current.reason else {
      followingLastCheck = (boundary, now)
      return
    }
    await feedModel.loadFeed(
      fetch: .timeline, forceRefresh: false, strategy: .backgroundRefresh, followingV2: true)
    guard canCheckFollowing, feedModel.error == nil else { return }
    await updatePostsFromModel(immediate: true)
    offerFollowingPosts(above: head.id)
  }

  /// Older servers without a start cursor can still use the Classic lightweight peek.
    @MainActor
    func performHeadPeekIfEligible(now: Date = Date()) async {
    if usesFollowingV2, feedModel.followingBoundary != nil {
      await checkFollowing(.interval, now: now)
      return
    }
        guard !isAppInBackground,
              !isCleanedUp,
              isAutoRefreshEligible,
              currentFeedType.isChronological,
      !insertedPostsAreVisible,
              !appState.isAccountSwitchSuspended,
              !hasInFlightLoad,
              !posts.isEmpty,
              isScrolledAwayFromTop else {
            return
        }

        let requestedFeedType = feedType
        let peekedPosts: [AppBskyFeedDefs.FeedViewPost]
        do {
            if let headPeekProvider {
                peekedPosts = try await headPeekProvider(requestedFeedType, Self.headPeekLimit)
            } else {
                peekedPosts = try await feedModel.feedManager.peekFeedHead(
                    fetchType: requestedFeedType,
                    limit: Self.headPeekLimit
                )
            }
        } catch is CancellationError {
            return
        } catch {
            logger.debug("Lightweight head peek failed for \(requestedFeedType.identifier): \(error.localizedDescription)")
            return
        }

        guard !Task.isCancelled,
              !isAppInBackground,
              !isCleanedUp,
              isAutoRefreshEligible,
              !appState.isAccountSwitchSuspended,
              feedType == requestedFeedType,
      !insertedPostsAreVisible,
              isScrolledAwayFromTop else {
            return
        }

        let diff = FeedHeadPeekDiff.compute(
            peekedPosts: peekedPosts,
            against: posts,
            maxAvatars: 3
        )
        applyHeadPeekDiff(diff, now: now)
    }

    /// Starts at most one monitor, including repeated active/inactive callbacks.
    private func startAutomaticRefreshMonitoring() {
        guard autoRefreshTask == nil, isAutoRefreshEligible, !isAppInBackground, !isCleanedUp else { return }
        logger.debug("Starting automatic refresh monitoring")

        autoRefreshTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: UInt64(FeedConstants.automaticRefreshCheckInterval * 1_000_000_000))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                await self.checkAndPerformAutomaticRefresh()
            }
        }
    }

    private func stopAutomaticRefreshMonitoring() {
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
    }

    /// Checks conditions and performs automatic refresh if appropriate
    private func checkAndPerformAutomaticRefresh() async {
    if usesFollowingV2, feedModel.followingBoundary != nil { return }
        // Don't refresh if app is in background
        guard !isAppInBackground else {
            logger.debug("⏸️ Skipping auto-refresh: app in background")
            return
        }
        
        // Don't refresh if user is actively using the feed
        let timeSinceLastUserAction = Date().timeIntervalSince(lastUserAction)
        guard timeSinceLastUserAction > FeedConstants.userIdleTimeForAutoRefresh else {
            logger.debug("⏸️ Skipping auto-refresh: user active (\(Int(timeSinceLastUserAction))s since last action)")
            return
        }
        
        // Don't refresh if already loading
        guard loadingState == .idle, !isLoadingInitialData else {
            logger.debug("⏸️ Skipping auto-refresh: already loading")
            return
        }
        
        // Check if enough time has passed since last refresh
        guard feedModel.shouldRefreshFeed(minInterval: FeedConstants.minimumRefreshInterval) else {
            logger.debug("⏸️ Skipping auto-refresh: too soon since last refresh")
            return
        }
        
        // All conditions met - perform background refresh
        logger.info("✅ Performing automatic background refresh (idle for \(Int(timeSinceLastUserAction))s)")
        postsBeforeRefresh = posts
        isTrackingNewPosts = false
        
        // Use refreshIfNeeded which returns true if refresh was performed
        let didRefresh = await feedModel.refreshIfNeeded(
            fetch: feedType,
            minInterval: FeedConstants.minimumRefreshInterval
        )
        
        if didRefresh {
            guard !Task.isCancelled, !isCleanedUp, !isAppInBackground,
                  !appState.isAccountSwitchSuspended else { return }
            // Publish whatever the background load accepted into the model.
            await updatePostsFromModel()
            guard !Task.isCancelled, !isCleanedUp, !isAppInBackground,
                  !appState.isAccountSwitchSuspended else { return }
            await trackNewPostsAfterRefresh()
            logger.info("🔄 Automatic refresh completed successfully")
        }
    }
    
    // MARK: - Cleanup
    
    /// Clears all cached data and cancels ongoing tasks
    func cleanup() {
        // Retired managers cannot restart monitoring from a delayed phase callback.
        isCleanedUp = true
        isAppInBackground = true
        cancelReconnectRetry()
        
        // Cancel all tasks
        refreshTask?.cancel()
        loadMoreTask?.cancel()
        updateTask?.cancel()
        trendingRefreshTask?.cancel()
        stopAutomaticRefreshMonitoring()
        stopHeadPeekMonitoring()
        clearNewPostsIndicator()

        // Clear references
        refreshTask = nil
        loadMoreTask = nil
        updateTask = nil

        viewModelCache.removeAll()
        rawFetchedCount = 0
        
        // Unsubscribe from state invalidation events
        appState.stateInvalidationBus.unsubscribe(self)
        if let trendingCacheObserverID {
            appState.trendingTopicMediaStore.lists.removeObserver(trendingCacheObserverID)
            self.trendingCacheObserverID = nil
        }
        
        feedModel.onPostsChanged = nil
        notificationTokens.forEach(NotificationCenter.default.removeObserver)
        notificationTokens.removeAll()
        
        logger.debug("FeedStateManager cleaned up")
    }
    
    isolated deinit {
        if let trendingCacheObserverID {
            appState.trendingTopicMediaStore.lists.removeObserver(trendingCacheObserverID)
        }
        feedModel.onPostsChanged = nil
        notificationTokens.forEach(NotificationCenter.default.removeObserver)
        reconnectRetryTask?.cancel()
        refreshTask?.cancel()
        loadMoreTask?.cancel()
        updateTask?.cancel()
        trendingRefreshTask?.cancel()
        autoRefreshTask?.cancel()
        logger.debug("FeedStateManager deallocated")
    }
    
    // MARK: - Feed Type Updates
    
    /// Updates shared feed data. Viewport preservation belongs to the originating scene.
    @MainActor
    func updateFetchType(_ newFetchType: FetchType) async {
        guard newFetchType.identifier != self.feedType.identifier else {
            logger.debug("Feed type unchanged, no update needed")
            return
        }
        
        logger.debug("Updating feed type from \(self.feedType.identifier) to \(newFetchType.identifier)")
        
        // Mark this as a user-initiated action
        markUserAction()
        
        // Cancel any ongoing operations
        refreshTask?.cancel()
        loadMoreTask?.cancel()
        updateTask?.cancel()
        stopHeadPeekMonitoring()
        clearNewPostsIndicator()
        dismissedTopPostURI = nil
        lastIndicatorDismissDate = .distantPast
        isScrolledAwayFromTop = false
        
        cancelReconnectRetry()

        // Update the feed type
        self.feedType = newFetchType
    followingLastCheck = nil
        resetTrendingState()
        startHeadPeekMonitoring()
        
        // Update the feed model's fetch type via its manager
        feedModel.feedManager.updateFetchType(newFetchType)
        
        // Clear current state
        loadingState = .idle
        hasReachedEnd = false
        errorMessage = nil
        
        // Keep existing ViewModels if they're for the same posts
        // This prevents UI state loss when switching between feeds with overlapping content
        
        // Load new feed data
        await loadInitialData()
    }
}

// MARK: - Error Handling

extension FeedStateManager {
    /// User-friendly error message
    var displayErrorMessage: String {
        switch loadingState {
        case .error(let error):
            return error.localizedDescription
        default:
            return errorMessage ?? String(localized: "Unknown error", comment: "Fallback error message when no specific error description is available")
        }
    }
    
    /// Whether there's an error that can be retried
    var canRetry: Bool {
        switch loadingState {
        case .error:
            return true
        default:
            return false
        }
    }
}

// MARK: - StateInvalidationSubscriber

extension FeedStateManager {
    /// Handle state invalidation events (restricted to prevent unwanted refreshes)
    func handleStateInvalidation(_ event: StateInvalidationEvent) async {
        switch event {
        case .feedUpdated(let fetchType):
            // Only refresh if this is the same feed type AND user hasn't acted recently
            if fetchType.identifier == self.feedType.identifier && canPerformAutomaticAction() {
                logger.debug("Received feed update for \(fetchType.identifier), refreshing")
                await backgroundRefresh() // Use background refresh to avoid disrupting UI
            } else {
                logger.debug("Skipping feed update refresh - recent user action or different feed")
            }
            
        case .feedListChanged:
            // Feed list changes shouldn't automatically refresh individual feeds
            // The user will refresh when they want to see changes
            logger.debug("Feed list changed, but skipping automatic refresh")
            
        case .accountSwitched:
            cancelReconnectRetry()
            resetTrendingState()
            // Account switches are critical - always clear and reload
            logger.debug("Account switched, clearing and reloading feed")
            posts.removeAll()
            viewModelCache.removeAll()
            rawFetchedCount = 0
            hasReachedEnd = false
            loadingState = .idle // Reset loading state
            errorMessage = nil // Clear any errors
            markUserAction() // Mark as user action since account switch is user-initiated
            
            // Use system flag to bypass user-initiated checks
            await loadInitialDataWithSystemFlag()
            
        case .authenticationCompleted:
            // When authentication completes, load initial data if we don't have any
            if posts.isEmpty {
                logger.debug("Authentication completed, loading initial feed data")
                markUserAction() // Mark as user action since auth completion is user-initiated
                await loadInitialData()
            }
            
        case .postCreated(let post):
            if feedType == .timeline {
                await feedModel.handleStateInvalidation(.postCreated(post))
                if posts != feedModel.posts {
                    posts = feedModel.posts
                    cleanupViewModels()
                }
            }
        case .replyCreated:
            break
        default:
            // Other events don't require action for feed state
            break
        }
    }
    
    /// Check if this feed state manager is interested in specific events
    nonisolated func isInterestedIn(_ event: StateInvalidationEvent) -> Bool {
        switch event {
        case .feedUpdated, .feedListChanged, .accountSwitched, .authenticationCompleted, .postCreated, .replyCreated:
            return true
        default:
            return false
        }
    }
}

// MARK: - Head Peek Diffing

/// Result of comparing freshly peeked or refreshed head posts against the current timeline head.
struct FeedHeadPeekDiffResult: Equatable, Sendable {
    let newPostsCount: Int
    let authorAvatars: [String]
    let newestPostURI: String?

    static let empty = FeedHeadPeekDiffResult(newPostsCount: 0, authorAvatars: [], newestPostURI: nil)
}

/// Pure head-diffing and author-avatar deduplication shared by head peek polling and refresh tracking.
enum FeedHeadPeekDiff {
    @MainActor
    static func compute(
        peekedPosts: [AppBskyFeedDefs.FeedViewPost],
        against currentPosts: [CachedFeedViewPost],
        maxAvatars: Int = 3
    ) -> FeedHeadPeekDiffResult {
        guard !currentPosts.isEmpty, !peekedPosts.isEmpty else { return .empty }

        let existingURIs = Set(
            currentPosts.prefix(50).compactMap { (try? $0.feedViewPostBox)?.value.post.uri.uriString() }
        )
        let mostRecentTimestampBefore: Date =
            (try? currentPosts.first?.feedViewPostBox)?.value.post.indexedAt.date ?? .distantPast

        let newPosts: [AppBskyFeedDefs.FeedViewPost]
        if mostRecentTimestampBefore != .distantPast {
            newPosts = peekedPosts.filter { candidate in
                let uri = candidate.post.uri.uriString()
                guard !existingURIs.contains(uri) else { return false }
                return candidate.post.indexedAt.date > mostRecentTimestampBefore
            }
        } else {
            let existingIDs = Set(currentPosts.prefix(50).map(\.id))
            var collected: [AppBskyFeedDefs.FeedViewPost] = []
            for candidate in peekedPosts {
                let uri = candidate.post.uri.uriString()
                if existingURIs.contains(uri) || existingIDs.contains(uri) {
                    break
                }
                collected.append(candidate)
            }
            newPosts = collected
        }

        guard !newPosts.isEmpty else { return .empty }

        var authorAvatars: [String] = []
        var seenAuthors: Set<String> = []
        for post in newPosts {
            let authorDid = post.post.author.did.didString()
            if seenAuthors.insert(authorDid).inserted {
                if let avatarURL = post.post.author.avatar?.uriString(), !avatarURL.isEmpty {
                    authorAvatars.append(avatarURL)
                }
                if authorAvatars.count >= maxAvatars {
                    break
                }
            }
        }

        return FeedHeadPeekDiffResult(
            newPostsCount: newPosts.count,
            authorAvatars: authorAvatars,
            newestPostURI: newPosts.first?.post.uri.uriString()
        )
    }
}

// MARK: - Preview Support

extension FeedStateManager {
    /// Creates a preview instance for SwiftUI previews
    static func preview(posts: [CachedFeedViewPost] = []) -> FeedStateManager {
        // This would need to be implemented with mock dependencies
        // For now, we'll use the actual dependencies
        fatalError("Preview not implemented - use actual dependencies")
    }
}
