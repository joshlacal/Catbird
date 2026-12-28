//
//  FeedPostViewModel.swift
//  Catbird
//
//  Created by Claude on 7/18/25.
//
//  @Observable ViewModel for individual feed posts that persists across cell reuse
//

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
            && lhs.threadPostCount == rhs.threadPostCount
            && lhs.threadHiddenCount == rhs.threadHiddenCount
            && lhs.repostIndexedAt == rhs.repostIndexedAt
            && lhs.threadDisplayMode == rhs.threadDisplayMode
            && lhs.smartFilterCollapseRuleID == rhs.smartFilterCollapseRuleID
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
            && threadPostCount == post.threadPostCount
            && threadHiddenCount == post.threadHiddenCount
            && repostIndexedAt == post.repostIndexedAt
            && threadDisplayMode == post.threadDisplayMode
            && smartFilterCollapseRuleID == post.smartFilterCollapseRuleID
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
    var showingFullText = false

    // MARK: - Dependencies

    private let logger = Logger(subsystem: "blue.catbird", category: "PostViewModel")

    // MARK: - Initialization

    init(post: CachedFeedViewPost) {
        self.post = post
        self.contentSignature = FeedPostContentSignature(post)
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
    }

    // MARK: - Navigation

    /// Navigates to the post detail view
  func navigateToPost(navigationPath: Binding<CatbirdNavigationPath>) {
        guard let fvp = feedViewPost else {
            logger.error("Missing feedViewPost when navigating to post for: \(self.post.id, privacy: .public)")
            return
        }

        navigationPath.wrappedValue.append(NavigationDestination.post(fvp.post.uri))
        logger.debug("Navigating to post: \(self.post.id)")
    }

    /// Relative labels age even when a server post is unchanged.
    func invalidateRelativeTime() {}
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
