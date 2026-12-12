import Foundation
import OSLog
import Petrel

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

  /// Search applies account moderation while leaving feed-only preferences to feed surfaces.
  func filterSearchPostViews(
    _ posts: [AppBskyFeedDefs.PostView],
    settings: FeedTunerSettings
  ) -> [AppBskyFeedDefs.PostView] {
    posts.filter { shouldShowPostView($0, settings: settings, appliesFeedFilters: false) }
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

    // Check if post is hidden (strongest filter after blocking)
    if !settings.hiddenPosts.isEmpty && settings.hiddenPosts.contains(postURI) {
      return false
    }

    let hasBlocked = !settings.blockedUsers.isEmpty
    let hasMuted = !settings.mutedUsers.isEmpty

    // Check if post author is blocked or muted
    let authorDID = post.post.author.did.didString()
    let normalizedCurrentUserDid = settings.currentUserDid.flatMap { $0.isEmpty ? nil : $0 }
    let isOwnPost = normalizedCurrentUserDid != nil && authorDID == normalizedCurrentUserDid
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

    // "Hide from timeline": like a mute, but only in Following, feeds and lists.
    if !settings.timelineHiddenAuthors.isEmpty && !isOwnPost {
      let hidden = settings.timelineHiddenAuthors
      if hidden.contains(authorDID) { return false }
      if let repostByDID, hidden.contains(repostByDID) { return false }
      if let parentPost = replyParentPost, hidden.contains(parentPost.author.did.didString()) { return false }
      if let rootPost = replyRootPost, hidden.contains(rootPost.author.did.didString()) { return false }
    }

    if settings.hideBlockedEmbeds && !isOwnPost {
      if Self.containsBlockedEmbed(post.post, blockedUsers: settings.blockedUsers) { return false }
      if let parentPost = replyParentPost,
         Self.containsBlockedEmbed(parentPost, blockedUsers: settings.blockedUsers) {
        return false
      }
      if let rootPost = replyRootPost,
         Self.containsBlockedEmbed(rootPost, blockedUsers: settings.blockedUsers) {
        return false
      }
    }

    if settings.hideReplyGatedPosts && !isOwnPost && post.post.viewer?.replyDisabled == true {
      return false
    }

    // Check repost filtering early before heavier text/record inspection
    if post.reason != nil {
      if let reposterDID = repostByDID {
        if hasBlocked && settings.blockedUsers.contains(reposterDID) { return false }
        if hasMuted && settings.mutedUsers.contains(reposterDID) { return false }
      }
      if settings.hideReposts { return false }
      if let repostByDID, settings.hiddenRepostAuthors.contains(repostByDID) { return false }
    }

    // Unwrap post record once for reply, quote, language, and link checks
    let feedPostRecord = post.post.record.decoded(AppBskyFeedPost.self)

    // Check reply filtering before text/muted-word scans
    let isReply = post.reply != nil || feedPostRecord?.reply != nil
    if isReply {
      if settings.hideReplies && authorDID != settings.currentUserDid {
        return false
      }
      if let minLikeCount = settings.hideRepliesByLikeCount, (post.post.likeCount ?? 0) < minLikeCount {
        return false
      }
      if settings.hideRepliesByUnfollowed && repostByDID == nil {
        if !Self.allowsReplyUnderUnfollowedFilter(
          authorDID: authorDID,
          parentAuthor: replyParentPost?.author,
          rootAuthor: replyRootPost?.author,
          grandparentAuthor: post.reply?.grandparentAuthor,
          currentUserDid: settings.currentUserDid
        ) {
          return false
        }
      }
    }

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

    // "Slow down" runs last so only posts that would otherwise show count toward the daily limit.
    if let pacing = settings.timelinePacing, !isOwnPost, !pacing.admits(TimelineItemOwner(post)) {
      return false
    }

    return true
  }

  /// `contentList` filter of the account's moderation policy for one post.
  nonisolated func isListFiltered(_ post: AppBskyFeedDefs.PostView, settings: FeedTunerSettings) -> Bool {
    settings.moderationPolicy.listFilter(post: post)
  }

  /// Evaluates whether a non-repost reply passes `hideRepliesByUnfollowed`.
  ///
  /// Allowed replies:
  /// 1. The signed-in user's own replies (`authorDID == currentUserDid`).
  /// 2. Pure self-threads by a followed author: hydrated `parent` and `root` (and
  ///    `grandparentAuthor`, if present) are all authored by `authorDID`, and the author
  ///    is followed or `currentUserDid`.
  /// 3. Direct replies to another account the viewer follows or to `currentUserDid`:
  ///    hydrated `parent` exists, `parent.did != authorDID`, and `parent` is followed or
  ///    `currentUserDid`.
  ///
  /// Missing, deleted (`notFoundPost`), or `blockedPost` parents fail closed (`false`).
  nonisolated static func allowsReplyUnderUnfollowedFilter(
    authorDID: String,
    parentAuthor: AppBskyActorDefs.ProfileViewBasic?,
    rootAuthor: AppBskyActorDefs.ProfileViewBasic?,
    grandparentAuthor: AppBskyActorDefs.ProfileViewBasic?,
    currentUserDid: String?
  ) -> Bool {
    let normalizedCurrentUserDid = currentUserDid.flatMap { $0.isEmpty ? nil : $0 }
    if let currentUserDid = normalizedCurrentUserDid, authorDID == currentUserDid {
      return true
    }
    guard let parentAuthor else {
      return false
    }
    let parentAuthorDID = parentAuthor.did.didString()
    let isParentFollowedOrSelf = parentAuthor.viewer?.following != nil
      || (normalizedCurrentUserDid != nil && parentAuthorDID == normalizedCurrentUserDid)

    if parentAuthorDID == authorDID {
      guard let rootAuthor, rootAuthor.did.didString() == authorDID else {
        return false
      }
      if let grandparentAuthor, grandparentAuthor.did.didString() != authorDID {
        return false
      }
      return isParentFollowedOrSelf
    }

    return isParentFollowedOrSelf
  }

  /// Returns `true` when `post` quotes or embeds a blocked post or blocked account
  /// (directly, via record-with-media, or nested inside embedded quote records).
  nonisolated static func containsBlockedEmbed(
    _ post: AppBskyFeedDefs.PostView,
    blockedUsers: Set<String>
  ) -> Bool {
    guard let embed = post.embed else { return false }
    switch embed {
    case .appBskyEmbedRecordView(let recordView):
      return containsBlockedRecord(recordView.record, blockedUsers: blockedUsers)
    case .appBskyEmbedRecordWithMediaView(let recordWithMedia):
      return containsBlockedRecord(recordWithMedia.record.record, blockedUsers: blockedUsers)
    default:
      return false
    }
  }

  /// Recursively inspects an embedded record union for blocked records or blocked authors.
  nonisolated static func containsBlockedRecord(
    _ record: AppBskyEmbedRecord.ViewRecordUnion,
    blockedUsers: Set<String>,
    depth: Int = 0
  ) -> Bool {
    guard depth < 8 else { return false }
    switch record {
    case .appBskyEmbedRecordViewBlocked:
      return true
    case .appBskyEmbedRecordViewRecord(let viewRecord):
      if viewRecord.author.viewer?.blockedBy == true
        || viewRecord.author.viewer?.blocking != nil
        || viewRecord.author.viewer?.blockingByList != nil {
        return true
      }
      if !blockedUsers.isEmpty && blockedUsers.contains(viewRecord.author.did.didString()) {
        return true
      }
      if let nestedEmbeds = viewRecord.embeds {
        for nested in nestedEmbeds {
          switch nested {
          case .appBskyEmbedRecordView(let nestedRecordView):
            if containsBlockedRecord(nestedRecordView.record, blockedUsers: blockedUsers, depth: depth + 1) {
              return true
            }
          case .appBskyEmbedRecordWithMediaView(let nestedRecordWithMedia):
            if containsBlockedRecord(nestedRecordWithMedia.record.record, blockedUsers: blockedUsers, depth: depth + 1) {
              return true
            }
          default:
            break
          }
        }
      }
      return false
    default:
      return false
    }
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
  nonisolated func shouldShowPostView(
    _ post: AppBskyFeedDefs.PostView,
    settings: FeedTunerSettings,
    appliesFeedFilters: Bool = true
  ) -> Bool {
    let authorDID = post.author.did.didString()
    let normalizedCurrentUserDid = settings.currentUserDid.flatMap { $0.isEmpty ? nil : $0 }
    let isOwnPost = normalizedCurrentUserDid != nil && authorDID == normalizedCurrentUserDid
    if !settings.blockedUsers.isEmpty && settings.blockedUsers.contains(authorDID) {
      return false
    }
    if !settings.mutedUsers.isEmpty && settings.mutedUsers.contains(authorDID) {
      return false
    }
    if appliesFeedFilters && settings.hideBlockedEmbeds && !isOwnPost && Self.containsBlockedEmbed(post, blockedUsers: settings.blockedUsers) {
      return false
    }
    if appliesFeedFilters && settings.hideReplyGatedPosts && !isOwnPost && post.viewer?.replyDisabled == true {
      return false
    }
    if settings.compiledMutedWords.matches(post: post) {
      return false
    }

    if appliesFeedFilters && settings.hideNonPreferredLanguages,
       let feedPost = post.record.decoded(AppBskyFeedPost.self),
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
