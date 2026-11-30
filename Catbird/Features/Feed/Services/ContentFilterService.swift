import Foundation
import os
import OSLog
import Petrel

/// Thread-safe FIFO ring cache of `ContentFilterService` verdicts keyed by
/// `(postURI, cid, policyRevision)` plus lightweight slice/context discriminators.
final class ContentFilterVerdictCache: @unchecked Sendable {
  static let shared = ContentFilterVerdictCache()

  struct Key: Hashable, Sendable {
    let postURI: String
    let cid: String
    let policyRevision: UInt64
    let replyParentCID: String?
    let replyRootCID: String?
    let repostByDID: String?
    let contextFlags: UInt8
  }

  private struct State {
    var storage: [Key: Bool]
    var ring: [Key?]
    var ringIndex: Int
  }

  private let capacity: Int
  private let lock: OSAllocatedUnfairLock<State>

  init(capacity: Int = 4096) {
    self.capacity = capacity
    self.lock = OSAllocatedUnfairLock(
      initialState: State(
        storage: Dictionary(minimumCapacity: min(capacity, 1024)),
        ring: Array(repeating: nil, count: capacity),
        ringIndex: 0
      )
    )
  }

  @inline(__always)
  func get(_ key: Key) -> Bool? {
    lock.withLock { $0.storage[key] }
  }

  @inline(__always)
  func set(_ verdict: Bool, for key: Key) {
    lock.withLock { state in
      if state.storage[key] == nil {
        if let evicted = state.ring[state.ringIndex] {
          state.storage.removeValue(forKey: evicted)
        }
        state.ring[state.ringIndex] = key
        state.ringIndex = (state.ringIndex + 1) % capacity
      }
      state.storage[key] = verdict
    }
  }

  func invalidate() {
    lock.withLock { state in
      state.storage.removeAll(keepingCapacity: true)
      for i in 0..<capacity { state.ring[i] = nil }
      state.ringIndex = 0
    }
  }
}

/// Centralized service for applying content filtering across all views
/// Ensures consistent filtering in feeds, threads, profiles, and search results
actor ContentFilterService {
  private let logger = Logger(subsystem: "blue.catbird.app", category: "ContentFilterService")

  // MARK: - Public API

  /// Filter an array of FeedViewPost based on user preferences
  func filterFeedViewPosts(
    _ posts: [AppBskyFeedDefs.FeedViewPost],
    settings: FeedTunerSettings
  ) -> [AppBskyFeedDefs.FeedViewPost] {
    filterFeedViewPostsSync(posts, settings: settings)
  }

  /// Synchronous nonisolated batch filter avoiding actor hops from `FeedTuner` or `@MainActor`.
  nonisolated func filterFeedViewPostsSync(
    _ posts: [AppBskyFeedDefs.FeedViewPost],
    settings: FeedTunerSettings
  ) -> [AppBskyFeedDefs.FeedViewPost] {
    guard !posts.isEmpty else { return [] }
    var filtered: [AppBskyFeedDefs.FeedViewPost] = []
    filtered.reserveCapacity(posts.count)

    for post in posts where shouldShowFeedViewPost(post, settings: settings) {
      filtered.append(post)
    }
    return filtered
  }

  /// Filter an array of PostView based on user preferences
  func filterPostViews(
    _ posts: [AppBskyFeedDefs.PostView],
    settings: FeedTunerSettings
  ) -> [AppBskyFeedDefs.PostView] {
    filterPostViewsSync(posts, settings: settings)
  }

  /// Synchronous nonisolated batch PostView filter.
  nonisolated func filterPostViewsSync(
    _ posts: [AppBskyFeedDefs.PostView],
    settings: FeedTunerSettings
  ) -> [AppBskyFeedDefs.PostView] {
    guard !posts.isEmpty else { return [] }
    var filtered: [AppBskyFeedDefs.PostView] = []
    filtered.reserveCapacity(posts.count)

    for post in posts where shouldShowPostView(post, settings: settings) {
      filtered.append(post)
    }
    return filtered
  }

  // MARK: - Individual Post Filtering

  /// Check if a FeedViewPost should be shown based on filtering rules
  nonisolated func shouldShowFeedViewPost(
    _ post: AppBskyFeedDefs.FeedViewPost,
    settings: FeedTunerSettings
  ) -> Bool {
    let postURI = post.post.uri.uriString()
    let cid = post.post.cid.string

    var replyParentPost: AppBskyFeedDefs.PostView?
    var replyRootPost: AppBskyFeedDefs.PostView?
    if let reply = post.reply {
      if case .appBskyFeedDefsPostView(let parentPost) = reply.parent {
        replyParentPost = parentPost
      }
      if case .appBskyFeedDefsPostView(let rootPost) = reply.root {
        replyRootPost = rootPost
      }
    }

    var repostByDID: String?
    if case .appBskyFeedDefsReasonRepost(let repostReason) = post.reason {
      repostByDID = repostReason.by.did.didString()
    }

    let hasAnySliceLabels = ModerationPolicy.hasAnyLabels(post.post)
      || (replyParentPost.map(ModerationPolicy.hasAnyLabels) ?? false)
      || (replyRootPost.map(ModerationPolicy.hasAnyLabels) ?? false)

    // Cache verdicts for unlabeled slices (98%+ of posts); labeled slices hit ModerationDecisionCache directly
    // and never risk stale label expiry or synthetic fixture same-CID label swaps.
    let cacheKey: ContentFilterVerdictCache.Key?
    if !hasAnySliceLabels {
      var flags: UInt8 = 0
      if post.post.author.viewer?.following != nil { flags |= 1 << 0 }
      if replyParentPost?.author.viewer?.following != nil { flags |= 1 << 1 }
      if replyRootPost?.author.viewer?.following != nil { flags |= 1 << 2 }
      if post.reply != nil { flags |= 1 << 3 }
      if let minLikes = settings.hideRepliesByLikeCount, (post.post.likeCount ?? 0) >= minLikes {
        flags |= 1 << 4
      }
      let key = ContentFilterVerdictCache.Key(
        postURI: postURI,
        cid: cid,
        policyRevision: settings.policyRevision,
        replyParentCID: replyParentPost?.cid.string,
        replyRootCID: replyRootPost?.cid.string,
        repostByDID: repostByDID,
        contextFlags: flags
      )
      if let cached = ContentFilterVerdictCache.shared.get(key) {
        return cached
      }
      cacheKey = key
    } else {
      cacheKey = nil
    }

    let verdict = evaluateFeedViewPost(
      post,
      postURI: postURI,
      cid: cid,
      replyParentPost: replyParentPost,
      replyRootPost: replyRootPost,
      repostByDID: repostByDID,
      hasAnySliceLabels: hasAnySliceLabels,
      settings: settings
    )
    if let cacheKey {
      ContentFilterVerdictCache.shared.set(verdict, for: cacheKey)
    }
    return verdict
  }

  private nonisolated func evaluateFeedViewPost(
    _ post: AppBskyFeedDefs.FeedViewPost,
    postURI: String,
    cid: String,
    replyParentPost: AppBskyFeedDefs.PostView?,
    replyRootPost: AppBskyFeedDefs.PostView?,
    repostByDID: String?,
    hasAnySliceLabels: Bool,
    settings: FeedTunerSettings
  ) -> Bool {
    // Check if post is hidden (strongest filter after blocking)
    if !settings.hiddenPosts.isEmpty && settings.hiddenPosts.contains(postURI) {
      return false
    }

    let hasBlocked = !settings.blockedUsers.isEmpty
    let hasMuted = !settings.mutedUsers.isEmpty

    // Check if post author is blocked or muted
    let authorDID = post.post.author.did.didString()
    if hasBlocked && settings.blockedUsers.contains(authorDID) { return false }
    if hasMuted && settings.mutedUsers.contains(authorDID) { return false }

    if hasBlocked || hasMuted {
      if let rootPost = replyRootPost {
        let rootAuthorDID = rootPost.author.did.didString()
        if hasBlocked && settings.blockedUsers.contains(rootAuthorDID) { return false }
        if hasMuted && settings.mutedUsers.contains(rootAuthorDID) { return false }
      }
      if let parentPost = replyParentPost {
        let parentAuthorDID = parentPost.author.did.didString()
        if hasBlocked && settings.blockedUsers.contains(parentAuthorDID) { return false }
        if hasMuted && settings.mutedUsers.contains(parentAuthorDID) { return false }
      }
    }

    // Check repost filtering early before heavier text/record inspection
    if post.reason != nil {
      if let reposterDID = repostByDID {
        if hasBlocked && settings.blockedUsers.contains(reposterDID) { return false }
        if hasMuted && settings.mutedUsers.contains(reposterDID) { return false }
      }
      if settings.hideReposts { return false }
    }

    // Check reply filtering before text/muted-word scans
    let isReply = post.reply != nil
    if isReply {
      if settings.hideReplies && authorDID != settings.currentUserDid {
        return false
      }
      if let minLikeCount = settings.hideRepliesByLikeCount, (post.post.likeCount ?? 0) < minLikeCount {
        return false
      }
      if settings.hideRepliesByUnfollowed {
        let isOwnReply = authorDID == settings.currentUserDid
        if !isOwnReply {
          var followsContext = false
          if let parent = replyParentPost {
            followsContext = parent.author.viewer?.following != nil
              || parent.author.did.didString() == settings.currentUserDid
          }
          if !followsContext, let root = replyRootPost {
            followsContext = root.author.viewer?.following != nil
              || root.author.did.didString() == settings.currentUserDid
          }
          if !followsContext { return false }
        }
      }
    }

    // Unwrap post record once for quote, language, and link checks
    let feedPostRecord: AppBskyFeedPost? = {
      if case .knownType(let record) = post.post.record {
        return record as? AppBskyFeedPost
      }
      return nil
    }()

    if settings.hideQuotePosts, let embed = feedPostRecord?.embed {
      switch embed {
      case .appBskyEmbedRecord, .appBskyEmbedRecordWithMedia:
        return false
      default:
        break
      }
    }

    if !passesLocalPostType(post.post, record: feedPostRecord, settings: settings) {
      return false
    }

    if settings.compiledMutedWords.matches(feedPost: post) {
      return false
    }

    // Declared and detected languages use the same account-local reading rules.
    if settings.hideNonPreferredLanguages,
       let feedPost = feedPostRecord,
       !ReadingLanguagePolicy.allows(
         declaredLanguageContainers: feedPost.langs,
         preferredBaseCodes: settings.preferredBaseCodes,
         uri: postURI,
         cid: cid,
         text: feedPost.text
       ) {
      return false
    }

    // Label moderation: only run when at least one post/author in the slice carries labels.
    if hasAnySliceLabels, Self.listFilterSubject(of: post, policy: settings.moderationPolicy) != nil {
      return false
    }

    return true
  }

  /// `contentList` filter of the account's moderation policy for one post.
  nonisolated func isListFiltered(_ post: AppBskyFeedDefs.PostView, settings: FeedTunerSettings) -> Bool {
    settings.moderationPolicy.listFilter(post: post)
  }

  /// The part of a feed slice the policy filters from lists.
  enum ListFilterSubject: Sendable, Equatable {
    case post
    case replyParent
    case replyRoot
  }

  /// Why the account's moderation policy keeps a slice out of lists, or `nil`
  /// when it may be listed: the post itself, then the reply parent, then the
  /// root (`post-feed.ts` drops the whole slice for any of them). Every list of
  /// feed slices applies this, feeds through `shouldShowFeedViewPost` and the
  /// trending video previews directly.
  nonisolated static func listFilterSubject(
    of post: AppBskyFeedDefs.FeedViewPost, policy: ModerationPolicy
  ) -> ListFilterSubject? {
    if policy.listFilter(post: post.post) { return .post }
    guard let reply = post.reply else { return nil }
    if case .appBskyFeedDefsPostView(let parentPost) = reply.parent, policy.listFilter(post: parentPost) {
      return .replyParent
    }
    if case .appBskyFeedDefsPostView(let rootPost) = reply.root, policy.listFilter(post: rootPost) {
      return .replyRoot
    }
    return nil
  }

  /// Check if a PostView should be shown based on filtering rules
  nonisolated func shouldShowPostView(_ post: AppBskyFeedDefs.PostView, settings: FeedTunerSettings) -> Bool {
    let authorDID = post.author.did.didString()
    if !settings.blockedUsers.isEmpty && settings.blockedUsers.contains(authorDID) {
      return false
    }
    if !settings.mutedUsers.isEmpty && settings.mutedUsers.contains(authorDID) {
      return false
    }
    if settings.compiledMutedWords.matches(post: post) {
      return false
    }

    if settings.hideNonPreferredLanguages,
       case .knownType(let record) = post.record,
       let feedPost = record as? AppBskyFeedPost,
       !ReadingLanguagePolicy.allows(
         declaredLanguageContainers: feedPost.langs,
         preferredBaseCodes: settings.preferredBaseCodes,
         uri: post.uri.uriString(),
         cid: post.cid.string,
         text: feedPost.text
       ) {
      return false
    }

    if isListFiltered(post, settings: settings) {
      return false
    }

    return true
  }

  private nonisolated func passesLocalPostType(
    _ post: AppBskyFeedDefs.PostView,
    record: AppBskyFeedPost?,
    settings: FeedTunerSettings
  ) -> Bool {
    if !settings.onlyTextPosts && !settings.onlyMediaPosts && !settings.hideLinks {
      return true
    }
    if settings.onlyTextPosts && post.embed != nil { return false }
    if settings.onlyMediaPosts {
      let hasMedia: Bool
      guard let embed = post.embed else { return false }
      switch embed {
      case .appBskyEmbedImagesView, .appBskyEmbedGalleryView, .appBskyEmbedVideoView: hasMedia = true
      case .appBskyEmbedRecordWithMediaView(let value):
        switch value.media {
        case .appBskyEmbedImagesView, .appBskyEmbedGalleryView, .appBskyEmbedVideoView: hasMedia = true
        default: hasMedia = false
        }
      default: hasMedia = false
      }
      if !hasMedia { return false }
    }
    if settings.hideLinks {
      if let embed = post.embed {
        switch embed {
        case .appBskyEmbedExternalView: return false
        case .appBskyEmbedRecordWithMediaView(let value):
          if case .appBskyEmbedExternalView = value.media { return false }
        default: break
        }
      }
      if let facets = record?.facets {
        for facet in facets {
          for feature in facet.features {
            if case .appBskyRichtextFacetLink = feature { return false }
          }
        }
      }
    }
    return true
  }
}
