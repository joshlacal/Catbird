//
//  FeedPostViewModel.swift
//  Catbird
//
//  Created by Claude on 7/18/25.
//
//  @Observable ViewModel for individual feed posts that persists across cell reuse
//

import AppIntents
import Foundation
import SwiftUI
import Petrel
import os

/// A value snapshot survives in-place SwiftData mutations. Cache bookkeeping such
/// as pagination cursors and timestamps must not invalidate a rendered row.
struct FeedPostContentSignature: Hashable {
    let serializedPost: Data
    let serializedSliceItems: Data?
    let threadDisplayMode: String?
    let threadPostCount: Int?
    let threadHiddenCount: Int?
    let isPartOfThread: Bool
    let isIncompleteThread: Bool
    let isTemporary: Bool
    let isRepost: Bool
    let repostIndexedAt: Date?
    let smartFilterCollapseRuleID: String?
    let isSmartFilterPending: Bool
    let intentHiddenRuleText: String?
    let isIntentDemoted: Bool
    private let precomputedHash: Int

    init(_ post: CachedFeedViewPost) {
        let serializedPost = post.serializedPost
        let serializedSliceItems = post.serializedSliceItems
        let threadDisplayMode = post.threadDisplayMode
        let threadPostCount = post.threadPostCount
        let threadHiddenCount = post.threadHiddenCount
        let isPartOfThread = post.isPartOfThread
        let isIncompleteThread = post.isIncompleteThread
        let isTemporary = post.isTemporary
        let isRepost = post.isRepost
        let repostIndexedAt = post.repostIndexedAt
        let smartFilterCollapseRuleID = post.smartFilterCollapseRuleID
        let isSmartFilterPending = post.isSmartFilterPending
        let intentHiddenRuleText = post.intentHiddenRuleText
        let isIntentDemoted = post.isIntentDemoted

        self.serializedPost = serializedPost
        self.serializedSliceItems = serializedSliceItems
        self.threadDisplayMode = threadDisplayMode
        self.threadPostCount = threadPostCount
        self.threadHiddenCount = threadHiddenCount
        self.isPartOfThread = isPartOfThread
        self.isIncompleteThread = isIncompleteThread
        self.isTemporary = isTemporary
        self.isRepost = isRepost
        self.repostIndexedAt = repostIndexedAt
        self.smartFilterCollapseRuleID = smartFilterCollapseRuleID
        self.isSmartFilterPending = isSmartFilterPending
        self.intentHiddenRuleText = intentHiddenRuleText
        self.isIntentDemoted = isIntentDemoted

        var hasher = Hasher()
        hasher.combine(serializedPost)
        hasher.combine(serializedSliceItems)
        hasher.combine(threadDisplayMode)
        hasher.combine(threadPostCount)
        hasher.combine(threadHiddenCount)
        hasher.combine(isPartOfThread)
        hasher.combine(isIncompleteThread)
        hasher.combine(isTemporary)
        hasher.combine(isRepost)
        hasher.combine(repostIndexedAt)
        hasher.combine(smartFilterCollapseRuleID)
        hasher.combine(isSmartFilterPending)
        hasher.combine(intentHiddenRuleText)
        hasher.combine(isIntentDemoted)
        self.precomputedHash = hasher.finalize()
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(precomputedHash)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.precomputedHash == rhs.precomputedHash
            && lhs.serializedPost.count == rhs.serializedPost.count
            && lhs.isPartOfThread == rhs.isPartOfThread
            && lhs.isIncompleteThread == rhs.isIncompleteThread
            && lhs.isTemporary == rhs.isTemporary
            && lhs.isRepost == rhs.isRepost
            && lhs.isSmartFilterPending == rhs.isSmartFilterPending
            && lhs.isIntentDemoted == rhs.isIntentDemoted
            && lhs.threadPostCount == rhs.threadPostCount
            && lhs.threadHiddenCount == rhs.threadHiddenCount
            && lhs.repostIndexedAt == rhs.repostIndexedAt
            && lhs.threadDisplayMode == rhs.threadDisplayMode
            && lhs.smartFilterCollapseRuleID == rhs.smartFilterCollapseRuleID
            && lhs.intentHiddenRuleText == rhs.intentHiddenRuleText
            && lhs.serializedSliceItems == rhs.serializedSliceItems
            && lhs.serializedPost == rhs.serializedPost
    }

    /// Fast equality check against a live `CachedFeedViewPost` without SipHashing `serializedPost`
    /// when `Data` shares the same CoW backing buffer.
    func matches(_ post: CachedFeedViewPost) -> Bool {
        isPartOfThread == post.isPartOfThread
            && isIncompleteThread == post.isIncompleteThread
            && isTemporary == post.isTemporary
            && isRepost == post.isRepost
            && isSmartFilterPending == post.isSmartFilterPending
            && isIntentDemoted == post.isIntentDemoted
            && threadPostCount == post.threadPostCount
            && threadHiddenCount == post.threadHiddenCount
            && repostIndexedAt == post.repostIndexedAt
            && threadDisplayMode == post.threadDisplayMode
            && smartFilterCollapseRuleID == post.smartFilterCollapseRuleID
            && intentHiddenRuleText == post.intentHiddenRuleText
            && serializedSliceItems == post.serializedSliceItems
            && serializedPost == post.serializedPost
    }
}

@Observable
final class FeedPostViewModel {
    // MARK: - Properties
    
    /// The current post data
    private(set) var post: CachedFeedViewPost
    @ObservationIgnored private(set) var contentSignature: FeedPostContentSignature
    
    /// UI state that persists across cell reuse
    var isBookmarked = false
    var showingReplySheet = false
    var showingRepostSheet = false
    var showingShareSheet = false
    var showingReportSheet = false
    var showingMuteSheet = false
    var showingFullText = false
    
    /// Interaction state
    private(set) var isLikeInProgress = false
    private(set) var isRepostInProgress = false
    private(set) var isBookmarkInProgress = false
    private(set) var isMuteInProgress = false
    private(set) var isBlockInProgress = false
    
    /// Performance tracking
    private(set) var interactionCount = 0
    private(set) var lastInteractionTime: Date?
    
    /// Cached computed properties for performance
    private var _displayText: String?
    private var _truncatedText: String?
    private var _authorDisplayName: String?
    private var _timeAgoString: String?
    private var _hasMedia: Bool?
    private var _isThread: Bool?

    
    // MARK: - Dependencies
    
    private weak var appState: AppState?
    private let logger = Logger(subsystem: "blue.catbird", category: "PostViewModel")
    
    // MARK: - Initialization

    init(post: CachedFeedViewPost, appState: AppState? = nil) {
        self.post = post
        self.contentSignature = FeedPostContentSignature(post)
        self.appState = appState

        // Initialize bookmark state from preferences
        self.isBookmarked = checkBookmarkState()
    }

    /// Accessor for feedViewPost from the cached post's EquatableBox
    private var feedViewPost: AppBskyFeedDefs.FeedViewPost? {
        (try? post.feedViewPostBox)?.value
    }
    
    // MARK: - Data Updates
    
    /// Updates the post data while preserving UI state
    func updatePost(_ newPost: CachedFeedViewPost) {
        guard newPost.id == post.id else {
            logger.error("Attempted to update FeedPostViewModel with different post ID")
            return
        }

        if contentSignature.matches(newPost) { return }
        let newSignature = FeedPostContentSignature(newPost)

        // Assign the new data before recomputing derived properties. Reading the
        // old post here used to refill the decoded cache with stale viewer state.
        post = newPost
        contentSignature = newSignature
        clearAllCache()

        // Update bookmark state from preferences
        self.isBookmarked = checkBookmarkState()
    }
    
    // MARK: - Computed Properties
    
    /// Display text with caching for performance
    var displayText: String {
        if let cached = _displayText {
            return cached
        }

        let text = extractTextFromRecord(feedViewPost?.post.record)
        _displayText = text
        return text
    }
    
    /// Truncated display text for feed views
    var truncatedText: String {
        if let cached = _truncatedText {
            return cached
        }
        
        let text = displayText
        let maxLength = 280
        let truncated = text.count > maxLength 
            ? String(text.prefix(maxLength)) + "…"
            : text
        _truncatedText = truncated
        return truncated
    }
    
    /// Author display name with caching
    var authorDisplayName: String {
        if let cached = _authorDisplayName {
            return cached
        }

        guard let fvp = feedViewPost else {
            let fallback = String(localized: "Unknown", comment: "Fallback author display name when post data is unavailable")
            _authorDisplayName = fallback
            return fallback
        }

        let name = fvp.post.author.displayName ?? fvp.post.author.handle.description
        _authorDisplayName = name
        return name
    }
    
    /// Time ago string with caching
    var timeAgoString: String {
        if let cached = _timeAgoString {
            return cached
        }

        guard let fvp = feedViewPost else {
            let nowText = String(localized: "now", comment: "Timestamp label for a post created less than a minute ago")
            _timeAgoString = nowText
            return nowText
        }

        let timeAgo = formatTimeAgo(from: fvp.post.indexedAt.iso8601String)
        _timeAgoString = timeAgo
        return timeAgo
    }

    /// Whether the post has media content
    var hasMedia: Bool {
        if let cached = _hasMedia {
            return cached
        }

        guard let fvp = feedViewPost else {
            _hasMedia = false
            return false
        }

        let hasMediaContent = fvp.post.embed != nil
        _hasMedia = hasMediaContent
        return hasMediaContent
    }

    /// Whether this is part of a thread
    var isThread: Bool {
        if let cached = _isThread {
            return cached
        }

        guard let fvp = feedViewPost else {
            _isThread = false
            return false
        }

        let isThreadPost = fvp.reply != nil
        _isThread = isThreadPost
        return isThreadPost
    }


    /// Current like state from PostShadowManager
    var isLiked: Bool {
        guard let viewer = feedViewPost?.post.viewer else {
            return false
        }
        return viewer.like != nil
    }

    /// Current repost state from PostShadowManager
    var isReposted: Bool {
        guard let viewer = feedViewPost?.post.viewer else {
            return false
        }
        return viewer.repost != nil
    }

    /// Current like count from PostShadowManager
    var likeCount: Int {
        feedViewPost?.post.likeCount ?? 0
    }

    /// Current repost count from PostShadowManager
    var repostCount: Int {
        feedViewPost?.post.repostCount ?? 0
    }

    /// Current reply count from PostShadowManager
    var replyCount: Int {
        feedViewPost?.post.replyCount ?? 0
    }
    
    // MARK: - UI Actions
    
    /// Shows the reply sheet
    func showReplySheet() {
        showingReplySheet = true
        logger.debug("Showing reply sheet for post: \(self.post.id)")
    }
    
    /// Shows the repost sheet
    func showRepostSheet() {
        showingRepostSheet = true
        logger.debug("Showing repost sheet for post: \(self.post.id)")
    }
    
    /// Shows the share sheet
    func showShareSheet() {
        showingShareSheet = true
        trackInteraction()
        logger.debug("Showing share sheet for post: \(self.post.id)")
    }
    
    /// Shows the report sheet
    func showReportSheet() {
        showingReportSheet = true
        trackInteraction()
        logger.debug("Showing report sheet for post: \(self.post.id)")
    }
    
    /// Shows the mute sheet
    func showMuteSheet() {
        showingMuteSheet = true
        trackInteraction()
        logger.debug("Showing mute sheet for post: \(self.post.id)")
    }
    
    /// Toggles full text display
    func toggleFullText() {
        showingFullText.toggle()
        trackInteraction()
        logger.debug("Full text display toggled for post: \(self.post.id)")
    }
    
    // MARK: - Post Interactions
    
    /// Toggles the like state of the post
    @MainActor
    func toggleLike() async {
        guard let appState = appState,
              !isLikeInProgress else { return }

        isLikeInProgress = true
        defer { isLikeInProgress = false }

        trackInteraction()

        // Perform actual like/unlike operation
        guard let fvp = feedViewPost else {
            logger.error("Missing feedViewPost when toggling like for: \(self.post.id, privacy: .public)")
            return
        }

        let postUri = fvp.post.uri.uriString()
        let currentlyLiked = isLiked
        let newLikedState = !currentlyLiked
        
        // Update shadow state optimistically
        await appState.postShadowManager.setLiked(postUri: postUri, isLiked: newLikedState)
        
        // Perform server operation
        do {
            if newLikedState {
                try await performLike(source: appState)
                donateIntent {
                    var intent = LikePostIntent()
                    intent.post = PostEntity(from: fvp.post)
                    return intent
                }
            } else {
                try await performUnlike()
            }
        } catch {
            // Rollback shadow state on error
            await appState.postShadowManager.setLiked(postUri: postUri, isLiked: currentlyLiked)
            logger.error("Like operation failed: \(error.localizedDescription)")
        }
        
        logger.debug("Like toggled for post: \(self.post.id)")
    }
    
    /// Toggles the repost state of the post
    @MainActor
    func toggleRepost() async {
        guard let appState = appState,
              !isRepostInProgress else { return }

        isRepostInProgress = true
        defer { isRepostInProgress = false }

        trackInteraction()

        // Perform actual repost/unrepost operation
        guard let fvp = feedViewPost else {
            logger.error("Missing feedViewPost when toggling repost for: \(self.post.id, privacy: .public)")
            return
        }

        let postUri = fvp.post.uri.uriString()
        let currentlyReposted = isReposted
        let newRepostedState = !currentlyReposted
        
        // Update shadow state optimistically
        await appState.postShadowManager.setReposted(postUri: postUri, isReposted: newRepostedState)
        
        // Perform server operation
        do {
            if newRepostedState {
                try await performRepost(source: appState)
                donateIntent {
                    var intent = RepostPostIntent()
                    intent.post = PostEntity(from: fvp.post)
                    return intent
                }
            } else {
                try await performUnrepost()
            }
        } catch {
            // Rollback shadow state on error
            await appState.postShadowManager.setReposted(postUri: postUri, isReposted: currentlyReposted)
            logger.error("Repost operation failed: \(error.localizedDescription)")
        }
        
        logger.debug("Repost toggled for post: \(self.post.id)")
    }

    private func donateIntent(_ makeIntent: @escaping @Sendable () -> some AppIntent) {
        #if os(iOS)
        Task.detached(priority: .background) {
            _ = try? await makeIntent().donate()
        }
        #endif
    }
    
    /// Toggles the bookmark state of the post
    @MainActor
    func toggleBookmark() async {
        guard let appState = appState,
              !isBookmarkInProgress else { return }

        isBookmarkInProgress = true
        defer { isBookmarkInProgress = false }

        trackInteraction()

        // Perform actual bookmark operation
        guard let fvp = feedViewPost else {
            logger.error("Missing feedViewPost when toggling bookmark for: \(self.post.id, privacy: .public)")
            return
        }

        let postUri = fvp.post.uri
        let postCid = fvp.post.cid
        let currentlyBookmarked = isBookmarked
        let newBookmarkState = !currentlyBookmarked
        
        // Update local state optimistically
        isBookmarked = newBookmarkState
        
        // Update shadow state optimistically
        await appState.postShadowManager.setBookmarked(postUri: postUri.uriString(), isBookmarked: newBookmarkState)
        
        // Perform server operation
        do {
            guard let client = appState.atProtoClient else {
                throw PostInteractionError.clientUnavailable
            }
            
            if newBookmarkState {
                _ = try await appState.bookmarksManager.createBookmark(
                    postUri: postUri,
                    postCid: postCid,
                    client: client
                )
            } else {
                try await appState.bookmarksManager.deleteBookmark(
                    postUri: postUri,
                    client: client
                )
            }
        } catch {
            // Rollback on error
            isBookmarked = currentlyBookmarked
            await appState.postShadowManager.setBookmarked(postUri: postUri.uriString(), isBookmarked: currentlyBookmarked)
            logger.error("Bookmark operation failed: \(error.localizedDescription)")
            appState.toastManager.showError(
                error,
                action: newBookmarkState
                    ? String(
                        localized: "bookmark this post",
                        comment: "Action phrase when bookmarking a post fails."
                    )
                    : String(
                        localized: "remove this bookmark",
                        comment: "Action phrase when removing a post bookmark fails."
                    )
            )
        }
        
        logger.debug("Bookmark toggled for post: \(self.post.id)")
    }
    
    /// Mutes the post author
    @MainActor
    func muteAuthor() async {
        guard let appState,
              !isMuteInProgress else { return }

        isMuteInProgress = true
        defer { isMuteInProgress = false }

        trackInteraction()

        guard let fvp = feedViewPost else {
            logger.error("Missing feedViewPost when muting author for: \(self.post.id, privacy: .public)")
            return
        }
        do {
            try await performMuteAuthor()
            logger.debug("Successfully muted author: \(fvp.post.author.handle)")
        } catch {
            logger.error("Mute operation failed: \(error.localizedDescription)")
            appState.toastManager.showError(
                error,
                action: String(
                    localized: "mute this account",
                    comment: "Action phrase when muting an author fails."
                )
            )
        }
    }

    /// Blocks the post author
    @MainActor
    func blockAuthor() async {
        guard let appState,
              !isBlockInProgress else { return }

        isBlockInProgress = true
        defer { isBlockInProgress = false }

        trackInteraction()

        guard let fvp = feedViewPost else {
            logger.error("Missing feedViewPost when blocking author for: \(self.post.id, privacy: .public)")
            return
        }
        do {
            try await performBlockAuthor()
            logger.debug("Successfully blocked author: \(fvp.post.author.handle)")
        } catch {
            logger.error("Block operation failed: \(error.localizedDescription)")
            appState.toastManager.showError(
                error,
                action: String(
                    localized: "block this account",
                    comment: "Action phrase when blocking an author fails."
                )
            )
        }
    }

    // MARK: - Navigation

    /// Navigates to the post detail view
    func navigateToPost(navigationPath: Binding<NavigationPath>) {
        guard let fvp = feedViewPost else {
            logger.error("Missing feedViewPost when navigating to post for: \(self.post.id, privacy: .public)")
            return
        }

        navigationPath.wrappedValue.append(NavigationDestination.post(fvp.post.uri))
        logger.debug("Navigating to post: \(self.post.id)")
    }

    /// Navigates to the author's profile
    func navigateToProfile(navigationPath: Binding<NavigationPath>) {
        guard let fvp = feedViewPost else {
            logger.error("Missing feedViewPost when navigating to profile for: \(self.post.id, privacy: .public)")
            return
        }

        navigationPath.wrappedValue.append(NavigationDestination.profile(fvp.post.author.did.didString()))
        logger.debug("Navigating to profile: \(fvp.post.author.handle)")
    }
    
    // MARK: - Cleanup
    
    /// Clears cached properties for memory management
    func clearCache() {
        clearAllCache()
    }

    /// Relative labels age even when a server post is unchanged.
    func invalidateRelativeTime() {
        _timeAgoString = nil
    }
    
    /// Clears all cached properties
    private func clearAllCache() {
        _displayText = nil
        _truncatedText = nil
        _authorDisplayName = nil
        _timeAgoString = nil
        _hasMedia = nil
        _isThread = nil
    }
    
    /// Tracks user interaction for analytics
    private func trackInteraction() {
        interactionCount += 1
        lastInteractionTime = Date()
    }
    
    // MARK: - Helper Methods
    
    /// Extracts text from AT Protocol record
    private func extractTextFromRecord(_ record: ATProtocolUnknown?) -> String {
        guard let record else { return "" }

        if let postRecord = record.decoded(AppBskyFeedPost.self) {
            return postRecord.text
        }

        return ""
    }
    
    /// Checks the current bookmark state from viewer state
    private func checkBookmarkState() -> Bool {
        (try? post.feedViewPostBox)?.value.post.viewer?.bookmarked ?? false
    }

    private static let iso8601Formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    /// Formats date as time ago string
    private func formatTimeAgo(from iso8601String: String) -> String {
        guard let date = Self.iso8601Formatter.date(from: iso8601String) else {
            return String(localized: "now", comment: "Timestamp label for a post created less than a minute ago")
        }

        let interval = Date().timeIntervalSince(date)

        if interval < 60 {
            return String(localized: "now", comment: "Timestamp label for a post created less than a minute ago")
        } else if interval < 3600 {
            let minutes = Int(interval / 60)
            return String(localized: "\(minutes)m", comment: "Compact relative time in minutes — variable is the number of minutes")
        } else if interval < 86400 {
            let hours = Int(interval / 3600)
            return String(localized: "\(hours)h", comment: "Compact relative time in hours — variable is the number of hours")
        } else if interval < 604800 {
            let days = Int(interval / 86400)
            return String(localized: "\(days)d", comment: "Compact relative time in days — variable is the number of days")
        } else {
            let weeks = Int(interval / 604800)
            return String(localized: "\(weeks)w", comment: "Compact relative time in weeks — variable is the number of weeks")
        }
    }
    
    /// Performs the actual like operation on the server
    @MainActor
    private func performLike(source: AppState) async throws {
        guard appState === source, let client = source.atProtoClient else {
            throw PostInteractionError.clientUnavailable
        }
        try source.ageAccess.require(.generalContent)

        guard let fvp = feedViewPost else {
            logger.error("Missing feedViewPost while performing like for: \(self.post.id, privacy: .public)")
            throw PostInteractionError.clientUnavailable
        }

        let postRef = ComAtprotoRepoStrongRef(
            uri: fvp.post.uri,
            cid: fvp.post.cid
        )
        
        let like = AppBskyFeedLike(
            subject: postRef,
            createdAt: ATProtocolDate(date: Date()),
            via: nil
        )
        
        let did = try await client.getDid()
        guard !Task.isCancelled, appState === source, source.atProtoClient === client,
              !source.isAccountSwitchSuspended, did == source.userDID else { throw CancellationError() }
        try source.ageAccess.require(.generalContent)
        let (responseCode, _) = try await client.com.atproto.repo.createRecord(
            input: ComAtprotoRepoCreateRecord.Input(
                repo: ATIdentifier(string: did),
                collection: AppBskyFeedLike.typeNSID,
                record: ATProtocolUnknown.record(like)
            )
        )
        
        guard responseCode >= 200 && responseCode < 300 else {
            throw PostInteractionError.serverError(responseCode)
        }

        logger.debug("Successfully liked post: \(self.post.id)")
    }

    /// Performs the actual unlike operation on the server
    private func performUnlike() async throws {
        guard let client = appState?.atProtoClient else {
            throw PostInteractionError.clientUnavailable
        }

        guard let fvp = feedViewPost else {
            logger.error("Missing feedViewPost while performing unlike for: \(self.post.id, privacy: .public)")
            throw PostInteractionError.clientUnavailable
        }

        guard let likeUri = fvp.post.viewer?.like else {
            throw PostInteractionError.clientUnavailable
        }
        
        // Parse the like URI to get the record key
        let likeURI = likeUri.uriString()
        guard let recordKey = likeURI.components(separatedBy: "/").last else {
            throw PostInteractionError.invalidURI
        }
        
        let (responseCode, _) = try await client.com.atproto.repo.deleteRecord(
            input: ComAtprotoRepoDeleteRecord.Input(
                repo: ATIdentifier(string: try client.getDid()),
                collection: AppBskyFeedLike.typeNSID,
                rkey: RecordKey(keyString: recordKey)
            )
        )
        
        guard responseCode >= 200 && responseCode < 300 else {
            throw PostInteractionError.serverError(responseCode)
        }

        logger.debug("Successfully unliked post: \(self.post.id)")
    }

    /// Performs the actual repost operation on the server
    @MainActor
    private func performRepost(source: AppState) async throws {
        guard appState === source, let client = source.atProtoClient else {
            throw PostInteractionError.clientUnavailable
        }
        try source.ageAccess.require(.generalContent)

        guard let fvp = feedViewPost else {
            logger.error("Missing feedViewPost while performing repost for: \(self.post.id, privacy: .public)")
            throw PostInteractionError.clientUnavailable
        }

        let postRef = ComAtprotoRepoStrongRef(
            uri: fvp.post.uri,
            cid: fvp.post.cid
        )
        
        let repost = AppBskyFeedRepost(
            subject: postRef,
            createdAt: ATProtocolDate(date: Date()),
            via: nil
        )
        
        let did = try await client.getDid()
        guard !Task.isCancelled, appState === source, source.atProtoClient === client,
              !source.isAccountSwitchSuspended, did == source.userDID else { throw CancellationError() }
        try source.ageAccess.require(.generalContent)
        let (responseCode, _) = try await client.com.atproto.repo.createRecord(
            input: ComAtprotoRepoCreateRecord.Input(
                repo: ATIdentifier(string: did),
                collection: AppBskyFeedRepost.typeNSID,
                record: ATProtocolUnknown.record(repost)
            )
        )
        
        guard responseCode >= 200 && responseCode < 300 else {
            throw PostInteractionError.serverError(responseCode)
        }
        
        logger.debug("Successfully reposted post: \(self.post.id)")
    }

    /// Performs the actual unrepost operation on the server
    private func performUnrepost() async throws {
        guard let client = appState?.atProtoClient else {
            throw PostInteractionError.clientUnavailable
        }

        guard let fvp = feedViewPost else {
            logger.error("Missing feedViewPost while performing unrepost for: \(self.post.id, privacy: .public)")
            throw PostInteractionError.clientUnavailable
        }

        guard let repostUri = fvp.post.viewer?.repost else {
            throw PostInteractionError.clientUnavailable
        }
        
        // Parse the repost URI to get the record key
        let repostURI = repostUri.uriString()
        guard let recordKey = repostURI.components(separatedBy: "/").last else {
            throw PostInteractionError.invalidURI
        }
        
        let (responseCode, _) = try await client.com.atproto.repo.deleteRecord(
            input: ComAtprotoRepoDeleteRecord.Input(
                repo: ATIdentifier(string: try client.getDid()),
                collection: AppBskyFeedRepost.typeNSID,
                rkey: RecordKey(keyString: recordKey)
            )
        )
        
        guard responseCode >= 200 && responseCode < 300 else {
            throw PostInteractionError.serverError(responseCode)
        }

        logger.debug("Successfully unreposted post: \(self.post.id)")
    }
    
    /// Performs the actual mute operation on the server
    private func performMuteAuthor() async throws {
        guard let appState, let fvp = feedViewPost else {
            throw PostInteractionError.clientUnavailable
        }
        guard try await appState.graphManager.mute(did: fvp.post.author.did.didString()) else {
            throw PostInteractionError.moderationFailed
        }
        logger.debug("Successfully muted author: \(fvp.post.author.handle)")
    }

    /// Performs the block and updates the shared graph state before refreshing previews.
    private func performBlockAuthor() async throws {
        guard let appState, let fvp = feedViewPost else {
            throw PostInteractionError.clientUnavailable
        }
        guard try await appState.graphManager.block(did: fvp.post.author.did.didString()) else {
            throw PostInteractionError.moderationFailed
        }
        logger.debug("Successfully blocked author: \(fvp.post.author.handle)")
    }

}

// MARK: - Errors

enum PostInteractionError: LocalizedError {
    case clientUnavailable
    case serverError(Int)
    case invalidURI
    case moderationFailed
    case networkError
    case rateLimited
    case unauthorized
    
    var errorDescription: String? {
        switch self {
        case .clientUnavailable:
            return String(localized: "AT Protocol client is not available", comment: "Error when the network client is unavailable during a post interaction")
        case .serverError(let code):
            return String(localized: "Server error: \(code)", comment: "Error when the server returns an HTTP error code — variable is the status code.")
        case .invalidURI:
            return String(localized: "Invalid URI format", comment: "Error when a post URI cannot be parsed")
        case .moderationFailed:
            return String(localized: "Moderation action failed", comment: "Error when muting or blocking an author fails")
        case .networkError:
            return String(localized: "Network connection error", comment: "Error when a network connection problem prevents a post interaction")
        case .rateLimited:
            return String(localized: "Too many requests - please try again later", comment: "Error when rate limited during a post interaction")
        case .unauthorized:
            return String(localized: "Authentication required", comment: "Error when authentication is required for a post interaction")
        }
    }
}

// MARK: - Equatable

extension FeedPostViewModel: Equatable {
    static func == (lhs: FeedPostViewModel, rhs: FeedPostViewModel) -> Bool {
        lhs.post.id == rhs.post.id
    }
}

// MARK: - Hashable

extension FeedPostViewModel: Hashable {
    func hash(into hasher: inout Hasher) {
        hasher.combine(post.id)
    }
}
