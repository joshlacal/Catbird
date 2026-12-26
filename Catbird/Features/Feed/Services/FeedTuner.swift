import Foundation
import OrderedCollections
import OSLog
import Petrel

/// Feed filtering preferences for FeedTuner
/// Matches Bluesky's app.bsky.actor.defs#feedViewPref specification
struct FeedTunerSettings {
  var mutedWords: [MutedWord] = [] {
    didSet {
      petrelMutedWords = mutedWords.toPetrelMutedWords()
    }
  }
  private(set) var petrelMutedWords: [AppBskyActorDefs.MutedWord]

  // Server-synced FeedViewPref settings
  let hideReplies: Bool
  let hideRepliesByUnfollowed: Bool
  let hideRepliesByLikeCount: Int?  // Hide replies with fewer than this many likes
  let hideReposts: Bool
  let hideQuotePosts: Bool

  // App-level settings
  let hideNonPreferredLanguages: Bool
  var preferredLanguages: [String] {
    didSet {
      preferredBaseCodes = Set(preferredLanguages.compactMap(ReadingLanguagePolicy.supportedBaseCode))
    }
  }
  private(set) var preferredBaseCodes: Set<String>
  let mutedUsers: Set<String>
  let blockedUsers: Set<String>

  // Quick filter settings from QuickFilterSheet / FeedFilterSettings
  let hideLinks: Bool
  let onlyTextPosts: Bool
  let onlyMediaPosts: Bool
  let hideBlockedEmbeds: Bool
  let hideReplyGatedPosts: Bool

  // Post hiding
  let hiddenPosts: Set<String>

  /// Accounts kept out of this timeline (Following, feeds, lists only). Empty elsewhere.
  var timelineHiddenAuthors: Set<String> = []
  /// Accounts whose reposts are hidden ("Hidden Reposts"); their own posts still show.
  var hiddenRepostAuthors: Set<String> = []
  /// When false, FeedTuner still deduplicates identical slice IDs but leaves repeated parent posts visible.
  var hideDuplicateParents: Bool = true

  // Current user DID for self-reply detection
  let currentUserDid: String?

  /// The account's label moderation policy, as built by `AppState.refreshModerationPolicy()`.
  /// Label filtering (adult content, hide settings, `!hide`) reads only this.
  var moderationPolicy: ModerationPolicy = .failClosed

  init(
    mutedWords: [MutedWord] = [],
    hideReplies: Bool,
    hideRepliesByUnfollowed: Bool,
    hideRepliesByLikeCount: Int?,
    hideReposts: Bool,
    hideQuotePosts: Bool,
    hideNonPreferredLanguages: Bool,
    preferredLanguages: [String],
    mutedUsers: Set<String>,
    blockedUsers: Set<String>,
    hideLinks: Bool,
    onlyTextPosts: Bool,
    onlyMediaPosts: Bool,
    hideBlockedEmbeds: Bool = true,
    hideReplyGatedPosts: Bool = false,
    hiddenPosts: Set<String>,
    currentUserDid: String?,
    moderationPolicy: ModerationPolicy = .failClosed
  ) {
    self.mutedWords = mutedWords
    self.petrelMutedWords = mutedWords.toPetrelMutedWords()
    self.hideReplies = hideReplies
    self.hideRepliesByUnfollowed = hideRepliesByUnfollowed
    self.hideRepliesByLikeCount = hideRepliesByLikeCount
    self.hideReposts = hideReposts
    self.hideQuotePosts = hideQuotePosts
    self.hideNonPreferredLanguages = hideNonPreferredLanguages
    self.preferredLanguages = preferredLanguages
    self.preferredBaseCodes = Set(preferredLanguages.compactMap(ReadingLanguagePolicy.supportedBaseCode))
    self.mutedUsers = mutedUsers
    self.blockedUsers = blockedUsers
    self.hideLinks = hideLinks
    self.onlyTextPosts = onlyTextPosts
    self.onlyMediaPosts = onlyMediaPosts
    self.hideBlockedEmbeds = hideBlockedEmbeds
    self.hideReplyGatedPosts = hideReplyGatedPosts
    self.hiddenPosts = hiddenPosts
    self.currentUserDid = currentUserDid
    self.moderationPolicy = moderationPolicy
  }

  static let `default` = FeedTunerSettings(
    hideReplies: false,
    hideRepliesByUnfollowed: false,
    hideRepliesByLikeCount: nil,
    hideReposts: false,
    hideQuotePosts: false,
    hideNonPreferredLanguages: false,
    preferredLanguages: [],
    mutedUsers: [],
    blockedUsers: [],
    hideLinks: false,
    onlyTextPosts: false,
    onlyMediaPosts: false,
    hideBlockedEmbeds: true,
    hideReplyGatedPosts: false,
    hiddenPosts: [],
    currentUserDid: nil
  )

  /// Returns true when `post` (including its text, tags, alt text, link card, and quoted post)
  /// matches any active muted word in `petrelMutedWords`.
  func matchesMutedWords(post: AppBskyFeedDefs.PostView, now: Date = Date()) -> Bool {
    guard !petrelMutedWords.isEmpty else { return false }
    let userDid = currentUserDid.flatMap { $0.isEmpty ? nil : (try? DID(didString: $0)) }
    let options = ModerationOptions(
      userDid: userDid,
      prefs: ModerationPrefs(
        adultContentEnabled: true,
        labels: [:],
        labelers: [],
        mutedWords: petrelMutedWords,
        hiddenPosts: []
      ),
      now: now
    )
    return Moderation.moderatePost(post, options: options, now: now).causes.contains { $0.type == .muteWord }
  }

  /// Returns true when the feed post or its hydrated reply parent matches any active muted word.
  func matchesMutedWords(feedPost: AppBskyFeedDefs.FeedViewPost, now: Date = Date()) -> Bool {
    guard !petrelMutedWords.isEmpty else { return false }
    if matchesMutedWords(post: feedPost.post, now: now) { return true }
    if case .appBskyFeedDefsPostView(let parent) = feedPost.reply?.parent,
      matchesMutedWords(post: parent, now: now)
    {
      return true
    }
    return false
  }
}

// MARK: - Feed Slice Data Structures

/// Swift translation of Bluesky React Native TypeScript's FeedViewPost Slice
struct FeedSlice: Identifiable, Sendable {
  let id: String
  let items: [FeedSliceItem]
  let isIncompleteThread: Bool
  let isFallbackMarker: Bool
  let isOrphan: Bool
  let rootUri: String
  let feedPostUri: String
  let reason: AppBskyFeedDefs.FeedViewPostReasonUnion?
  let feedContext: String?
  let reqId: String?
  let originalReply: AppBskyFeedDefs.ReplyRef?  // Preserve original reply context for reposts

  init(
    items: [FeedSliceItem],
    isIncompleteThread: Bool = false,
    isFallbackMarker: Bool = false,
    isOrphan: Bool = false,
    rootUri: String,
    feedPostUri: String,
    reason: AppBskyFeedDefs.FeedViewPostReasonUnion? = nil,
    feedContext: String? = nil,
    reqId: String? = nil,
    originalReply: AppBskyFeedDefs.ReplyRef? = nil
  ) {
    self.id = feedPostUri
    self.items = items
    self.isIncompleteThread = isIncompleteThread
    self.isFallbackMarker = isFallbackMarker
    self.isOrphan = isOrphan
    self.rootUri = rootUri
    self.feedPostUri = feedPostUri
    self.reason = reason
    self.feedContext = feedContext
    self.reqId = reqId
    self.originalReply = originalReply
  }

  // React Native: slice.isReply, slice.isRepost, etc.
  var isReply: Bool {
    items.last?.record.reply != nil
  }

  var isRepost: Bool {
    reason != nil
  }

  var mainPost: AppBskyFeedDefs.PostView? {
    items.last?.post
  }

  var shouldShowAsThread: Bool {
    items.count > 1 && !isRepost
  }
}

/// Individual item within a feed slice
struct FeedSliceItem: Identifiable, Sendable, Codable {
  let id: String
  let post: AppBskyFeedDefs.PostView
  let record: AppBskyFeedPost
  let parentAuthor: AppBskyActorDefs.ProfileViewBasic?

  init(
    post: AppBskyFeedDefs.PostView,
    record: AppBskyFeedPost,
    parentAuthor: AppBskyActorDefs.ProfileViewBasic? = nil
  ) {
    self.id = post.uri.uriString()
    self.post = post
    self.record = record
    self.parentAuthor = parentAuthor
  }
}

// MARK: - Feed Tuner

/// Swift equivalent of React Native's FeedTuner
/// Processes raw feed posts into slices by extracting embedded thread context
/// Actor isolation ensures thread-safe access to mutable deduplication state
actor FeedTuner {
  private let logger = Logger(subsystem: "blue.catbird.app", category: "FeedTuner")

  // Deduplication tracking (like React Native)
  private var seenKeys: Set<String> = []
  private var seenUris: Set<String> = []

  // Store current filter settings for slice validation
  private var currentFilterSettings: FeedTunerSettings = .default

  // Content filtering service
  private let contentFilterService = ContentFilterService()

  /// Main processing method - converts raw posts to slices
  func tune(_ rawPosts: [AppBskyFeedDefs.FeedViewPost], filterSettings: FeedTunerSettings = .default) async -> [FeedSlice] {
    guard !rawPosts.isEmpty else { return [] }

    // Apply content filtering synchronously via nonisolated ContentFilterService (zero extra actor hop)
    let filterSignpost = PerformanceSignposts.beginInterval("FilterPage")
    let filteredPosts = contentFilterService.filterFeedViewPostsSync(rawPosts, settings: filterSettings)
    PerformanceSignposts.endInterval("FilterPage", filterSignpost)

    guard !filteredPosts.isEmpty else { return [] }

    // Reset seen tracking for new batch, keeping hash table capacity
    seenKeys.removeAll(keepingCapacity: true)
    seenUris.removeAll(keepingCapacity: true)

    self.currentFilterSettings = filterSettings

    // Pre-sized OrderedDictionary preserves feed order with a single lookup per post
    var rootGroups = OrderedDictionary<String, [AppBskyFeedDefs.FeedViewPost]>(minimumCapacity: filteredPosts.count)

    for post in filteredPosts {
      let rootUri: String
      if case .appBskyFeedDefsPostView(let rootPost) = post.reply?.root {
        rootUri = rootPost.uri.uriString()
      } else {
        rootUri = post.post.uri.uriString()
      }
      rootGroups[rootUri, default: []].append(post)
    }

    var allSlices: [FeedSlice] = []
    allSlices.reserveCapacity(rootGroups.count)

    for (rootUri, postsInGroup) in rootGroups {
      if let threadSlice = createThreadSlice(from: postsInGroup, rootUri: rootUri),
         let filteredSlice = filterSliceItems(threadSlice, settings: filterSettings) {
        allSlices.append(filteredSlice)
      }
    }

    return deduplicateSlicesOptimized(allSlices, hideDuplicateParents: filterSettings.hideDuplicateParents)
  }

  // MARK: - Slice Item Filtering

  /// Filter individual items within a slice based on quick filter settings
  /// Returns nil if all items are filtered out, otherwise returns a new slice with filtered items
  private func filterSliceItems(_ slice: FeedSlice, settings: FeedTunerSettings) -> FeedSlice? {
    if slice.isReply {
      // Check hideReplies FIRST - this hides ALL replies unconditionally
      if settings.hideReplies {
        if let currentUserDid = settings.currentUserDid,
           let replyAuthorDid = slice.items.last?.post.author.did.didString(),
           replyAuthorDid == currentUserDid {
          // Let user's own replies through
        } else {
          return nil
        }
      }

      // Match raw-entry filtering: allow pure self-threads by a followed author
      // or direct replies to another followed account (or self), while letting
      // explicit reposts be governed by `hideReposts`.
      if settings.hideRepliesByUnfollowed {
        let isRepost: Bool
        if case .appBskyFeedDefsReasonRepost = slice.reason {
          isRepost = true
        } else {
          isRepost = false
        }
        if !isRepost {
          guard let replyItem = slice.items.last else { return nil }
          let preceding = slice.items.dropLast()
          let authorDID = replyItem.post.author.did.didString()
          let replyParentURI = replyItem.record.reply?.parent.uri.uriString()
          let replyRootURI = replyItem.record.reply?.root.uri.uriString()
          let parentItem: FeedSliceItem? = if let replyParentURI {
            preceding.last { $0.id == replyParentURI }
          } else {
            preceding.last
          }
          let rootItem: FeedSliceItem? = if let replyRootURI {
            preceding.first { $0.id == replyRootURI }
          } else {
            preceding.first
          }
          let originalParentAuthor: AppBskyActorDefs.ProfileViewBasic? = {
            guard preceding.isEmpty,
                  case .appBskyFeedDefsPostView(let parentPost) = slice.originalReply?.parent else {
              return nil
            }
            return parentPost.author
          }()
          let originalRootAuthor: AppBskyActorDefs.ProfileViewBasic? = {
            guard preceding.isEmpty,
                  case .appBskyFeedDefsPostView(let rootPost) = slice.originalReply?.root else {
              return nil
            }
            return rootPost.author
          }()
          let resolvedParentAuthor = parentItem?.post.author ?? originalParentAuthor
          let resolvedRootAuthor = rootItem?.post.author ?? originalRootAuthor
          let resolvedGrandparentAuthor = replyItem.parentAuthor ?? slice.originalReply?.grandparentAuthor
          let allows = ContentFilterService.allowsReplyUnderUnfollowedFilter(
            authorDID: authorDID,
            parentAuthor: resolvedParentAuthor,
            rootAuthor: resolvedRootAuthor,
            grandparentAuthor: resolvedGrandparentAuthor,
            currentUserDid: settings.currentUserDid
          )
          guard allows else { return nil }
          if resolvedParentAuthor?.did.didString() == authorDID,
             authorDID != settings.currentUserDid,
             !preceding.allSatisfy({ $0.post.author.did.didString() == authorDID }) {
            return nil
          }
        }
      }

      // Check hideRepliesByLikeCount - hide replies with insufficient likes
      if let minLikeCount = settings.hideRepliesByLikeCount {
        guard let replyItem = slice.items.last else { return nil }
        if (replyItem.post.likeCount ?? 0) < minLikeCount {
          return nil
        }
      }
    }

    let normalizedCurrentUserDid = settings.currentUserDid.flatMap { $0.isEmpty ? nil : $0 }
    let mainAuthorDID = slice.items.last?.post.author.did.didString()
    let isOwnMainPost = normalizedCurrentUserDid != nil && mainAuthorDID == normalizedCurrentUserDid

    if settings.hideBlockedEmbeds && !isOwnMainPost {
      if slice.items.contains(where: { ContentFilterService.containsBlockedEmbed($0.post, blockedUsers: settings.blockedUsers) }) {
        return nil
      }
      if case .appBskyFeedDefsPostView(let parentPost) = slice.originalReply?.parent,
         ContentFilterService.containsBlockedEmbed(parentPost, blockedUsers: settings.blockedUsers) {
        return nil
      }
      if case .appBskyFeedDefsPostView(let rootPost) = slice.originalReply?.root,
         ContentFilterService.containsBlockedEmbed(rootPost, blockedUsers: settings.blockedUsers) {
        return nil
      }
    }

    if settings.hideReplyGatedPosts && !isOwnMainPost,
       slice.items.last?.post.viewer?.replyDisabled == true {
      return nil
    }

    // Single-item slices already passed ContentFilterService's muted-word and local post-type checks.
    if slice.items.count <= 1 {
      return slice
    }

    // If no quick filters or muted words are active, return original slice
    if !settings.hideLinks && !settings.onlyTextPosts && !settings.onlyMediaPosts && settings.petrelMutedWords.isEmpty {
      return slice
    }

    var filteredItems: [FeedSliceItem] = []
    filteredItems.reserveCapacity(slice.items.count)

    for item in slice.items {
      if settings.matchesMutedWords(post: item.post) { continue }
      var shouldInclude = true

      if settings.hideLinks {
        var hasLink = false
        if let embed = item.post.embed {
          switch embed {
          case .appBskyEmbedExternalView:
            hasLink = true
          case .appBskyEmbedRecordWithMediaView(let recordWithMedia):
            if case .appBskyEmbedExternalView = recordWithMedia.media {
              hasLink = true
            }
          default:
            break
          }
        }
        if !hasLink, let facets = item.record.facets {
          for facet in facets {
            for feature in facet.features {
              if case .appBskyRichtextFacetLink = feature {
                hasLink = true
                break
              }
            }
            if hasLink { break }
          }
        }
        if hasLink { shouldInclude = false }
      }

      if settings.onlyTextPosts && shouldInclude && item.post.embed != nil {
        shouldInclude = false
      }

      if settings.onlyMediaPosts && shouldInclude {
        var hasMedia = false
        if let embed = item.post.embed {
          switch embed {
          case .appBskyEmbedImagesView, .appBskyEmbedGalleryView, .appBskyEmbedVideoView:
            hasMedia = true
          case .appBskyEmbedRecordWithMediaView(let recordWithMedia):
            switch recordWithMedia.media {
            case .appBskyEmbedImagesView, .appBskyEmbedGalleryView, .appBskyEmbedVideoView:
              hasMedia = true
            default:
              break
            }
          default:
            break
          }
        }
        if !hasMedia { shouldInclude = false }
      }

      if shouldInclude {
        filteredItems.append(item)
      }
    }

    guard !filteredItems.isEmpty else { return nil }

    if filteredItems.count != slice.items.count {
      return FeedSlice(
        items: filteredItems,
        isIncompleteThread: slice.isIncompleteThread || filteredItems.count < slice.items.count,
        isFallbackMarker: slice.isFallbackMarker,
        isOrphan: slice.isOrphan,
        rootUri: slice.rootUri,
        feedPostUri: slice.feedPostUri,
        reason: slice.reason,
        feedContext: slice.feedContext,
        reqId: slice.reqId,
        originalReply: slice.originalReply
      )
    }

    return slice
  }

  // MARK: - Thread Slice Creation

  /// Creates a single slice from a group of related posts (prevents duplicates)
  private func createThreadSlice(from posts: [AppBskyFeedDefs.FeedViewPost], rootUri: String) -> FeedSlice? {
    guard !posts.isEmpty else { return nil }
    // Fast path: 90%+ of root groups contain a single post and need no ancestor Set allocation.
    if posts.count == 1 {
      return createSlice(from: posts[0], precomputedRootURI: rootUri)
    }

    var ancestorURIs = Set<String>(minimumCapacity: posts.count * 2)
    for entry in posts {
      guard let record = entry.post.record.decoded(AppBskyFeedPost.self),
            let reply = record.reply else { continue }
      ancestorURIs.insert(reply.root.uri.uriString())
      ancestorURIs.insert(reply.parent.uri.uriString())
    }
    let primaryPost = posts.first {
      !ancestorURIs.contains($0.post.uri.uriString())
    } ?? posts[0]

    return createSlice(from: primaryPost, precomputedRootURI: rootUri)
  }

  // MARK: - Single Slice Creation

  /// Creates a slice from a single FeedViewPost by extracting embedded thread context
  private func createSlice(from feedPost: AppBskyFeedDefs.FeedViewPost, precomputedRootURI: String? = nil) -> FeedSlice? {
    guard let postRecord = feedPost.post.record.decoded(AppBskyFeedPost.self) else {
      logger.warning("Failed to decode post record for \(feedPost.post.uri.uriString())")
      return nil
    }

    let feedPostUri = feedPost.post.uri.uriString()
    let rootUri: String
    if let precomputedRootURI {
      rootUri = precomputedRootURI
    } else if case .appBskyFeedDefsPostView(let rootPost) = feedPost.reply?.root {
      rootUri = rootPost.uri.uriString()
    } else {
      rootUri = feedPostUri
    }

    let mainItem = FeedSliceItem(
      post: feedPost.post,
      record: postRecord,
      parentAuthor: feedPost.reply?.grandparentAuthor
    )

    // Fast path: standalone post (no reply context)
    guard let reply = feedPost.reply else {
      return FeedSlice(
        items: [mainItem],
        isOrphan: postRecord.reply != nil,
        rootUri: rootUri,
        feedPostUri: feedPostUri,
        reason: feedPost.reason,
        feedContext: feedPost.feedContext,
        reqId: feedPost.reqId
      )
    }

    // Reposts keep a single item while preserving original reply ref
    if feedPost.reason != nil {
      return FeedSlice(
        items: [mainItem],
        rootUri: rootUri,
        feedPostUri: feedPostUri,
        reason: feedPost.reason,
        feedContext: feedPost.feedContext,
        reqId: feedPost.reqId,
        originalReply: reply
      )
    }

    // Extract parent and root once and build items in forward order (zero insert-at-0 array shifts)
    var parentPostAndRecord: (AppBskyFeedDefs.PostView, AppBskyFeedPost, String)?
    if case .appBskyFeedDefsPostView(let parentPost) = reply.parent {
      let parentURI = parentPost.uri.uriString()
      if let parentPostRecord = parentPost.record.decoded(AppBskyFeedPost.self) {
        parentPostAndRecord = (parentPost, parentPostRecord, parentURI)
      }
    } else {
      parentPostAndRecord = nil
    }

    let parentURIFromUnion: String? = {
      if let unwrapped = parentPostAndRecord { return unwrapped.2 }
      if case .appBskyFeedDefsPostView(let parentPost) = reply.parent {
        return parentPost.uri.uriString()
      }
      return nil
    }()

    var items: [FeedSliceItem] = []
    items.reserveCapacity(3)
    var isIncompleteThread = false

    if case .appBskyFeedDefsPostView(let rootPost) = reply.root,
       let rootPostRecord = rootPost.record.decoded(AppBskyFeedPost.self) {
      let actualRootURI = rootPost.uri.uriString()
      if actualRootURI != parentURIFromUnion {
        items.append(FeedSliceItem(post: rootPost, record: rootPostRecord))
        if let (_, parentPostRecord, _) = parentPostAndRecord,
           let parentReplyParent = parentPostRecord.reply?.parent,
           parentReplyParent.uri.uriString() != actualRootURI {
          isIncompleteThread = true
        }
      }
    }

    if let (parentPost, parentPostRecord, _) = parentPostAndRecord {
      items.append(
        FeedSliceItem(
          post: parentPost,
          record: parentPostRecord,
          parentAuthor: reply.grandparentAuthor
        )
      )
    }

    items.append(mainItem)

    return FeedSlice(
      items: items,
      isIncompleteThread: isIncompleteThread,
      rootUri: rootUri,
      feedPostUri: feedPostUri,
      reason: feedPost.reason,
      feedContext: feedPost.feedContext,
      reqId: feedPost.reqId,
      originalReply: parentPostAndRecord == nil ? reply : nil
    )
  }

  // MARK: - Deduplication

  /// Zero-temporary-allocation deduplication over slices and slice item URIs.
  private func deduplicateSlicesOptimized(_ slices: [FeedSlice], hideDuplicateParents: Bool) -> [FeedSlice] {
    var results: [FeedSlice] = []
    results.reserveCapacity(slices.count)

    seenKeys.reserveCapacity(seenKeys.count + slices.count)
    if hideDuplicateParents {
      seenUris.reserveCapacity(seenUris.count + slices.count * 2)
    }

    for slice in slices {
      guard !seenKeys.contains(slice.id) else { continue }

      if hideDuplicateParents {
        var hasUnseen = false
        for item in slice.items where !seenUris.contains(item.id) {
          hasUnseen = true
          break
        }
        guard hasUnseen else { continue }
        for item in slice.items {
          seenUris.insert(item.id)
        }
      }

      seenKeys.insert(slice.id)
      results.append(slice)
    }

    return results
  }
}
