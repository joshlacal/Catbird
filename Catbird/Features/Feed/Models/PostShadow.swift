//
//  PostShadow.swift
//  Catbird
//
//  Created by Josh LaCalamito on 10/25/24.
//

import Foundation
import OrderedCollections
import os
import OSLog
import Petrel

/// A shadow state representation for posts
/// Maintains the UI state separate from server state for optimistic updates
struct PostShadow: Equatable, Sendable {
    private(set) var likeUri: ATProtocolURI?
    private(set) var repostUri: ATProtocolURI?
    private(set) var likeDecided: Bool = false
    private(set) var repostDecided: Bool = false
    var bookmarked: Bool?
    var isDeleted: Bool = false
    var pinned: Bool = false
    var embed: AppBskyFeedDefs.PostViewEmbedUnion?

    // Flag to indicate this is an optimistic/temporary post
    var isOptimistic: Bool = false

    /// Whether any non-default modifications exist that alter the post presentation
    var hasModifications: Bool {
        likeDecided || repostDecided || likeUri != nil || repostUri != nil || bookmarked != nil || isDeleted || pinned || embed != nil || isOptimistic
    }

    init(
        likeUri: ATProtocolURI? = nil,
        repostUri: ATProtocolURI? = nil,
        likeDecided: Bool = false,
        repostDecided: Bool = false,
        bookmarked: Bool? = nil,
        isDeleted: Bool = false,
        pinned: Bool = false,
        embed: AppBskyFeedDefs.PostViewEmbedUnion? = nil,
        isOptimistic: Bool = false
    ) {
        self.likeUri = likeUri
        self.repostUri = repostUri
        self.likeDecided = likeDecided
        self.repostDecided = repostDecided
        self.bookmarked = bookmarked
        self.isDeleted = isDeleted
        self.pinned = pinned
        self.embed = embed
        self.isOptimistic = isOptimistic
    }

    /// Explicitly records a user/local decision for liking or unliking
    mutating func decideLike(_ uri: ATProtocolURI?) {
        self.likeUri = uri
        self.likeDecided = true
    }

    /// Explicitly records a user/local decision for reposting or unreposting
    mutating func decideRepost(_ uri: ATProtocolURI?) {
        self.repostUri = uri
        self.repostDecided = true
    }

    /// Reconciles shadow state with server viewer state.
    mutating func hydrateFromServer(
        likeUri serverLikeUri: ATProtocolURI?,
        repostUri serverRepostUri: ATProtocolURI?,
        authoritative: Bool = false
    ) {
        if !likeDecided {
            if authoritative || serverLikeUri != nil || self.likeUri == nil {
                self.likeUri = serverLikeUri
            }
        } else if (self.likeUri != nil) == (serverLikeUri != nil) {
            self.likeDecided = false
            self.likeUri = serverLikeUri
        }

        if !repostDecided {
            if authoritative || serverRepostUri != nil || self.repostUri == nil {
                self.repostUri = serverRepostUri
            }
        } else if (self.repostUri != nil) == (serverRepostUri != nil) {
            self.repostDecided = false
            self.repostUri = serverRepostUri
        }
    }
}

/// Actor for managing post shadow state
/// Maintains a synchronous lock-protected CoW snapshot mirror so `@MainActor` scroll
/// cells and layout passes can read or merge optimistic shadow state in O(1) with zero Task spawns.
actor PostShadowManager {
    private let logger = Logger(subsystem: "blue.catbird", category: "PostShadowManager")

    // MARK: - Properties

    private var continuations: [String: [UUID: AsyncStream<PostShadow?>.Continuation]] = [:]

    // Ordered map of URI -> Shadow state for O(1) lookup and deterministic FIFO eviction
    private var shadows: OrderedDictionary<String, PostShadow> = [:]

    // Synchronous CoW snapshot mirror readable from `@MainActor` / nonisolated contexts without actor hops
    private let snapshotLock = OSAllocatedUnfairLock(initialState: [String: PostShadow]())

    init() {}

    // MARK: - Synchronous Zero-Hop Snapshot Access

    /// Whether any shadow modifications currently exist.
    nonisolated var hasActiveShadows: Bool {
        snapshotLock.withLock { !$0.isEmpty }
    }

    /// Reads the current shadow for `uri` synchronously in O(1) without hopping actors.
    nonisolated func shadowSnapshot(forUri uri: String) -> PostShadow? {
        guard !uri.isEmpty else { return nil }
        return snapshotLock.withLock { $0[uri] }
    }

    /// Merges optimistic/hydrated shadow state into `post` synchronously in O(1) without hopping actors.
    nonisolated func mergeShadowSync(post: AppBskyFeedDefs.PostView) -> AppBskyFeedDefs.PostView {
        let snapshot = snapshotLock.withLock { $0 }
        guard !snapshot.isEmpty else { return post }
        guard let shadow = snapshot[post.uri.uriString()], shadow.hasModifications else {
            return post
        }
        return Self.applyShadow(shadow, to: post)
    }

    /// Batch lookup of shadows for multiple URIs in a single lock acquisition.
    nonisolated func shadowSnapshots(forUris uris: [String]) -> [String: PostShadow] {
        guard !uris.isEmpty else { return [:] }
        let snapshot = snapshotLock.withLock { $0 }
        guard !snapshot.isEmpty else { return [:] }
        var result: [String: PostShadow] = [:]
        for uri in uris {
            if let shadow = snapshot[uri] {
                result[uri] = shadow
            }
        }
        return result
    }

    // MARK: - Shadow Management

    /// Updates shadow state for a post, skipping untouched default entries so hydrating
    /// 400 unliked posts never pollutes the dictionary or wakes observers.
    func updateShadow(forUri uri: String, updates: (inout PostShadow) -> Void) {
        guard !uri.isEmpty else { return }
        let oldShadow = shadows[uri]
        var shadow = oldShadow ?? PostShadow()
        updates(&shadow)

        let effectiveOld = oldShadow ?? PostShadow()
        guard shadow != effectiveOld else { return }

        evictIfNeededForInsertion(uri: uri)
        shadows[uri] = shadow
        snapshotLock.withLock { $0[uri] = shadow }
        notifyObservers(uri: uri, shadow: shadow)
    }

    /// Hydrates a full page of fetched posts in ONE actor hop instead of spawning N TaskGroup tasks.
    func batchHydrateFromServer(
        _ posts: [AppBskyFeedDefs.FeedViewPost],
        authoritative: Bool = true
    ) {
        guard !posts.isEmpty else { return }
        var mutated: [(String, PostShadow)] = []

        for entry in posts {
            let serverLike = entry.post.viewer?.like
            let serverRepost = entry.post.viewer?.repost
            let uri = entry.post.uri.uriString()
            guard !uri.isEmpty else { continue }

            let oldShadow = shadows[uri]
            // Fast path: untouched post with no server like/repost needs zero work
            if oldShadow == nil && serverLike == nil && serverRepost == nil {
                continue
            }

            var shadow = oldShadow ?? PostShadow()
            shadow.hydrateFromServer(
                likeUri: serverLike,
                repostUri: serverRepost,
                authoritative: authoritative
            )
            let effectiveOld = oldShadow ?? PostShadow()
            guard shadow != effectiveOld else { continue }

            evictIfNeededForInsertion(uri: uri)
            shadows[uri] = shadow
            mutated.append((uri, shadow))
        }

        guard !mutated.isEmpty else { return }
        snapshotLock.withLock { dict in
            for (uri, shadow) in mutated {
                dict[uri] = shadow
            }
        }
        for (uri, shadow) in mutated {
            notifyObservers(uri: uri, shadow: shadow)
        }
    }

    private func evictIfNeededForInsertion(uri: String) {
        guard shadows[uri] == nil, shadows.count >= 1000 else { return }
        if let evictIndex = shadows.keys.firstIndex(where: { continuations[$0]?.isEmpty ?? true }) {
            let evictedKey = shadows.keys[evictIndex]
            shadows.remove(at: evictIndex)
            snapshotLock.withLock { _ = $0.removeValue(forKey: evictedKey) }
        }
    }

    /// Gets the current shadow state for a post
    func getShadow(forUri uri: String) -> PostShadow? {
        guard !uri.isEmpty else {
            #if DEBUG
            logger.debug("PostShadowManager: Warning - empty URI provided to getShadow")
            #endif
            return nil
        }
        return shadows[uri]
    }

    /// Removes shadow state for a post
    func removeShadow(forUri uri: String) {
        guard shadows.removeValue(forKey: uri) != nil else { return }
        snapshotLock.withLock { _ = $0.removeValue(forKey: uri) }
        notifyObservers(uri: uri, shadow: nil)
    }

    // MARK: - Observation

    func shadowUpdates(forUri uri: String) -> AsyncStream<PostShadow?> {
        AsyncStream { continuation in
            let id = UUID()
            continuations[uri, default: [:]][id] = continuation
            continuation.yield(getShadow(forUri: uri))
            continuation.onTermination = { [weak self] _ in
                Task { [weak self] in
                    await self?.removeContinuation(id: id, forUri: uri)
                }
            }
        }
    }

    private func removeContinuation(id: UUID, forUri uri: String) {
        continuations[uri]?.removeValue(forKey: id)
        if continuations[uri]?.isEmpty == true {
            continuations.removeValue(forKey: uri)
        }
    }

    private func notifyObservers(uri: String, shadow: PostShadow?) {
        guard let observers = continuations[uri] else { return }
        for continuation in observers.values {
            continuation.yield(shadow)
        }
    }

    // MARK: - Helper Methods for Optimistic Updates

    func isLiked(postUri: String) -> Bool {
        guard let shadow = getShadow(forUri: postUri) else { return false }
        return shadow.likeDecided && shadow.likeUri != nil
    }

    func setLiked(postUri: String, isLiked: Bool) {
        updateShadow(forUri: postUri) { shadow in
            if isLiked {
                if shadow.likeUri == nil {
                    let likeId = UUID().uuidString
                    shadow.decideLike(try? ATProtocolURI(uriString: "at://did:plc:placeholder/app.bsky.feed.like/\(likeId)"))
                } else {
                    shadow.decideLike(shadow.likeUri)
                }
            } else {
                shadow.decideLike(nil)
            }
        }
        if isLiked { donateEngagementToSpotlight(postUri: postUri) }
    }

    private func donateEngagementToSpotlight(postUri: String) {
        Task {
            await SpotlightEntityDonator.shared.donateEngagement(postURI: postUri)
        }
    }

    func isReposted(postUri: String) -> Bool {
        guard let shadow = getShadow(forUri: postUri) else { return false }
        return shadow.repostDecided && shadow.repostUri != nil
    }

    func setReposted(postUri: String, isReposted: Bool) {
        updateShadow(forUri: postUri) { shadow in
            if isReposted {
                if shadow.repostUri == nil {
                    let repostId = UUID().uuidString
                    shadow.decideRepost(try? ATProtocolURI(uriString: "at://did:plc:placeholder/app.bsky.feed.repost/\(repostId)"))
                } else {
                    shadow.decideRepost(shadow.repostUri)
                }
            } else {
                shadow.decideRepost(nil)
            }
        }
        if isReposted { donateEngagementToSpotlight(postUri: postUri) }
    }

    func isBookmarked(postUri: String) -> Bool {
        guard !postUri.isEmpty else {
            #if DEBUG
            logger.debug("PostShadowManager: Warning - empty postUri provided to isBookmarked")
            #endif
            return false
        }
        return getShadow(forUri: postUri)?.bookmarked == true
    }

    func setBookmarked(postUri: String, isBookmarked: Bool) {
        updateShadow(forUri: postUri) { shadow in
            shadow.bookmarked = isBookmarked
        }
        if isBookmarked { donateEngagementToSpotlight(postUri: postUri) }
    }

    // MARK: - Shadow Application

    /// Reconciles server viewer state into the shadow and returns the merged post in a single actor hop.
    func reconcileAndMergeShadow(
        post: AppBskyFeedDefs.PostView, authoritative: Bool = false
    ) -> AppBskyFeedDefs.PostView {
        let uri = post.uri.uriString()
        let serverLike = post.viewer?.like
        let serverRepost = post.viewer?.repost
        if shadows[uri] != nil || serverLike != nil || serverRepost != nil {
            updateShadow(forUri: uri) { shadow in
                shadow.hydrateFromServer(
                    likeUri: serverLike, repostUri: serverRepost, authoritative: authoritative
                )
            }
        }
        guard let shadow = shadows[uri], shadow.hasModifications else {
            return post
        }
        return Self.applyShadow(shadow, to: post)
    }

    /// Merges shadow state with a post to create an updated post view
    func mergeShadow(post: AppBskyFeedDefs.PostView) -> AppBskyFeedDefs.PostView {
        guard !shadows.isEmpty,
              let shadow = shadows[post.uri.uriString()],
              shadow.hasModifications else {
            return post
        }
        return Self.applyShadow(shadow, to: post)
    }

    nonisolated private static func applyShadow(
        _ shadow: PostShadow,
        to post: AppBskyFeedDefs.PostView
    ) -> AppBskyFeedDefs.PostView {
        if shadow.isDeleted {
            return post
        }

        let finalLikeUri: ATProtocolURI?
        let likeCount: Int
        if shadow.likeDecided {
            finalLikeUri = shadow.likeUri
            if shadow.likeUri != nil && post.viewer?.like == nil {
                likeCount = (post.likeCount ?? 0) + 1
            } else if shadow.likeUri == nil && post.viewer?.like != nil {
                likeCount = max(0, (post.likeCount ?? 0) - 1)
            } else {
                likeCount = post.likeCount ?? 0
            }
        } else {
            finalLikeUri = shadow.likeUri ?? post.viewer?.like
            if finalLikeUri != nil && post.viewer?.like == nil {
                likeCount = (post.likeCount ?? 0) + 1
            } else {
                likeCount = post.likeCount ?? 0
            }
        }

        let finalRepostUri: ATProtocolURI?
        let repostCount: Int
        if shadow.repostDecided {
            finalRepostUri = shadow.repostUri
            if shadow.repostUri != nil && post.viewer?.repost == nil {
                repostCount = (post.repostCount ?? 0) + 1
            } else if shadow.repostUri == nil && post.viewer?.repost != nil {
                repostCount = max(0, (post.repostCount ?? 0) - 1)
            } else {
                repostCount = post.repostCount ?? 0
            }
        } else {
            finalRepostUri = shadow.repostUri ?? post.viewer?.repost
            if finalRepostUri != nil && post.viewer?.repost == nil {
                repostCount = (post.repostCount ?? 0) + 1
            } else {
                repostCount = post.repostCount ?? 0
            }
        }

        let quoteCount = post.quoteCount ?? 0
        let viewerState = AppBskyFeedDefs.ViewerState(
            repost: finalRepostUri,
            like: finalLikeUri,
            bookmarked: shadow.bookmarked ?? post.viewer?.bookmarked,
            threadMuted: post.viewer?.threadMuted,
            replyDisabled: post.viewer?.replyDisabled,
            embeddingDisabled: post.viewer?.embeddingDisabled,
            pinned: shadow.pinned,
            knownLikers: post.viewer?.knownLikers
        )

        var finalEmbed = post.embed
        if let shadowEmbed = shadow.embed {
            switch (post.embed, shadowEmbed) {
            case (.appBskyEmbedRecordView, .appBskyEmbedRecordView(let shadowEmbed)):
                finalEmbed = .appBskyEmbedRecordView(shadowEmbed)
            case (.appBskyEmbedRecordWithMediaView, .appBskyEmbedRecordWithMediaView(let shadowEmbed)):
                finalEmbed = .appBskyEmbedRecordWithMediaView(shadowEmbed)
            default:
                break
            }
        }

        return AppBskyFeedDefs.PostView(
            uri: post.uri,
            cid: post.cid,
            author: post.author,
            record: post.record,
            embed: finalEmbed,
            bookmarkCount: post.bookmarkCount,
            replyCount: post.replyCount,
            repostCount: repostCount,
            likeCount: likeCount,
            quoteCount: quoteCount,
            indexedAt: post.indexedAt,
            viewer: viewerState,
            labels: post.labels,
            threadgate: post.threadgate,
            debug: nil
        )
    }

    func updateEmbed(forUri uri: String, embed: AppBskyFeedDefs.PostViewEmbedUnion) {
        updateShadow(forUri: uri) { shadow in
            shadow.embed = embed
        }
    }

    // MARK: - Account Switching

    func clearAll() {
        logger.info("Clearing all shadow state (count: \(self.shadows.count))")
        shadows.removeAll()
        snapshotLock.withLock { $0.removeAll() }

        for (_, observers) in continuations {
            for continuation in observers.values {
                continuation.yield(nil)
            }
        }
        continuations.removeAll()
        logger.debug("Shadow state cleared successfully")
    }
}
