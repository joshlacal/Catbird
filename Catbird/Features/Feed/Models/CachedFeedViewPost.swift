import Darwin
import Foundation
import NaturalLanguage
import os
import OSLog
import Petrel
import SwiftData

private let cachedPostLogger = Logger(subsystem: "blue.catbird.Catbird", category: "CachedFeedViewPost")

/// Pooled JSON codecs so constructing or decoding 400 `CachedFeedViewPost` items
/// never allocates hundreds of `JSONEncoder` / `JSONDecoder` instances.
private enum CachedFeedJSONCodecPool {
    private static let encoderLock = OSAllocatedUnfairLock(initialState: [JSONEncoder]())
    private static let decoderLock = OSAllocatedUnfairLock(initialState: [JSONDecoder]())
    private static let maxPoolSize = 8

    @inline(__always)
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = encoderLock.withLock { $0.popLast() } ?? JSONEncoder()
        defer {
            encoderLock.withLock { pool in
                if pool.count < maxPoolSize { pool.append(encoder) }
            }
        }
        return try encoder.encode(value)
    }

    @inline(__always)
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = decoderLock.withLock { $0.popLast() } ?? JSONDecoder()
        defer {
            decoderLock.withLock { pool in
                if pool.count < maxPoolSize { pool.append(decoder) }
            }
        }
        return try decoder.decode(type, from: data)
    }
}

/// Memoized decoded representations derived from one `FeedViewPost` payload so hot-path
/// scroll/filter/layout reads avoid re-decoding, 7.5 KB struct copies, and repeated record casts.
private final class DecodedFeedEntryMemo: @unchecked Sendable {
    let box: EquatableBox<AppBskyFeedDefs.FeedViewPost>
    let sourceData: Data
    let postURIString: String
    let mainFeedPost: AppBskyFeedPost?
    private let ancillaryLock = OSAllocatedUnfairLock<[AppBskyFeedPost]?>(initialState: nil)

    var ancillaryPosts: [AppBskyFeedPost] {
        if let cached = ancillaryLock.withLock({ $0 }) {
            return cached
        }
        let computed = Self.extractAncillary(from: box.value)
        ancillaryLock.withLock { $0 = computed }
        return computed
    }

    init(
        box: EquatableBox<AppBskyFeedDefs.FeedViewPost>,
        sourceData: Data,
        precomputedURIString: String? = nil,
        precomputedMainPost: AppBskyFeedPost? = nil,
        hasPrecomputedMainPost: Bool = false
    ) {
        self.box = box
        self.sourceData = sourceData
        self.postURIString = precomputedURIString ?? box.value.post.uri.uriString()

        if hasPrecomputedMainPost {
            self.mainFeedPost = precomputedMainPost
        } else if let post = box.value.post.record.decoded(AppBskyFeedPost.self) {
            self.mainFeedPost = post
        } else {
            self.mainFeedPost = nil
        }
    }

    private static func extractAncillary(from fvp: AppBskyFeedDefs.FeedViewPost) -> [AppBskyFeedPost] {
        var ancillary: [AppBskyFeedPost] = []
        if let reply = fvp.reply {
            if case .appBskyFeedDefsPostView(let parent) = reply.parent,
               let p = parent.record.decoded(AppBskyFeedPost.self) {
                ancillary.append(p)
            }
            if case .appBskyFeedDefsPostView(let root) = reply.root,
               let r = root.record.decoded(AppBskyFeedPost.self) {
                ancillary.append(r)
            }
        }
        if let embed = fvp.post.embed {
            switch embed {
            case .appBskyEmbedRecordView(let recordView):
                if case .appBskyEmbedRecordViewRecord(let vr) = recordView.record,
                   let qp = vr.value.decoded(AppBskyFeedPost.self) {
                    ancillary.append(qp)
                }
            case .appBskyEmbedRecordWithMediaView(let recordWithMedia):
                if case .appBskyEmbedRecordViewRecord(let vr) = recordWithMedia.record.record,
                   let qp = vr.value.decoded(AppBskyFeedPost.self) {
                    ancillary.append(qp)
                }
            default:
                break
            }
        }
        return ancillary
    }
}

/// A model class for caching feed posts in SwiftData
@Model
final class CachedFeedViewPost: Identifiable {
    #Index<CachedFeedViewPost>([\.feedType], [\.feedType, \.id])

    /// Globally unique feed-entry identifier. `feedType` is encoded into this
    /// value so the deployed v4 store constraint remains migration-compatible.
    @Attribute(.unique) var id: String

    /// The feed type this post belongs to
    var feedType: String

    /// Serialized FeedViewPost data
    var serializedPost: Data

    /// Cursor value for pagination
    var cursor: String?

    /// Timestamp when the post was cached
    var cachedAt: Date

    /// The post's creation timestamp for sorting
    var createdAt: Date

    /// The original order position from the feed API (used to preserve pinned post order)
    var feedOrder: Int?

    /// Thread metadata (optional, for enhanced thread display)
    var threadDisplayMode: String?
    var threadPostCount: Int?
    var threadHiddenCount: Int?
    var isPartOfThread: Bool
    var isIncompleteThread: Bool

    /// Repost metadata extracted at cache time for cheap filtering.
    var isRepost: Bool
    var repostIndexedAt: Date?

    /// Serialized slice items for thread display (stores all posts in the thread)
    var serializedSliceItems: Data?

    /// Indicates if this is a temporary/optimistic post that hasn't been confirmed by the server
    @Transient var isTemporary: Bool = false

    /// Runtime-only Smart Filter state. Pending classifications deliberately
    /// persist as ordinary visible posts if the cache is written to disk.
    @Transient var smartFilterCollapseRuleID: String?
    @Transient var isSmartFilterPending: Bool = false

    /// Memoized decoded entry + derived post fields, validated against `serializedPost` bytes.
    @Transient private var _decodedMemo: DecodedFeedEntryMemo?
    @Transient private var _cachedSliceItems: [FeedSliceItem]?
    @Transient private var _cachedSliceItemsData: Data?
    @Transient private var _hasDecodedSliceItems: Bool = false

    private static let idDateFormatterLock = NSLock()
    private static let fallbackIdDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    /// Fast thread-safe ISO-8601 UTC fractional-millisecond formatter matching `ISO8601DateFormatter`
    /// (`[.withInternetDateTime, .withFractionalSeconds]`) without Foundation formatter locking/allocation.
    private static func formatRepostTimestampUTC(_ date: Date) -> String {
        let interval = date.timeIntervalSince1970
        guard interval.isFinite, interval >= 0, interval < 253_402_300_800 else {
            idDateFormatterLock.lock()
            defer { idDateFormatterLock.unlock() }
            return fallbackIdDateFormatter.string(from: date)
        }
        // ISO8601DateFormatter rounds fractional seconds to milliseconds
        let totalMillis = Int64((interval * 1000.0).rounded())
        var secs = time_t(totalMillis / 1000)
        let millis = Int(totalMillis % 1000)
        var tmVal = tm()
        guard gmtime_r(&secs, &tmVal) != nil else {
            idDateFormatterLock.lock()
            defer { idDateFormatterLock.unlock() }
            return fallbackIdDateFormatter.string(from: date)
        }
        let year = Int(tmVal.tm_year) + 1900
        let month = Int(tmVal.tm_mon) + 1
        let day = Int(tmVal.tm_mday)
        let hour = Int(tmVal.tm_hour)
        let min = Int(tmVal.tm_min)
        let sec = Int(tmVal.tm_sec)

        var buf: [UInt8] = Array(repeating: 0, count: 24)
        @inline(__always) func put2(_ idx: Int, _ val: Int) {
            buf[idx] = UInt8(0x30 + (val / 10) % 10)
            buf[idx + 1] = UInt8(0x30 + (val % 10))
        }
        buf[0] = UInt8(0x30 + (year / 1000) % 10)
        buf[1] = UInt8(0x30 + (year / 100) % 10)
        buf[2] = UInt8(0x30 + (year / 10) % 10)
        buf[3] = UInt8(0x30 + (year % 10))
        buf[4] = 0x2D // '-'
        put2(5, month)
        buf[7] = 0x2D // '-'
        put2(8, day)
        buf[10] = 0x54 // 'T'
        put2(11, hour)
        buf[13] = 0x3A // ':'
        put2(14, min)
        buf[16] = 0x3A // ':'
        put2(17, sec)
        buf[19] = 0x2E // '.'
        buf[20] = UInt8(0x30 + (millis / 100) % 10)
        buf[21] = UInt8(0x30 + (millis / 10) % 10)
        buf[22] = UInt8(0x30 + (millis % 10))
        buf[23] = 0x5A // 'Z'
        return String(decoding: buf, as: UTF8.self)
    }

    /// Returns the stable identity of one feed entry. Repost attribution is part
    /// of the entry, so it must not share an identity with the organic variant.
    static func computeId(
        for feedViewPost: AppBskyFeedDefs.FeedViewPost,
        feedType: String,
        precomputedURI: String? = nil
    ) -> String {
        let uri = precomputedURI ?? feedViewPost.post.uri.uriString()
        let cid = feedViewPost.post.cid.string
        let prefix = entryIdPrefix(for: uri, feedType: feedType)
        if case .appBskyFeedDefsReasonRepost(let repost) = feedViewPost.reason {
            let byDID = repost.by.did.didString()
            let ts = formatRepostTimestampUTC(repost.indexedAt.date)
            var out = ""
            out.reserveCapacity(prefix.utf8.count + cid.utf8.count + 9 + byDID.utf8.count + ts.utf8.count)
            out.append(prefix)
            out.append(cid)
            out.append("-repost-")
            out.append(byDID)
            out.append("-")
            out.append(ts)
            return out
        }
        return prefix + cid
    }

    /// Prefix shared by construction and URI-based lookups. Length delimiters
    /// keep a feed or URI that extends another value from matching broadly.
    static func entryIdPrefix(for uri: String, feedType: String) -> String {
        "\(feedType.utf8.count):\(feedType)|\(uri.utf8.count):\(uri)|"
    }

    /// Initializer from a FeedViewPost with backwards compatibility
    convenience init?(feedViewPost: AppBskyFeedDefs.FeedViewPost) {
        self.init(from: feedViewPost, cursor: nil, feedType: "timeline", feedOrder: nil)
    }

    /// Full initializer with all parameters
    init?(from feedViewPost: AppBskyFeedDefs.FeedViewPost, cursor: String? = nil, feedType: String, feedOrder: Int? = nil) {
        let encoded: Data
        do {
            encoded = try CachedFeedJSONCodecPool.encode(feedViewPost)
        } catch {
            cachedPostLogger.error("Failed to encode feedViewPost: \(error)")
            return nil
        }

        let uriString = feedViewPost.post.uri.uriString()
        self.feedType = feedType
        self.id = Self.computeId(for: feedViewPost, feedType: feedType, precomputedURI: uriString)
        self.serializedPost = encoded
        self.cursor = cursor
        self.cachedAt = Date()

        let resolvedMainPost: AppBskyFeedPost?
        if let feedPost = feedViewPost.post.record.decoded(AppBskyFeedPost.self) {
            self.createdAt = feedPost.createdAt.date
            resolvedMainPost = feedPost
        } else {
            self.createdAt = feedViewPost.post.indexedAt.date
            resolvedMainPost = nil
        }

        self.threadDisplayMode = nil
        self.threadPostCount = nil
        self.threadHiddenCount = nil
        self.isPartOfThread = false
        self.isIncompleteThread = false
        self.serializedSliceItems = nil
        self.isTemporary = false
        self.feedOrder = feedOrder

        if case .appBskyFeedDefsReasonRepost(let reasonRepost) = feedViewPost.reason {
            self.isRepost = true
            self.repostIndexedAt = reasonRepost.indexedAt.date
        } else {
            self.isRepost = false
            self.repostIndexedAt = nil
        }
        self._decodedMemo = DecodedFeedEntryMemo(
            box: EquatableBox(feedViewPost),
            sourceData: encoded,
            precomputedURIString: uriString,
            precomputedMainPost: resolvedMainPost,
            hasPrecomputedMainPost: true
        )
        self._cachedSliceItems = nil
        self._cachedSliceItemsData = nil
        self._hasDecodedSliceItems = true
    }

    /// Initializer with thread metadata
    init?(from enhanced: EnhancedCachedFeedViewPost, feedType: String = "timeline") {
        let feedViewPost = enhanced.feedViewPost
        let encoded: Data
        do {
            encoded = try CachedFeedJSONCodecPool.encode(feedViewPost)
        } catch {
            cachedPostLogger.error("Failed to encode feedViewPost: \(error)")
            return nil
        }

        self.feedType = feedType
        self.id = Self.computeId(for: feedViewPost, feedType: feedType)
        self.serializedPost = encoded
        self.cursor = nil
        self.cachedAt = Date()

        if let feedPost = feedViewPost.post.record.decoded(AppBskyFeedPost.self) {
            self.createdAt = feedPost.createdAt.date
        } else {
            self.createdAt = feedViewPost.post.indexedAt.date
        }

        self.isPartOfThread = enhanced.isPartOfLargerThread
        self.isIncompleteThread = false

        if let threadGroup = enhanced.threadGroup {
            switch threadGroup.displayMode {
            case .standard:
                self.threadDisplayMode = "standard"
                self.threadPostCount = threadGroup.posts.count
                self.threadHiddenCount = 0
            case .expandedThread(let count):
                self.threadDisplayMode = "expanded"
                self.threadPostCount = count
                self.threadHiddenCount = 0
            case .collapsedThread(let hiddenCount):
                self.threadDisplayMode = "collapsed"
                self.threadPostCount = threadGroup.posts.count
                self.threadHiddenCount = hiddenCount
            }
        } else {
            self.threadDisplayMode = nil
            self.threadPostCount = nil
            self.threadHiddenCount = nil
        }
        self.serializedSliceItems = nil
        self.isTemporary = false
        self.feedOrder = nil

        if case .appBskyFeedDefsReasonRepost(let reasonRepost) = feedViewPost.reason {
            self.isRepost = true
            self.repostIndexedAt = reasonRepost.indexedAt.date
        } else {
            self.isRepost = false
            self.repostIndexedAt = nil
        }
        self._decodedMemo = DecodedFeedEntryMemo(box: EquatableBox(feedViewPost), sourceData: encoded)
        self._cachedSliceItems = nil
        self._cachedSliceItemsData = nil
        self._hasDecodedSliceItems = true
    }

    /// Compatibility path for individual callers. Feed page preparation uses
    /// `PreparedFeedSlice.prepare` so serialization finishes before publication.
    convenience init?(from slice: FeedSlice, feedType: String = "timeline") {
        guard let prepared = PreparedFeedSlice(slice: slice) else { return nil }
        self.init(prepared: prepared, feedType: feedType)
    }

    /// Creates only the SwiftData model; all JSON work belongs to the prepared value.
    init(prepared: PreparedFeedSlice, feedType: String) {
        let slice = prepared.slice
        let feedViewPost = prepared.feedViewPost
        self.feedType = feedType
        self.id = Self.computeId(for: feedViewPost, feedType: feedType)
        self.serializedPost = prepared.serializedPost
        self.cursor = nil
        self.cachedAt = Date()
        self.createdAt = prepared.createdAt
        self.serializedSliceItems = prepared.serializedSliceItems

        self.isPartOfThread = slice.shouldShowAsThread
        self.isIncompleteThread = slice.isIncompleteThread

        if slice.items.count > 1 {
            if slice.isIncompleteThread && slice.items.count >= 3 {
                self.threadDisplayMode = "collapsed"
                self.threadPostCount = slice.items.count
                self.threadHiddenCount = max(0, slice.items.count - 3)
            } else {
                self.threadDisplayMode = "expanded"
                self.threadPostCount = slice.items.count
                self.threadHiddenCount = 0
            }
        } else {
            self.threadDisplayMode = "standard"
            self.threadPostCount = 1
            self.threadHiddenCount = 0
        }

        self.isTemporary = false
        self.feedOrder = nil

        if case .appBskyFeedDefsReasonRepost(let reasonRepost) = slice.reason {
            self.isRepost = true
            self.repostIndexedAt = reasonRepost.indexedAt.date
        } else {
            self.isRepost = false
            self.repostIndexedAt = nil
        }
        self._decodedMemo = DecodedFeedEntryMemo(
            box: EquatableBox(feedViewPost),
            sourceData: prepared.serializedPost
        )
        if slice.items.count > 1 {
            self._cachedSliceItems = slice.items
            self._cachedSliceItemsData = prepared.serializedSliceItems
        } else {
            self._cachedSliceItems = nil
            self._cachedSliceItemsData = nil
        }
        self._hasDecodedSliceItems = true
    }

    init(record: CachedFeedRecord) {
        self.id = record.id
        self.feedType = record.feedType
        self.serializedPost = record.serializedPost
        self.cursor = record.cursor
        self.cachedAt = record.cachedAt
        self.createdAt = record.createdAt
        self.feedOrder = record.feedOrder
        self.threadDisplayMode = record.threadDisplayMode
        self.threadPostCount = record.threadPostCount
        self.threadHiddenCount = record.threadHiddenCount
        self.isPartOfThread = record.isPartOfThread
        self.isIncompleteThread = record.isIncompleteThread
        self.isTemporary = record.isTemporary
        self.isRepost = record.isRepost
        self.repostIndexedAt = record.repostIndexedAt
        self.smartFilterCollapseRuleID = record.smartFilterCollapseRuleID
        self.isSmartFilterPending = record.isSmartFilterPending
        self.serializedSliceItems = record.serializedSliceItems
    }

    convenience init(
        record: CachedFeedRecord,
        postBox: EquatableBox<AppBskyFeedDefs.FeedViewPost>?,
        sliceItems: [FeedSliceItem]?
    ) {
        self.init(record: record)
        if let postBox {
            self._decodedMemo = DecodedFeedEntryMemo(box: postBox, sourceData: record.serializedPost)
        }
        if let sliceItems {
            self._cachedSliceItems = sliceItems
            self._cachedSliceItemsData = record.serializedSliceItems
            self._hasDecodedSliceItems = true
        } else if record.serializedSliceItems == nil {
            self._cachedSliceItems = nil
            self._cachedSliceItemsData = nil
            self._hasDecodedSliceItems = true
        }
    }

    @inline(__always)
    private func resolvedMemo() throws -> DecodedFeedEntryMemo {
        let data = serializedPost
        if let memo = _decodedMemo, memo.sourceData == data {
            return memo
        }

        // A post restored from the store, or whose payload changed, is decoded where it is first read.
        let decodeInterval = PerformanceSignposts.beginInterval("FeedModelDecode")
        defer { PerformanceSignposts.endInterval("FeedModelDecode", decodeInterval) }
        do {
            let decoded = try CachedFeedJSONCodecPool.decode(AppBskyFeedDefs.FeedViewPost.self, from: data)
            let memo = DecodedFeedEntryMemo(box: EquatableBox(decoded), sourceData: data)
            _decodedMemo = memo
            return memo
        } catch let DecodingError.keyNotFound(key, context) {
            let path = context.codingPath.map { $0.stringValue }.joined(separator: ".")
            let isNestedEmbedIssue = path.contains("embed") && path.contains("record") && path.components(separatedBy: "record").count > 2

            if isNestedEmbedIssue {
                cachedPostLogger.warning("Cached post has malformed deeply nested embed at \(path), key '\(key.stringValue)' missing - this post has complex nesting that can't be decoded")
                cachedPostLogger.debug("Full error context: \(context.debugDescription)")
                throw DecodingError.keyNotFound(key, context)
            } else {
                cachedPostLogger.error("Failed to decode cached post at \(path): \(String(describing: DecodingError.keyNotFound(key, context)))")
                throw DecodingError.keyNotFound(key, context)
            }
        } catch let decodingError {
            cachedPostLogger.error("Failed to decode cached post: \(String(describing: decodingError))")
            throw decodingError
        }
    }

    /// Reconstructs the original FeedViewPost, caching the result to avoid repeated JSON decoding
    var feedViewPost: AppBskyFeedDefs.FeedViewPost {
        get throws {
            try resolvedMemo().box.value
        }
    }

    /// The decoded FeedViewPost in its cached box. Views store this instead of the
    /// 7.5 KB value, and repeated reads return the same box, so SwiftUI's diffing
    /// of unchanged rows is a pointer comparison.
    var feedViewPostBox: EquatableBox<AppBskyFeedDefs.FeedViewPost> {
        get throws {
            try resolvedMemo().box
        }
    }

    /// Accessor for post URI (for compatibility with existing code)
    var uri: ATProtocolURI? {
        (try? resolvedMemo())?.box.value.post.uri
    }

    /// Accessor for post viewer state (for compatibility)
    var viewer: AppBskyFeedDefs.ViewerState? {
        (try? resolvedMemo())?.box.value.post.viewer
    }

    /// Accessor for post URI string avoiding by-value FeedViewPost copies
    var postURIString: String? {
        (try? resolvedMemo())?.postURIString
    }

  /// Returns the post CID string without JSON-decoding `serializedPost` when possible.
  var postCIDString: String? {
    if let memo = _decodedMemo, memo.sourceData == serializedPost {
      return memo.box.value.post.cid.string
    }
    if let extracted = Self.extractCID(fromEntryID: id) {
      return extracted
    }
    return (try? resolvedMemo())?.box.value.post.cid.string
  }

  private static func extractCID(fromEntryID entryID: String) -> String? {
    let utf8 = entryID.utf8
    var index = utf8.startIndex
    for _ in 0..<2 {
      guard let colon = utf8[index...].firstIndex(of: UInt8(ascii: ":")),
        let length = Int(String(decoding: utf8[index..<colon], as: UTF8.self)),
        length >= 0
      else {
        return nil
      }
      let contentStart = utf8.index(after: colon)
      guard let contentEnd = utf8.index(contentStart, offsetBy: length, limitedBy: utf8.endIndex),
        contentEnd < utf8.endIndex,
        utf8[contentEnd] == UInt8(ascii: "|")
      else {
        return nil
      }
      index = utf8.index(after: contentEnd)
    }
    guard index < utf8.endIndex else { return nil }
    let suffix = String(decoding: utf8[index...], as: UTF8.self)
    if let repostRange = suffix.range(of: "-repost-") {
      return String(suffix[..<repostRange.lowerBound])
    }
    return suffix
  }

    /// Whether this row's thread display mode renders `sliceItems`.
    /// Standard and unspecified rows never display slice items.
    var usesSliceItems: Bool {
        threadDisplayMode == "expanded" || threadDisplayMode == "collapsed"
    }

    /// Test-only inspection hook verifying that standard rows never trigger `sliceItems` JSON decoding.
    var hasDecodedSliceItemsForTesting: Bool {
        _hasDecodedSliceItems
    }

    /// Reconstructs the slice items for thread rendering
    var sliceItems: [FeedSliceItem]? {
        let data = serializedSliceItems
        if _hasDecodedSliceItems, _cachedSliceItemsData == data { return _cachedSliceItems }
        _cachedSliceItems = data.flatMap {
            try? CachedFeedJSONCodecPool.decode([FeedSliceItem].self, from: $0)
        }
        _cachedSliceItemsData = data
        _hasDecodedSliceItems = true
        return _cachedSliceItems
    }

    /// Computed property to check if this cached post represents a thread slice
    var isThreadSlice: Bool {
        guard serializedSliceItems != nil else { return false }
        if let mode = threadDisplayMode, mode != "expanded" && mode != "collapsed" {
            return false
        }
        return (sliceItems?.count ?? 0) > 1
    }

    /// Computed property to get the thread slice representation
    var threadSlice: FeedSlice? {
        guard let memo = try? resolvedMemo() else { return nil }
        let items: [FeedSliceItem]
        if (usesSliceItems || (threadDisplayMode == nil && serializedSliceItems != nil)),
           let decoded = sliceItems, !decoded.isEmpty {
            items = decoded
        } else if let mainPost = memo.mainFeedPost {
            items = [FeedSliceItem(post: memo.box.value.post, record: mainPost)]
        } else {
            return nil
        }
        let box = memo.box

        let rootUri: String
        if let reply = box.value.reply,
           case .appBskyFeedDefsPostView(let rootPost) = reply.root {
            rootUri = rootPost.uri.uriString()
        } else {
            rootUri = memo.postURIString
        }

        return FeedSlice(
            items: items,
            isIncompleteThread: isIncompleteThread,
            rootUri: rootUri,
            feedPostUri: memo.postURIString,
            reason: box.value.reason,
            feedContext: box.value.feedContext,
            reqId: box.value.reqId
        )
    }
}

// MARK: - Embedding helpers

extension CachedFeedViewPost {
    /// Extract the primary AppBskyFeedPost contained in this cached item (the main visible post/reply).
    var mainFeedPost: AppBskyFeedPost? {
        (try? resolvedMemo())?.mainFeedPost
    }

    /// Extract ancillary AppBskyFeedPost objects referenced by this feed row (parent/root/quoted if available).
    func ancillaryFeedPosts() -> [AppBskyFeedPost] {
        (try? resolvedMemo())?.ancillaryPosts ?? []
    }
}

// MARK: - Upsert Support

extension CachedFeedViewPost {
    /// Updates this cached post with values from another instance.
    /// Used for upsert operations to update existing records in place,
    /// avoiding SwiftData unique constraint violations.
    func update(from source: CachedFeedViewPost) {
        guard source !== self else { return }
        guard feedType == source.feedType else {
            cachedPostLogger.error(
                "Refusing cross-feed cache update from \(source.feedType, privacy: .public) to \(self.feedType, privacy: .public)"
            )
            return
        }
        self.serializedPost = source.serializedPost
        self._decodedMemo = source._decodedMemo
        self.cursor = source.cursor
        self.cachedAt = source.cachedAt
        self.createdAt = source.createdAt
        self.feedOrder = source.feedOrder
        self.threadDisplayMode = source.threadDisplayMode
        self.threadPostCount = source.threadPostCount
        self.threadHiddenCount = source.threadHiddenCount
        self.isPartOfThread = source.isPartOfThread
        self.isIncompleteThread = source.isIncompleteThread
        self.isRepost = source.isRepost
        self.repostIndexedAt = source.repostIndexedAt
        self.serializedSliceItems = source.serializedSliceItems
        self._cachedSliceItems = source._cachedSliceItems
        self._cachedSliceItemsData = source._cachedSliceItemsData
        self._hasDecodedSliceItems = source._hasDecodedSliceItems
    }

    /// Updates persisted fields in place from a `Sendable` `CachedFeedRecord` without
    /// sharing `PersistentModel` instances across actor / `ModelContext` boundaries.
    func update(fromRecord record: CachedFeedRecord) {
        guard feedType == record.feedType else {
            cachedPostLogger.error(
                "Refusing cross-feed record update from \(record.feedType, privacy: .public) to \(self.feedType, privacy: .public)"
            )
            return
        }
        if self.serializedPost != record.serializedPost {
            self.serializedPost = record.serializedPost
            self._decodedMemo = nil
        }
        self.cursor = record.cursor
        self.cachedAt = record.cachedAt
        self.createdAt = record.createdAt
        self.feedOrder = record.feedOrder
        self.threadDisplayMode = record.threadDisplayMode
        self.threadPostCount = record.threadPostCount
        self.threadHiddenCount = record.threadHiddenCount
        self.isPartOfThread = record.isPartOfThread
        self.isIncompleteThread = record.isIncompleteThread
        self.isRepost = record.isRepost
        self.repostIndexedAt = record.repostIndexedAt
        if self.serializedSliceItems != record.serializedSliceItems {
            self.serializedSliceItems = record.serializedSliceItems
            self._cachedSliceItems = nil
            self._cachedSliceItemsData = nil
            self._hasDecodedSliceItems = false
        }
    }
}

/// Immutable page-preparation output. Only Sendable protocol values and bytes
/// cross from the concurrent executor to the main actor's SwiftData models.
struct PreparedFeedSlice: Sendable {
    let slice: FeedSlice
    let feedViewPost: AppBskyFeedDefs.FeedViewPost
    let serializedPost: Data
    let serializedSliceItems: Data?
    let createdAt: Date

    init?(slice: FeedSlice) {
        self.init(slice: slice, encoder: nil)
    }

    fileprivate init?(slice: FeedSlice, encoder: JSONEncoder?) {
        guard let mainItem = slice.items.last else { return nil }
        let feedViewPost = AppBskyFeedDefs.FeedViewPost(
            post: mainItem.post,
            reply: slice.originalReply ?? Self.createReplyRefFromSlice(slice),
            reason: slice.reason,
            feedContext: slice.feedContext,
            reqId: slice.reqId
        )
        let shouldEncodeSliceItems = slice.items.count > 1
        do {
            if let encoder {
                self.serializedPost = try encoder.encode(feedViewPost)
                self.serializedSliceItems = shouldEncodeSliceItems ? (try? encoder.encode(slice.items)) : nil
            } else {
                self.serializedPost = try CachedFeedJSONCodecPool.encode(feedViewPost)
                self.serializedSliceItems = shouldEncodeSliceItems ? (try? CachedFeedJSONCodecPool.encode(slice.items)) : nil
            }
        } catch {
            cachedPostLogger.error("Failed to encode feedViewPost: \(error)")
            return nil
        }
        self.slice = slice
        self.feedViewPost = feedViewPost
        self.createdAt = mainItem.record.createdAt.date
    }

    @concurrent
    static func prepare(_ slices: [FeedSlice]) async throws -> [PreparedFeedSlice] {
        let signpostID = PerformanceSignposts.beginFeedPreparation(itemCount: slices.count)
        defer { PerformanceSignposts.endFeedPreparation(id: signpostID, itemCount: slices.count) }
        try Task.checkCancellation()
        guard !slices.isEmpty else { return [] }

        let sharedEncoder = JSONEncoder()
        var prepared: [PreparedFeedSlice] = []
        prepared.reserveCapacity(slices.count)
        for slice in slices {
            try Task.checkCancellation()
            if let value = PreparedFeedSlice(slice: slice, encoder: sharedEncoder) {
                prepared.append(value)
            }
        }
        try Task.checkCancellation()
        return prepared
    }

    /// Creates ReplyRef from slice items (reconstructing the thread structure)
    private static func createReplyRefFromSlice(_ slice: FeedSlice) -> AppBskyFeedDefs.ReplyRef? {
        guard slice.items.count > 1 else { return nil }
        let parentItem = slice.items[slice.items.count - 2]
        guard let rootItem = slice.items.first else { return nil }
        if let expectedParentURI = slice.items.last?.record.reply?.parent.uri.uriString(),
           parentItem.id != expectedParentURI {
            return nil
        }

        let parent = AppBskyFeedDefs.ReplyRefParentUnion.appBskyFeedDefsPostView(parentItem.post)
        let root = AppBskyFeedDefs.ReplyRefRootUnion.appBskyFeedDefsPostView(rootItem.post)
        let grandparentAuthor = parentItem.parentAuthor
            ?? (slice.items.count > 2 ? slice.items[slice.items.count - 3].post.author : nil)

        return AppBskyFeedDefs.ReplyRef(
            root: root,
            parent: parent,
            grandparentAuthor: grandparentAuthor
        )
    }
}

// MARK: - Sendable Record & Snapshot

/// Sendable snapshot of a cached feed post row for safe actor-boundary crossing
struct CachedFeedRecord: Sendable, Identifiable {
    let id: String
    let feedType: String
    let serializedPost: Data
    let serializedSliceItems: Data?
    let cursor: String?
    let cachedAt: Date
    let createdAt: Date
    let feedOrder: Int?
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
}

extension CachedFeedViewPost {
    func applyingPostEdit(_ updated: AppBskyFeedDefs.PostView) -> CachedFeedViewPost? {
        guard let oldBox = try? feedViewPostBox else { return nil }
        let patchedEntry = PostEditPatcher.patch(oldBox.value, with: updated)

        let patchedSliceItems: [FeedSliceItem]?
        let sliceChanged: Bool
        if usesSliceItems, let existingSlices = sliceItems {
            let result = PostEditPatcher.patch(existingSlices, with: updated)
            patchedSliceItems = result.items
            sliceChanged = result.changed
        } else {
            patchedSliceItems = nil
            sliceChanged = false
        }

        guard patchedEntry.changed || sliceChanged else { return nil }

        let encodedPost: Data
        if patchedEntry.changed {
            guard let encoded = try? CachedFeedJSONCodecPool.encode(patchedEntry.value) else {
                return nil
            }
            encodedPost = encoded
        } else {
            encodedPost = serializedPost
        }

        let encodedSliceItems: Data?
        if sliceChanged, let patchedSliceItems {
            guard let encoded = try? CachedFeedJSONCodecPool.encode(patchedSliceItems) else {
                return nil
            }
            encodedSliceItems = encoded
        } else {
            encodedSliceItems = serializedSliceItems
        }

        let newID = patchedEntry.changed
            ? Self.computeId(for: patchedEntry.value, feedType: feedType)
            : id

        let record = CachedFeedRecord(
            id: newID,
            feedType: feedType,
            serializedPost: encodedPost,
            serializedSliceItems: encodedSliceItems,
            cursor: cursor,
            cachedAt: cachedAt,
            createdAt: createdAt,
            feedOrder: feedOrder,
            threadDisplayMode: threadDisplayMode,
            threadPostCount: threadPostCount,
            threadHiddenCount: threadHiddenCount,
            isPartOfThread: isPartOfThread,
            isIncompleteThread: isIncompleteThread,
            isTemporary: isTemporary,
            isRepost: isRepost,
            repostIndexedAt: repostIndexedAt,
            smartFilterCollapseRuleID: smartFilterCollapseRuleID,
            isSmartFilterPending: isSmartFilterPending
        )
        let box = patchedEntry.changed ? EquatableBox(patchedEntry.value) : oldBox
        return CachedFeedViewPost(
            record: record,
            postBox: box,
            sliceItems: sliceChanged ? patchedSliceItems : _cachedSliceItems
        )
    }

    func asRecord(normalizeStandardSliceItems: Bool = false) -> CachedFeedRecord {
        let normalizedSliceItems = (normalizeStandardSliceItems && !usesSliceItems) ? nil : serializedSliceItems
        return CachedFeedRecord(
            id: id,
            feedType: feedType,
            serializedPost: serializedPost,
            serializedSliceItems: normalizedSliceItems,
            cursor: cursor,
            cachedAt: cachedAt,
            createdAt: createdAt,
            feedOrder: feedOrder,
            threadDisplayMode: threadDisplayMode,
            threadPostCount: threadPostCount,
            threadHiddenCount: threadHiddenCount,
            isPartOfThread: isPartOfThread,
            isIncompleteThread: isIncompleteThread,
            isTemporary: isTemporary,
            isRepost: isRepost,
            repostIndexedAt: repostIndexedAt,
            smartFilterCollapseRuleID: smartFilterCollapseRuleID,
            isSmartFilterPending: isSmartFilterPending
        )
    }
}
