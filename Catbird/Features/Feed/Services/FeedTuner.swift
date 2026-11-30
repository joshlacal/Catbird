import Foundation
import OrderedCollections
import OSLog
import Petrel

/// Feed filtering preferences for FeedTuner
/// Matches Bluesky's app.bsky.actor.defs#feedViewPref specification
struct FeedTunerSettings {
  var mutedWords: [MutedWord] = [] {
    didSet {
      compiledMutedWords = MutedWordMatcher.Compiled(words: mutedWords)
      recomputePolicyRevision()
    }
  }
  private(set) var compiledMutedWords: MutedWordMatcher.Compiled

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
      recomputePolicyRevision()
    }
  }
  private(set) var preferredBaseCodes: Set<String>
  let mutedUsers: Set<String>
  let blockedUsers: Set<String>

  // Quick filter settings from QuickFilterSheet
  let hideLinks: Bool
  let onlyTextPosts: Bool
  let onlyMediaPosts: Bool

  // Post hiding
  let hiddenPosts: Set<String>

  // Current user DID for self-reply detection
  let currentUserDid: String?

  /// The account's label moderation policy, as built by `AppState.refreshModerationPolicy()`.
  /// Label filtering (adult content, hide settings, `!hide`) reads only this.
  var moderationPolicy: ModerationPolicy = .failClosed {
    didSet {
      recomputePolicyRevision()
    }
  }

  /// Deterministic content-derived revision used by `ContentFilterVerdictCache`.
  private(set) var policyRevision: UInt64 = 0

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
    hiddenPosts: Set<String>,
    currentUserDid: String?,
    moderationPolicy: ModerationPolicy = .failClosed
  ) {
    self.mutedWords = mutedWords
    self.compiledMutedWords = MutedWordMatcher.Compiled(words: mutedWords)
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
    self.hiddenPosts = hiddenPosts
    self.currentUserDid = currentUserDid
    self.moderationPolicy = moderationPolicy
    self.recomputePolicyRevision()
  }

  private mutating func recomputePolicyRevision() {
    var h: UInt64 = 0xcbf2_9ce4_8422_2325
    @inline(__always) func combineUInt64(_ v: UInt64) {
      h ^= v
      h &*= 0x0000_0100_0000_01b3
    }
    @inline(__always) func hashString(_ s: String, salt: UInt64) -> UInt64 {
      var v = salt
      for b in s.utf8 {
        v ^= UInt64(b)
        v &*= 0x0000_0100_0000_01b3
      }
      v ^= v >> 33
      v &*= 0xff51_afd7_ed55_8ccd
      return v ^ (v >> 33)
    }
    @inline(__always) func hashUnorderedSet(_ set: Set<String>, salt: UInt64) -> UInt64 {
      var sum: UInt64 = UInt64(set.count) &* 0x9e37_79b9_7f4a_7c15
      var xored: UInt64 = 0
      for item in set {
        let mixed = hashString(item, salt: salt)
        sum &+= mixed
        xored ^= mixed
      }
      return sum ^ (xored &* 0xbf58_476d_1ce4_e5b9)
    }

    var boolMask: UInt64 = 0
    if hideReplies { boolMask |= 1 << 0 }
    if hideRepliesByUnfollowed { boolMask |= 1 << 1 }
    if hideReposts { boolMask |= 1 << 2 }
    if hideQuotePosts { boolMask |= 1 << 3 }
    if hideNonPreferredLanguages { boolMask |= 1 << 4 }
    if hideLinks { boolMask |= 1 << 5 }
    if onlyTextPosts { boolMask |= 1 << 6 }
    if onlyMediaPosts { boolMask |= 1 << 7 }
    combineUInt64(boolMask)
    combineUInt64(UInt64(bitPattern: Int64(hideRepliesByLikeCount ?? -1)))
    combineUInt64(moderationPolicy.generation)
    combineUInt64(compiledMutedWords.fingerprint)
    combineUInt64(currentUserDid.map { hashString($0, salt: 0x1020_3040_5060_7080) } ?? 0)
    combineUInt64(hashUnorderedSet(preferredBaseCodes, salt: 0x2222_3333_4444_5555))
    combineUInt64(hashUnorderedSet(mutedUsers, salt: 0x3333_4444_5555_6666))
    combineUInt64(hashUnorderedSet(blockedUsers, salt: 0x4444_5555_6666_7777))
    combineUInt64(hashUnorderedSet(hiddenPosts, salt: 0x5555_6666_7777_8888))
    self.policyRevision = h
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
    hiddenPosts: [],
    currentUserDid: nil
  )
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

    return deduplicateSlicesOptimized(allSlices)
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

      // Match raw-entry filtering: a followed author's self-thread is followed
      // context too. Do not count the reply author alone as original context.
      if settings.hideRepliesByUnfollowed {
        guard let replyItem = slice.items.last else { return nil }
        let isOwnReply = replyItem.post.author.did.didString() == settings.currentUserDid
        if !isOwnReply {
          let followsContext = slice.items.dropLast().contains { item in
            item.post.author.viewer?.following != nil
              || item.post.author.did.didString() == settings.currentUserDid
          }
          if !followsContext { return nil }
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

    // Single-item slices already passed ContentFilterService's muted-word and local post-type checks.
    if slice.items.count <= 1 {
      return slice
    }

    // If no quick filters or muted words are active, return original slice
    if !settings.hideLinks && !settings.onlyTextPosts && !settings.onlyMediaPosts && settings.compiledMutedWords.isEmpty {
      return slice
    }

    var filteredItems: [FeedSliceItem] = []
    filteredItems.reserveCapacity(slice.items.count)

    for item in slice.items {
      if settings.compiledMutedWords.matches(post: item.post) { continue }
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
      guard case .knownType(let value) = entry.post.record,
            let record = value as? AppBskyFeedPost,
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
    guard case .knownType(let record) = feedPost.post.record,
          let postRecord = record as? AppBskyFeedPost else {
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
      if case .knownType(let parentRecord) = parentPost.record,
         let parentPostRecord = parentRecord as? AppBskyFeedPost {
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
       case .knownType(let rootRecord) = rootPost.record,
       let rootPostRecord = rootRecord as? AppBskyFeedPost {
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
      reqId: feedPost.reqId
    )
  }

  // MARK: - Deduplication

  /// Zero-temporary-allocation deduplication over slices and slice item URIs.
  private func deduplicateSlicesOptimized(_ slices: [FeedSlice]) -> [FeedSlice] {
    var results: [FeedSlice] = []
    results.reserveCapacity(slices.count)

    seenKeys.reserveCapacity(seenKeys.count + slices.count)
    seenUris.reserveCapacity(seenUris.count + slices.count * 2)

    for slice in slices {
      guard !seenKeys.contains(slice.id) else { continue }

      var hasUnseen = false
      for item in slice.items where !seenUris.contains(item.id) {
        hasUnseen = true
        break
      }
      guard hasUnseen else { continue }

      seenKeys.insert(slice.id)
      for item in slice.items {
        seenUris.insert(item.id)
      }
      results.append(slice)
    }

    return results
  }
}
