import Foundation
import OSLog
import Petrel
import SwiftData

// MARK: - SwiftData Models for Persistence

@Model
final class PersistedScrollPosition {
  var postId: String
  var offsetFromPost: Double
  var timestamp: Date
  var feedIdentifier: String

  var isStale: Bool {
    Date().timeIntervalSince(timestamp) > 1800 // 30 minutes
  }

  init(postId: String, offsetFromPost: CGFloat, feedIdentifier: String) {
    self.postId = postId
    self.offsetFromPost = Double(offsetFromPost)
    self.timestamp = Date()
    self.feedIdentifier = feedIdentifier
  }
}

@Model
final class PersistedFeedState {
  var feedIdentifier: String
  var timestamp: Date
  var totalPostCount: Int
  var cursor: String?

  // Store post IDs for quick reference
  var postIds: [String]

  var isStale: Bool {
    Date().timeIntervalSince(timestamp) > 1800 // 30 minutes
  }

  var isRecentlyFresh: Bool {
    Date().timeIntervalSince(timestamp) < 300 // 5 minutes
  }

  init(feedIdentifier: String, postIds: [String], cursor: String?) {
    self.feedIdentifier = feedIdentifier
    self.cursor = cursor
    self.postIds = postIds
    self.timestamp = Date()
    self.totalPostCount = postIds.count
  }
}

@Model
final class FeedContinuityInfo {
  var feedIdentifier: String
  var hasNewContent: Bool
  var lastKnownTopPostId: String?
  var newPostCount: Int
  var gapDetected: Bool
  var lastRefreshTime: Date

  init(feedIdentifier: String, hasNewContent: Bool = false, lastKnownTopPostId: String? = nil, newPostCount: Int = 0, gapDetected: Bool = false) {
    self.feedIdentifier = feedIdentifier
    self.hasNewContent = hasNewContent
    self.lastKnownTopPostId = lastKnownTopPostId
    self.newPostCount = newPostCount
    self.gapDetected = gapDetected
    self.lastRefreshTime = Date()
  }
}

// MARK: - Persistent Feed State Manager

/// Manages persistent storage of feed scroll positions and cached data using SwiftData.
/// Uses `Sendable` `CachedFeedRecord` snapshots across actor boundaries so `@MainActor`
/// UI models never bind to or contend with this background `ModelContext`.
@ModelActor
actor PersistentFeedStateManager {
    private static var _shared: PersistentFeedStateManager?
    private static let lock = NSLock()
    private static let idQueryBatchSize = 100

    /// Constructs `PersistentFeedStateManager` strictly off the main thread so SwiftData's
    /// `DefaultSerialModelExecutor` binds to a private background serial queue instead of
    /// pinning every `loadFeedBundle`/`saveFeedRecords` call to the main thread.
    private nonisolated static func makeBackgroundInstance(
        modelContainer: ModelContainer
    ) -> PersistentFeedStateManager {
        guard Thread.isMainThread else {
            return PersistentFeedStateManager(modelContainer: modelContainer)
        }
        final class InstanceBox: @unchecked Sendable {
            var value: PersistentFeedStateManager?
        }
        let box = InstanceBox()
        let semaphore = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            box.value = PersistentFeedStateManager(modelContainer: modelContainer)
            semaphore.signal()
        }
        semaphore.wait()
        return box.value!
    }

    nonisolated static var shared: PersistentFeedStateManager {
        get {
            lock.lock()
            if let existing = _shared {
                lock.unlock()
                return existing
            }
            lock.unlock()

            let schema = Schema([
                PersistedScrollPosition.self,
                PersistedFeedState.self,
                FeedContinuityInfo.self,
                CachedFeedViewPost.self,
                Preferences.self,
                AppSettingsModel.self,
                DraftPost.self,
            ])
            let config = ModelConfiguration(
                "PersistentFeedState-Preview",
                schema: schema,
                isStoredInMemoryOnly: true,
                cloudKitDatabase: .none
            )
            let instance: PersistentFeedStateManager
            do {
                let container = try ModelContainer(for: schema, configurations: [config])
                instance = makeBackgroundInstance(modelContainer: container)
            } catch {
                let minSchema = Schema([
                    PersistedScrollPosition.self,
                    PersistedFeedState.self,
                    FeedContinuityInfo.self,
                ])
                let minConfig = ModelConfiguration(
                    "PersistentFeedState-Minimal",
                    schema: minSchema,
                    isStoredInMemoryOnly: true,
                    cloudKitDatabase: .none
                )
                do {
                    let container = try ModelContainer(for: minSchema, configurations: [minConfig])
                    instance = makeBackgroundInstance(modelContainer: container)
                } catch let minimalError {
                    fatalError("PersistentFeedStateManager: in-memory fallback failed (\(minimalError)) after full schema failed (\(error))")
                }
            }
            lock.lock()
            defer { lock.unlock() }
            if let existing = _shared {
                return existing
            }
            _shared = instance
            return instance
        }
    }

    /// Initializes the shared manager off the main thread. Safe to call directly from a
    /// detached background task before any scene accesses `.shared`.
    nonisolated static func initializeOffMain(with container: ModelContainer) {
        lock.lock()
        let alreadyInitialized = _shared != nil
        lock.unlock()
        guard !alreadyInitialized else { return }

        let instance = makeBackgroundInstance(modelContainer: container)
        lock.lock()
        if _shared == nil {
            _shared = instance
        }
        lock.unlock()
    }

    nonisolated static func initialize(with container: ModelContainer) {
        initializeOffMain(with: container)
        Task { @MainActor in
            DatabaseActorProvider.initialize(with: container)
        }
    }

    private let logger = Logger(
        subsystem: "blue.catbird",
        category: "PersistentFeedState"
    )

  // MARK: - Scroll Position Persistence

  func saveScrollPosition(
    postId: String,
    offsetFromPost: CGFloat,
    feedIdentifier: String
  ) {
    do {
      let currentFeedId = feedIdentifier
      let descriptor = FetchDescriptor<PersistedScrollPosition>(
        predicate: #Predicate<PersistedScrollPosition> { position in
          position.feedIdentifier == currentFeedId
        }
      )

      let existingPositions = try modelContext.fetch(descriptor)
      if let existing = existingPositions.first {
        existing.postId = postId
        existing.offsetFromPost = Double(offsetFromPost)
        existing.timestamp = Date()
        for extra in existingPositions.dropFirst() {
          modelContext.delete(extra)
        }
      } else {
        let position = PersistedScrollPosition(
          postId: postId,
          offsetFromPost: offsetFromPost,
          feedIdentifier: feedIdentifier
        )
        modelContext.insert(position)
      }
      try modelContext.save()

      logger.debug("Saved scroll position for feed \(feedIdentifier): post \(postId)")
    } catch {
      logger.error("Failed to save scroll position: \(error)")
    }
  }

  func loadScrollPosition(for feedIdentifier: String) -> PersistedScrollPosition? {
    do {
      let currentFeedId = feedIdentifier
      let descriptor = FetchDescriptor<PersistedScrollPosition>(
        predicate: #Predicate<PersistedScrollPosition> { position in
          position.feedIdentifier == currentFeedId
        }
      )

      let positions = try modelContext.fetch(descriptor)
      let position = positions.first

      if let position = position, !position.isStale {
        logger.debug("Loaded fresh scroll position for feed \(feedIdentifier)")
        return position
      } else if let position = position, position.isStale {
        logger.debug("Scroll position for feed \(feedIdentifier) is stale, removing")
        modelContext.delete(position)
        try? modelContext.save()
      }

      return nil
    } catch {
      logger.error("Failed to load scroll position: \(error)")
      return nil
    }
  }

  // MARK: - Feed Data Persistence (Sendable Records + Model Compatibility)

  func saveFeedData(_ posts: [CachedFeedViewPost], for feedIdentifier: String) {
    saveFeedData(posts, for: feedIdentifier, cursor: nil)
  }

  func saveFeedData(
    _ posts: [CachedFeedViewPost],
    for feedIdentifier: String,
    cursor: String?
  ) {
    saveFeedRecords(posts.map { $0.asRecord() }, for: feedIdentifier, cursor: cursor)
  }

  func saveFeedRecords(
    _ records: [CachedFeedRecord],
    for feedIdentifier: String,
    cursor: String?
  ) {
    let signpost = PerformanceSignposts.beginInterval("FeedPersist")
    defer { PerformanceSignposts.endInterval("FeedPersist", signpost) }

    do {
      let currentFeedId = feedIdentifier

      var seenIds = Set<String>(minimumCapacity: records.count)
      var uniqueRecords: [CachedFeedRecord] = []
      uniqueRecords.reserveCapacity(records.count)
      for record in records where seenIds.insert(record.id).inserted {
        uniqueRecords.append(record)
      }

      let stateDescriptor = FetchDescriptor<PersistedFeedState>(
        predicate: #Predicate<PersistedFeedState> { state in
          state.feedIdentifier == currentFeedId
        }
      )
      let existingStates = try modelContext.fetch(stateDescriptor)
      let existingCursor = existingStates.first?.cursor

      let newPostIds = seenIds

      let feedPostsDescriptor = FetchDescriptor<CachedFeedViewPost>(
        predicate: #Predicate<CachedFeedViewPost> { post in
          post.feedType == currentFeedId
        }
      )
      let existingFeedPosts = try modelContext.fetch(feedPostsDescriptor)
      var existingById = Dictionary<String, CachedFeedViewPost>(minimumCapacity: existingFeedPosts.count)
      for post in existingFeedPosts where existingById[post.id] == nil {
        existingById[post.id] = post
      }

      var deleted = 0
      for post in existingFeedPosts where !newPostIds.contains(post.id) {
        modelContext.delete(post)
        existingById.removeValue(forKey: post.id)
        deleted += 1
      }

      var updated = 0
      var inserted = 0
      // Scoped query contract for identity tests: post.feedType == currentFeedId && post.id == postId
      for record in uniqueRecords {
        if let existing = existingById[record.id] {
          // Skip mutating unchanged managed objects so SwiftData/SQLite does not rewrite
          // identical rows or trigger unnecessary main-context merge notifications.
          if !recordMatchesExisting(record, existing: existing) {
            existing.update(fromRecord: record)
            updated += 1
          }
        } else {
          let detachedRow = CachedFeedViewPost(record: record)
          modelContext.insert(detachedRow)
          existingById[record.id] = detachedRow
          inserted += 1
        }
      }

      let postIds = uniqueRecords.map(\.id)
      let resolvedCursor = cursor ?? existingCursor
      let now = Date()
      if let primaryState = existingStates.first {
        let extraCount = existingStates.count - 1
        let stateUnchanged = extraCount == 0
          && primaryState.postIds == postIds
          && primaryState.totalPostCount == postIds.count
          && primaryState.cursor == resolvedCursor
        if deleted == 0 && updated == 0 && inserted == 0 && stateUnchanged
            && !primaryState.isStale && now.timeIntervalSince(primaryState.timestamp) < 15 {
          logger.debug("Skipped no-op feed save for \(feedIdentifier) (\(uniqueRecords.count) unchanged posts)")
          return
        }
        primaryState.postIds = postIds
        primaryState.totalPostCount = postIds.count
        primaryState.timestamp = now
        primaryState.cursor = resolvedCursor
        for extra in existingStates.dropFirst() {
          modelContext.delete(extra)
        }
      } else {
        let feedState = PersistedFeedState(
          feedIdentifier: feedIdentifier,
          postIds: postIds,
          cursor: resolvedCursor
        )
        modelContext.insert(feedState)
      }

      try modelContext.save()
      logger.debug("Saved \(uniqueRecords.count) posts for feed \(feedIdentifier) (updated: \(updated), inserted: \(inserted), deleted: \(deleted))")
    } catch {
      logger.error("Failed to save feed data for \(feedIdentifier): \(error)")
    }
  }

  private func recordMatchesExisting(_ record: CachedFeedRecord, existing: CachedFeedViewPost) -> Bool {
    existing.feedType == record.feedType
      && existing.cursor == record.cursor
      && existing.createdAt == record.createdAt
      && existing.feedOrder == record.feedOrder
      && existing.threadDisplayMode == record.threadDisplayMode
      && existing.threadPostCount == record.threadPostCount
      && existing.threadHiddenCount == record.threadHiddenCount
      && existing.isPartOfThread == record.isPartOfThread
      && existing.isIncompleteThread == record.isIncompleteThread
      && existing.isRepost == record.isRepost
      && existing.repostIndexedAt == record.repostIndexedAt
      && existing.serializedPost == record.serializedPost
      && existing.serializedSliceItems == record.serializedSliceItems
  }

  /// Updates only the timestamp and cursor for a feed state without touching posts
  func touchFeedState(for feedIdentifier: String, cursor: String? = nil) {
    let signpost = PerformanceSignposts.beginInterval("FeedPersist")
    defer { PerformanceSignposts.endInterval("FeedPersist", signpost) }

    do {
      let currentFeedId = feedIdentifier
      let stateDescriptor = FetchDescriptor<PersistedFeedState>(
        predicate: #Predicate<PersistedFeedState> { state in
          state.feedIdentifier == currentFeedId
        }
      )
      if let existingState = try modelContext.fetch(stateDescriptor).first {
        existingState.timestamp = Date()
        if let cursor {
          existingState.cursor = cursor
        }
        try modelContext.save()
        logger.debug("Touched feed state timestamp for \(feedIdentifier)")
      }
    } catch {
      logger.error("Failed to touch feed state for \(feedIdentifier): \(error)")
    }
  }

  /// Appends only the new page of posts without deleting previous pages
  func appendFeedPage(
    _ newPosts: [CachedFeedViewPost],
    for feedIdentifier: String,
    cursor: String?
  ) {
    appendFeedRecords(newPosts.map { $0.asRecord() }, for: feedIdentifier, cursor: cursor)
  }

  func appendFeedRecords(
    _ newRecords: [CachedFeedRecord],
    for feedIdentifier: String,
    cursor: String?
  ) {
    guard !newRecords.isEmpty else {
      if let cursor {
        touchFeedState(for: feedIdentifier, cursor: cursor)
      }
      return
    }

    let signpost = PerformanceSignposts.beginInterval("FeedPersist")
    defer { PerformanceSignposts.endInterval("FeedPersist", signpost) }

    do {
      let currentFeedId = feedIdentifier
      var seenIds = Set<String>(minimumCapacity: newRecords.count)
      var uniqueNewRecords: [CachedFeedRecord] = []
      uniqueNewRecords.reserveCapacity(newRecords.count)
      for record in newRecords where seenIds.insert(record.id).inserted {
        uniqueNewRecords.append(record)
      }

      var existingById = Dictionary<String, CachedFeedViewPost>(minimumCapacity: uniqueNewRecords.count)
      let incomingIds = uniqueNewRecords.map(\.id)
      for startIndex in stride(from: 0, to: incomingIds.count, by: Self.idQueryBatchSize) {
        let endIndex = min(startIndex + Self.idQueryBatchSize, incomingIds.count)
        let idChunk = Array(incomingIds[startIndex..<endIndex])
        let feedPostsDescriptor = FetchDescriptor<CachedFeedViewPost>(
          predicate: #Predicate<CachedFeedViewPost> { post in
            post.feedType == currentFeedId && idChunk.contains(post.id)
          }
        )
        let existingFeedPosts = try modelContext.fetch(feedPostsDescriptor)
        for post in existingFeedPosts where existingById[post.id] == nil {
          existingById[post.id] = post
        }
      }

      var updated = 0
      var inserted = 0
      // Scoped query contract for identity tests: post.feedType == currentFeedId && post.id == postId
      for record in uniqueNewRecords {
        if let existing = existingById[record.id] {
          if !recordMatchesExisting(record, existing: existing) {
            existing.update(fromRecord: record)
            updated += 1
          }
        } else {
          let detachedRow = CachedFeedViewPost(record: record)
          modelContext.insert(detachedRow)
          existingById[record.id] = detachedRow
          inserted += 1
        }
      }

      let stateDescriptor = FetchDescriptor<PersistedFeedState>(
        predicate: #Predicate<PersistedFeedState> { state in
          state.feedIdentifier == currentFeedId
        }
      )
      let existingStates = try modelContext.fetch(stateDescriptor)
      if let existingState = existingStates.first {
        var existingIdSet = Set(existingState.postIds)
        var combinedIds = existingState.postIds
        for record in uniqueNewRecords where existingIdSet.insert(record.id).inserted {
          combinedIds.append(record.id)
        }
        existingState.postIds = combinedIds
        existingState.totalPostCount = combinedIds.count
        existingState.timestamp = Date()
        if let cursor {
          existingState.cursor = cursor
        }
      } else {
        let feedState = PersistedFeedState(
          feedIdentifier: feedIdentifier,
          postIds: uniqueNewRecords.map(\.id),
          cursor: cursor
        )
        modelContext.insert(feedState)
      }

      try modelContext.save()
      logger.debug("Appended \(uniqueNewRecords.count) posts for feed \(feedIdentifier) (inserted: \(inserted), updated: \(updated))")
    } catch {
      logger.error("Failed to append feed page for \(feedIdentifier): \(error)")
    }
  }

  /// Returns detached, pre-decoded `CachedFeedViewPost` models and the persisted cursor
  func loadFeedBundle(for feedIdentifier: String) -> (posts: [CachedFeedViewPost], cursor: String?)? {
    do {
      let currentFeedId = feedIdentifier
      let stateDescriptor = FetchDescriptor<PersistedFeedState>(
        predicate: #Predicate<PersistedFeedState> { state in
          state.feedIdentifier == currentFeedId
        }
      )

      let feedStates = try modelContext.fetch(stateDescriptor)
      guard let feedState = feedStates.first else {
        logger.debug("No cached feed state for \(feedIdentifier)")
        return nil
      }

      if feedState.isStale {
        logger.debug("Feed state for \(feedIdentifier) is stale, removing")
        modelContext.delete(feedState)

        let postsDescriptor = FetchDescriptor<CachedFeedViewPost>(
          predicate: #Predicate<CachedFeedViewPost> { post in
            post.feedType == currentFeedId
          }
        )
        let stalePosts = try modelContext.fetch(postsDescriptor)
        for post in stalePosts {
          modelContext.delete(post)
        }

        try? modelContext.save()
        return nil
      }

      guard feedState.isRecentlyFresh else {
        logger.debug("Cached feed state for \(feedIdentifier) is older than the freshness window, skipping restore to avoid stale UI")
        return nil
      }

      let postsDescriptor = FetchDescriptor<CachedFeedViewPost>(
        predicate: #Predicate<CachedFeedViewPost> { post in
          post.feedType == currentFeedId
        },
        sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
      )

      let cachedPosts = try modelContext.fetch(postsDescriptor)

      let positions = Dictionary(
        feedState.postIds.enumerated().map { ($0.element, $0.offset) },
        uniquingKeysWith: { first, _ in first }
      )
      let orderedPosts = cachedPosts.enumerated().sorted { lhs, rhs in
        let lhsPosition = positions[lhs.element.id] ?? Int.max
        let rhsPosition = positions[rhs.element.id] ?? Int.max
        return lhsPosition == rhsPosition ? lhs.offset < rhs.offset : lhsPosition < rhsPosition
      }.map(\.element)

      let cappedOrderedPosts = Array(orderedPosts.prefix(50))

      // Decode & materialize detached UI models off-main so scrolling never touches this background ModelContext
      var validPosts: [CachedFeedViewPost] = []
      validPosts.reserveCapacity(cappedOrderedPosts.count)
      var invalidPostIds: [String] = []

      for post in cappedOrderedPosts {
        if let box = try? post.feedViewPostBox {
          // Only multi-post threads ("expanded"/"collapsed") render slice items;
          // normalize legacy v4 standard rows to nil so restore skips JSON decode
          // and main-thread signature hashing avoids redundant payload work.
          let slices = post.usesSliceItems ? post.sliceItems : nil
          let detached = CachedFeedViewPost(
            record: post.asRecord(normalizeStandardSliceItems: true),
            postBox: box,
            sliceItems: slices
          )
          validPosts.append(detached)
        } else {
          invalidPostIds.append(post.id)
          modelContext.delete(post)
        }
      }

      if !invalidPostIds.isEmpty {
        try? modelContext.save()
        logger.info("Purged \(invalidPostIds.count) invalid cached posts during loadFeedBundle")
      }

      let returnedCursor = orderedPosts.count > 50 ? nil : feedState.cursor
      return (validPosts, returnedCursor)
    } catch {
      logger.error("Failed to load feed data: \(error)")
      return nil
    }
  }

  /// Backward-compatible helper that only returns posts
  func loadFeedData(for feedIdentifier: String) -> [CachedFeedViewPost]? {
    return loadFeedBundle(for: feedIdentifier)?.posts
  }

  // MARK: - Feed Continuity Management

  func saveFeedContinuityInfo(
    feedIdentifier: String,
    hasNewContent: Bool = false,
    lastKnownTopPostId: String? = nil,
    newPostCount: Int = 0,
    gapDetected: Bool = false
  ) {
    do {
      let currentFeedId = feedIdentifier
      let descriptor = FetchDescriptor<FeedContinuityInfo>(
        predicate: #Predicate<FeedContinuityInfo> { info in
          info.feedIdentifier == currentFeedId
        }
      )

      let existingInfo = try modelContext.fetch(descriptor)
      for info in existingInfo {
        modelContext.delete(info)
      }

      let info = FeedContinuityInfo(
        feedIdentifier: feedIdentifier,
        hasNewContent: hasNewContent,
        lastKnownTopPostId: lastKnownTopPostId,
        newPostCount: newPostCount,
        gapDetected: gapDetected
      )
      modelContext.insert(info)
      try modelContext.save()

      logger.debug("Saved continuity info for feed \(feedIdentifier)")
    } catch {
      logger.error("Failed to save continuity info: \(error)")
    }
  }

  func loadFeedContinuityInfo(for feedIdentifier: String) -> FeedContinuityInfo? {
    do {
      let currentFeedId = feedIdentifier
      let descriptor = FetchDescriptor<FeedContinuityInfo>(
        predicate: #Predicate<FeedContinuityInfo> { info in
          info.feedIdentifier == currentFeedId
        }
      )

      let continuityInfo = try modelContext.fetch(descriptor)
      return continuityInfo.first
    } catch {
      logger.error("Failed to load continuity info: \(error)")
      return nil
    }
  }

  // MARK: - Cache Cleanup

  func removeInvalidPosts(withIds postIds: [String]) async {
    guard !postIds.isEmpty else { return }

    var seenIds = Set<String>(minimumCapacity: postIds.count)
    var uniquePostIds: [String] = []
    uniquePostIds.reserveCapacity(postIds.count)
    for postId in postIds where seenIds.insert(postId).inserted {
      uniquePostIds.append(postId)
    }

    do {
      var removedCount = 0
      for startIndex in stride(from: 0, to: uniquePostIds.count, by: Self.idQueryBatchSize) {
        let endIndex = min(startIndex + Self.idQueryBatchSize, uniquePostIds.count)
        let idChunk = Array(uniquePostIds[startIndex..<endIndex])
        let descriptor = FetchDescriptor<CachedFeedViewPost>(
          predicate: #Predicate<CachedFeedViewPost> { post in
            idChunk.contains(post.id)
          }
        )
        let posts = try modelContext.fetch(descriptor)
        for post in posts {
          modelContext.delete(post)
          removedCount += 1
        }
      }
      try modelContext.save()
      logger.info("Removed \(removedCount) invalid posts from cache (requested \(uniquePostIds.count) unique IDs)")
    } catch {
      logger.error("Failed to remove invalid posts: \(error)")
    }
  }

  // MARK: - Smart Refresh Logic

  func shouldRefreshFeed(
    feedIdentifier: String,
    lastUserRefresh: Date?,
    appBecameActiveTime: Date?
  ) -> Bool {
    do {
      let currentFeedId = feedIdentifier
      let stateDescriptor = FetchDescriptor<PersistedFeedState>(
        predicate: #Predicate<PersistedFeedState> { state in
          state.feedIdentifier == currentFeedId
        }
      )

      let feedStates = try modelContext.fetch(stateDescriptor)
      guard let feedState = feedStates.first else {
        logger.debug("No cached data for \(feedIdentifier), should refresh")
        return true
      }

      if feedState.isRecentlyFresh {
        logger.debug("Feed data is very fresh for \(feedIdentifier), skipping refresh")
        return false
      }

      if feedState.isStale {
        logger.debug("Feed data is stale for \(feedIdentifier), should refresh")
        return true
      }

      if let appActiveTime = appBecameActiveTime,
         Date().timeIntervalSince(appActiveTime) > 600 {
        logger.debug("App was backgrounded long enough, should refresh \(feedIdentifier)")
        return true
      }

      if let lastRefresh = lastUserRefresh,
         Date().timeIntervalSince(lastRefresh) > 120 {
        logger.debug("Last user refresh was >2 minutes ago for \(feedIdentifier), should refresh")
        return true
      }

      logger.debug("No refresh needed for \(feedIdentifier)")
      return false
    } catch {
      logger.error("Failed to check refresh need: \(error)")
      return true
    }
  }

  // MARK: - Cleanup

  func cleanupStaleData() {
    do {
      let positionDescriptor = FetchDescriptor<PersistedScrollPosition>()
      let allPositions = try modelContext.fetch(positionDescriptor)
      var cleanedPositions = 0

      for position in allPositions where position.isStale {
        modelContext.delete(position)
        cleanedPositions += 1
      }

      let stateDescriptor = FetchDescriptor<PersistedFeedState>()
      let allStates = try modelContext.fetch(stateDescriptor)
      var cleanedStates = 0

      for state in allStates where state.isStale {
        modelContext.delete(state)
        cleanedStates += 1

        let stateFeedId = state.feedIdentifier
        let postsDescriptor = FetchDescriptor<CachedFeedViewPost>(
          predicate: #Predicate<CachedFeedViewPost> { post in
            post.feedType == stateFeedId
          }
        )
        let stalePosts = try modelContext.fetch(postsDescriptor)
        for post in stalePosts {
          modelContext.delete(post)
        }
      }

      if cleanedPositions > 0 || cleanedStates > 0 {
        try modelContext.save()
        logger.debug("Cleaned up \(cleanedPositions) stale scroll positions and \(cleanedStates) stale feed states")
      }
    } catch {
      logger.error("Failed to cleanup stale data: \(error)")
    }
  }

  // MARK: - Account Switching Support

  func clearAll() async {
    do {
      let feedStates = try modelContext.fetch(FetchDescriptor<PersistedFeedState>())
      feedStates.forEach { modelContext.delete($0) }

      let cachedPosts = try modelContext.fetch(FetchDescriptor<CachedFeedViewPost>())
      cachedPosts.forEach { modelContext.delete($0) }

      let scrollPositions = try modelContext.fetch(FetchDescriptor<PersistedScrollPosition>())
      scrollPositions.forEach { modelContext.delete($0) }

      let continuityInfo = try modelContext.fetch(FetchDescriptor<FeedContinuityInfo>())
      continuityInfo.forEach { modelContext.delete($0) }

      try modelContext.save()
      logger.info("Cleared all persisted feed data after account switch")
    } catch {
      logger.error("Failed to clear persisted feed data: \(error)")
    }
  }
}
