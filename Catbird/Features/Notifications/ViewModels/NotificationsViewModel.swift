import Foundation
import OSLog
import Observation
import OrderedCollections
import Petrel
import SwiftUI

// MARK: - Models and Enums

/// Defines notification types
enum NotificationType: String, CaseIterable {
  case like, repost, follow, followBack, mention, reply, quote, likeViaRepost, repostViaRepost, activitySubscription, starterpackJoined, verified, unverified, contactMatch, feedgenLike

  var icon: String {
    switch self {
    case .like: return "heart.fill"
    case .repost: return "arrow.2.squarepath"
    case .follow: return "person.fill.badge.plus"
    case .followBack: return "person.2.fill"
    case .mention: return "at"
    case .reply: return "arrowshape.turn.up.left.fill"
    case .quote: return "quote.bubble.fill"
    case .likeViaRepost: return "heart.fill"
    case .repostViaRepost: return "arrow.2.squarepath"
    case .activitySubscription: return "bell.badge.fill"
    case .starterpackJoined: return "person.2.badge.plus.fill"
    case .verified: return "checkmark.seal.fill"
    case .unverified: return "xmark.seal.fill"
    case .contactMatch: return "person.crop.circle.fill.badge.checkmark"
    case .feedgenLike: return "heart.fill"
    }
  }

  /// The hue of the type's mark. Cinnamon is left out: it is the color of a new notification.
  var hue: CatbirdHue {
    switch self {
    case .like, .likeViaRepost, .feedgenLike: .rosehip
    case .repost, .repostViaRepost: .laurel
    case .follow, .verified: .sky
    case .followBack, .contactMatch, .quote: .pond
    case .mention, .starterpackJoined: .thistle
    case .reply: .goldenrod
    case .activitySubscription: .mulberry
    case .unverified: .slate
    }
  }

  /// Determines if this notification type should be grouped
  var isGroupable: Bool {
    switch self {
    case .like, .repost, .follow, .followBack, .likeViaRepost, .repostViaRepost, .feedgenLike, .starterpackJoined:
      return true
    case .mention, .reply, .quote, .activitySubscription, .verified, .unverified, .contactMatch:
      return false
    }
  }
}

/// Represents a group of related notifications
struct GroupedNotification: Identifiable {
  // Add page number to make IDs unique across pages
  let id: String
  let type: NotificationType
  let notifications: [AppBskyNotificationListNotifications.Notification]
  let subjectPost: AppBskyFeedDefs.PostView?
  let parentPost: AppBskyFeedDefs.PostView? // For reply notifications - the post being replied to
  // Store the page this group belongs to
  let pageNumber: Int
  let relatedPostURIs: [ATProtocolURI]
  let reportedCount: Int?
  var displayCount: Int { max(notifications.count, reportedCount ?? 0) }
  /// Precomputed unread flag to avoid O(K) `.contains` scans during list diffing and rendering.
  let hasUnreadNotifications: Bool
  /// Precomputed content hash for O(1) fast-path rejection in `NotificationCard.==`.
  let contentFingerprint: Int

  init(
    id: String,
    type: NotificationType,
    notifications: [AppBskyNotificationListNotifications.Notification],
    subjectPost: AppBskyFeedDefs.PostView?,
    parentPost: AppBskyFeedDefs.PostView?,
    pageNumber: Int,
    relatedPostURIs: [ATProtocolURI] = [],
    reportedCount: Int? = nil
  ) {
    self.id = id
    self.type = type
    self.notifications = notifications
    self.subjectPost = subjectPost
    self.parentPost = parentPost
    self.pageNumber = pageNumber
    self.relatedPostURIs = relatedPostURIs
    self.reportedCount = reportedCount

    var unread = false
    var hasher = Hasher()
    hasher.combine(id)
    hasher.combine(type)
    hasher.combine(pageNumber)
    hasher.combine(relatedPostURIs)
    hasher.combine(reportedCount)
    hasher.combine(notifications.count)
    for n in notifications {
      if !n.isRead { unread = true }
      hasher.combine(n.cid)
      hasher.combine(n.isRead)
      hasher.combine(n.indexedAt)
      hasher.combine(n.author)
    }
    hasher.combine(subjectPost?.cid)
    hasher.combine(subjectPost?.viewer?.like)
    hasher.combine(subjectPost?.viewer?.repost)
    hasher.combine(parentPost?.cid)
    hasher.combine(parentPost?.viewer?.like)
    hasher.combine(parentPost?.viewer?.repost)
    self.hasUnreadNotifications = unread
    self.contentFingerprint = hasher.finalize()
  }

  var latestNotification: AppBskyNotificationListNotifications.Notification {
    notifications.first ?? notifications.max(by: { $0.indexedAt.date < $1.indexedAt.date })!
  }
}

struct IndexedGroupedNotification: Identifiable {
  let index: Int
  let group: GroupedNotification
  var id: String { group.id }
}

// MARK: - Thread-safe Post Cache Actor

private actor PostCacheActor {
  private var cache: [ATProtocolURI: (post: AppBskyFeedDefs.PostView, timestamp: Date)] = [:]
  private let expirationInterval: TimeInterval = 300 // 5 minutes
  
  func get(_ uri: ATProtocolURI) -> (post: AppBskyFeedDefs.PostView, timestamp: Date)? {
    return cache[uri]
  }
  
  func set(_ uri: ATProtocolURI, post: AppBskyFeedDefs.PostView, timestamp: Date) {
    cache[uri] = (post: post, timestamp: timestamp)
  }
  func setBatch(_ posts: [AppBskyFeedDefs.PostView], timestamp: Date) {
    for post in posts {
      cache[post.uri] = (post: post, timestamp: timestamp)
    }
  }
  
  func getCachedPosts(for uris: [ATProtocolURI], now: Date) -> [ATProtocolURI: AppBskyFeedDefs.PostView] {
    var result: [ATProtocolURI: AppBskyFeedDefs.PostView] = [:]
    for uri in uris {
      if let cached = cache[uri], now.timeIntervalSince(cached.timestamp) < expirationInterval {
        result[uri] = cached.post
      }
    }
    return result
  }
  
  func cleanup(now: Date) {
    cache = cache.filter { _, entry in
      now.timeIntervalSince(entry.timestamp) < expirationInterval
    }
  }
}

private actor FollowRecordCreatedAtCacheActor {
  private var cache: [ATProtocolURI: Date] = [:]

  func get(_ uri: ATProtocolURI) -> Date? {
    cache[uri]
  }

  func set(_ uri: ATProtocolURI, createdAt: Date) {
    cache[uri] = createdAt
  }
}

// MARK: - ViewModel

@MainActor @Observable final class NotificationsViewModel {
  // MARK: - Properties

  /// One page of `listNotifications`, as the client returns it. Injected by
  /// tests; production reads the client.
  typealias PageLoader =
    @Sendable (_ reasons: [String]?, _ cursor: String?) async throws
    -> (Int, AppBskyNotificationListNotifications.Output?)

  /// Batch fetcher for Catbird anti-spam actor labels. Injected by tests; production
  /// uses `CatbirdSpamLabelHydrator.shared`.
  typealias SpamLabelFetcher = @Sendable (_ dids: [String]) async -> [String: [ComAtprotoLabelDefs.Label]]

  /// How many visible groups a first load or refresh fills the screen with.
  static let minimumVisibleGroups = 5
  /// A row within this many of the end of the visible list requests the next page.
  static let pageLookahead = 5
  /// How many pages one load-more follows while every group they add is
  /// filtered, so a run of filtered pages cannot stall the list (the official
  /// app's notification query keeps paginating the same way, with a failsafe).
  static let autoPaginationPageLimit = 8

  /// The account's moderation policy. Groups it filters are not part of
  /// `groupedNotifications`, so pagination, the fill loop and the empty state
  /// all see the list the viewer sees. The view keeps it current.
  var moderationPolicy: ModerationPolicy {
    didSet {
      guard oldValue != moderationPolicy else { return }
      recomputeVisible()
    }
  }

  // Retain every fetched member so preference edits and rollback can restore hidden rows.
  var unfilteredGroupedNotifications: [GroupedNotification] = [] {
    didSet {
      recomputeVisible()
    }
  }
  private(set) var groupedNotifications: [GroupedNotification] = []
  private(set) var indexedGroupedNotifications: [IndexedGroupedNotification] = []
  /// Notifications folded out of the main inbox by Catbird's spam label / reply-cloak shield.
  private(set) var foldedSpamNotifications: [GroupedNotification] = []

  var foldedSpamCount: Int {
    foldedSpamNotifications.reduce(0) { $0 + $1.notifications.count }
  }

  /// Unique human-readable spam reason pills across all folded notifications.
  var foldedSpamReasonSummary: [String] {
    var seen = Set<String>()
    var summary: [String] = []
    for group in foldedSpamNotifications {
      for reason in foldedReasonTitles(for: group) where seen.insert(reason).inserted {
        summary.append(reason)
      }
    }
    return summary
  }

  /// Reason pill titles for one folded notification group.
  func foldedReasonTitles(for group: GroupedNotification) -> [String] {
    NotificationModeration.foldedReasonTitles(
      for: group,
      policy: moderationPolicy,
      preferences: notificationManager?.preferences ?? NotificationPreferences(),
      accountDID: notificationManager?.notificationAccountDID ?? moderationPolicy.accountDID
    )
  }

  private(set) var lastFetchDate: Date?

  var isStale: Bool {
    guard let lastFetchDate else { return true }
    return Date().timeIntervalSince(lastFetchDate) > 300
  }

  var hasLoadedOnce: Bool {
    lastFetchDate != nil || !unfilteredGroupedNotifications.isEmpty
  }

  private static let signposter = OSSignposter(subsystem: "blue.catbird.performance", category: "Notifications")

  func preferencesDidChange() {
    recomputeVisible()
  }

  private func recomputeVisible() {
    let policy = moderationPolicy
    let preferences = notificationManager?.preferences ?? NotificationPreferences()
    let accountDID = notificationManager?.notificationAccountDID ?? policy.accountDID
    let preferencePartition = NotificationListVisibilityPolicy.partitionGroups(
      unfilteredGroupedNotifications,
      preferences: preferences,
      accountDID: accountDID
    )
    let partitioned = NotificationModeration.partitionGroups(preferencePartition.visible, policy: policy)
    let visible =
      currentFilter == .followers
      ? Self.individualFollowers(partitioned.visible) : partitioned.visible
    groupedNotifications = visible
    foldedSpamNotifications = Self.mergeFoldedSpamGroups(
      preferencePartition.filteredSpam,
      partitioned.foldedSpam
    )
    var indexed: [IndexedGroupedNotification] = []
    indexed.reserveCapacity(visible.count)
    for (idx, group) in visible.enumerated() {
      indexed.append(IndexedGroupedNotification(index: idx, group: group))
    }
    indexedGroupedNotifications = indexed
    if Self.signposter.isEnabled {
      Self.signposter.emitEvent("GroupProjection", "count: \(visible.count)")
    }
  }

  /// Some hosts still send one group for multiple follows in the followers feed.
  /// Give each visible person one row, including on legacy fallback pages.
  private static func individualFollowers(_ groups: [GroupedNotification]) -> [GroupedNotification] {
    var seen = Set<DID>()
    var rows: [GroupedNotification] = []
    for group in groups where group.type == .follow || group.type == .followBack {
      for member in group.notifications where seen.insert(member.author.did).inserted {
        rows.append(
          GroupedNotification(
            id: "follower:\(member.author.did.didString())", type: group.type, notifications: [member],
            subjectPost: nil, parentPost: nil, pageNumber: group.pageNumber))
      }
    }
    return rows
  }

  private static func mergeFoldedSpamGroups(
    _ preferenceFiltered: [GroupedNotification],
    _ moderationFolded: [GroupedNotification]
  ) -> [GroupedNotification] {
    guard !preferenceFiltered.isEmpty else { return moderationFolded }
    guard !moderationFolded.isEmpty else { return preferenceFiltered }
    var seen = Set<String>()
    let combined = (preferenceFiltered + moderationFolded).filter { seen.insert($0.id).inserted }
    return combined.sorted { lhs, rhs in
      if lhs.pageNumber != rhs.pageNumber {
        return lhs.pageNumber < rhs.pageNumber
      }
      return lhs.latestNotification.indexedAt.date > rhs.latestNotification.indexedAt.date
    }
  }
  private(set) var isLoading = false
  private(set) var isRefreshing = false
  private(set) var isLoadingMore = false
  private(set) var hasMoreNotifications = false
  private(set) var error: Error?
  /// Set when loading the next page fails; the loaded list stays on screen.
  private(set) var paginationError: Error?

  /// Bumped when the filter changes so responses for the previous filter are discarded.
  var fetchGeneration = 0

  typealias GroupedPageLoader =
    @Sendable (_ feed: String, _ cursor: String?) async throws
    -> (Int, AppBskyNotificationGetGroupedNotifications.Output?)

  let useClassicNotifications: Bool
  let accountDID: String
  @ObservationIgnored private let groupedPageLoader: GroupedPageLoader?
  private(set) var usingLegacyEndpoint = false
  // Only one filter's pages are retained. Changing filters discards the entire chain.
  private var cursor: String?
  private var page = 0
  private var emptyGroupPages = 0
  private var visitedCursors = Set<String>()
  private var sessionSeenAt: Date?

  // Thread-safe post cache using actor
  private let postCache = PostCacheActor()
  private let followRecordCreatedAtCache = FollowRecordCreatedAtCacheActor()

  let client: ATProtoClient?
  @ObservationIgnored private let notificationManager: NotificationManager?
  @ObservationIgnored let pageLoader: PageLoader?
  @ObservationIgnored let spamLabelFetcher: SpamLabelFetcher?
  @ObservationIgnored var spamHydrationTasks: [UUID: Task<Void, Never>] = [:]
  private let logger = Logger(subsystem: "blue.catbird", category: "NotificationsViewModel")

  enum NotificationFilter: String, CaseIterable {
    case all
    case following = "people-i-follow"
    case mentions = "conversations"
    case followers
    case activity

    var reasonFilters: [String]? {
      switch self {
      case .all, .following: nil
      case .mentions: ["mention", "reply", "quote"]
      case .followers: ["follow"]
      case .activity: ["subscribed-post"]
      }
    }

    var title: LocalizedStringKey {
      switch self {
      case .all: "All"
      case .following: "People I follow"
      case .mentions: "Replies"
      case .followers: "Follows"
      case .activity: "Post alerts"
      }
    }
  }

  // Add a new property to track the current filter
  private(set) var currentFilter: NotificationFilter = .all

  // MARK: - Initialization

  init(
    client: ATProtoClient?,
    notificationManager: NotificationManager? = nil,
    moderationPolicy: ModerationPolicy = .failClosed,
    pageLoader: PageLoader? = nil,
    spamLabelFetcher: SpamLabelFetcher? = nil,
    useClassicNotifications: Bool = true,
    accountDID: String? = nil,
    groupedPageLoader: GroupedPageLoader? = nil
  ) {
    self.client = client
    self.notificationManager = notificationManager
    self.moderationPolicy = moderationPolicy
    self.pageLoader = pageLoader
    self.spamLabelFetcher = spamLabelFetcher
    self.useClassicNotifications = useClassicNotifications
    self.accountDID = accountDID ?? notificationManager?.notificationAccountDID ?? moderationPolicy.accountDID ?? ""
    self.groupedPageLoader = groupedPageLoader ?? client.map(Self.groupedClientPageLoader)
  }

  isolated deinit {
    cancelSpamHydrationTasks()
  }

  // MARK: - Public Methods

  /// Loads initial notifications
  func loadNotifications() async {
    guard !isLoading, !Task.isCancelled else { return }

    fetchGeneration += 1
    cancelSpamHydrationTasks()
    let generation = fetchGeneration
    isLoading = true
    error = nil

    await fetchNotifications(resetCursor: true)
    guard generation == fetchGeneration else { return }
    await ensureEnoughNotifications()
    if generation == fetchGeneration { isLoading = false }
  }

  /// Refreshes the notification list.
  /// - Parameter force: Start a new refresh even if one is running (used when the filter changes).
  func refreshNotifications(force: Bool = false) async {
    guard force || !isRefreshing, !Task.isCancelled else { return }

    fetchGeneration += 1
    cancelSpamHydrationTasks()
    let generation = fetchGeneration
    isLoading = false
    isLoadingMore = false
    isRefreshing = true
    error = nil
    paginationError = nil

    // Clean up cache on refresh
    await cleanupCache()
    guard generation == fetchGeneration else { return }

    await fetchNotifications(resetCursor: true)
    guard generation == fetchGeneration else { return }
    await ensureEnoughNotifications()

    // A newer forced refresh owns the refreshing state.
    if generation == fetchGeneration {
      isRefreshing = false
    }
  }

  /// Loads more notifications (pagination). The next page is followed by
  /// further pages while the visible list has not grown, up to
  /// `autoPaginationPageLimit`, so pages whose groups the preferences or the
  /// moderation policy filter entirely never leave the list waiting.
  func loadMoreNotifications() async {
    guard !isLoading, !isRefreshing, !isLoadingMore, hasMoreNotifications, cursor != nil, !Task.isCancelled else {
      return
    }

    let generation = fetchGeneration
    isLoadingMore = true
    paginationError = nil

    await fetchPages(untilVisibleCount: groupedNotifications.count + 1, pageLimit: Self.autoPaginationPageLimit)

    if generation == fetchGeneration { isLoadingMore = false }
  }

  /// Whether showing the row at `index` of `groupedNotifications` should
  /// request the next page: it is within `pageLookahead` of the end of the
  /// visible list. Filtered groups are not in that list, so they cannot push
  /// the trigger out of reach.
  func shouldLoadMore(afterShowingIndex index: Int) -> Bool {
    let thresholdIndex = max(0, groupedNotifications.count - Self.pageLookahead)
    return index >= thresholdIndex && hasMoreNotifications && !isLoadingMore && paginationError == nil
  }

  /// Makes sure we have enough notifications to fill the screen
  private func ensureEnoughNotifications() async {
    guard !isLoadingMore else { return }
    let generation = fetchGeneration
    isLoadingMore = true
    // Empty/filtered pages must not keep the loading state alive indefinitely.
    await fetchPages(untilVisibleCount: Self.minimumVisibleGroups, pageLimit: useClassicNotifications ? 3 : 4)
    if generation == fetchGeneration { isLoadingMore = false }
  }

  /// Fetches next pages until the visible list holds `wanted` groups, the
  /// pages run out, a page fails, or `pageLimit` pages were fetched.
  private func fetchPages(untilVisibleCount wanted: Int, pageLimit: Int) async {
    let generation = fetchGeneration
    var remainingPages = pageLimit
    while groupedNotifications.count < wanted, hasMoreNotifications, generation == fetchGeneration,
      error == nil, paginationError == nil, remainingPages > 0, !Task.isCancelled {
      let previousCursor = cursor
      guard previousCursor != nil else { break }
      await fetchNotifications(resetCursor: false)
      remainingPages -= 1
      guard cursor != previousCursor else { break }
    }
  }

  /// Marks notifications as seen
  func markNotificationsAsSeen(force: Bool = false) async throws {
    guard !Task.isCancelled, useClassicNotifications || (hasLoadedOnce && error == nil) else { return }
    guard let client = client else {
      logger.error("Client is nil in markNotificationsAsSeen")
      return
    }

    if !force {
      let hasUnreadInList = groupedNotifications.contains { $0.hasUnreadNotifications }
      let unreadCount = notificationManager?.unreadCount ?? 0
      guard hasUnreadInList || unreadCount > 0 else {
        // Nothing to mark on the server, but still clear the app badge: a push
        // can set it while the app is suspended after everything was read on
        // another device, and unreadCount is already 0 then.
        notificationManager?.updateUnreadCountAfterSeen()
        return
      }
    }

    do {
      _ = try await client.app.bsky.notification.updateSeen(
        input: .init(seenAt: ATProtocolDate(date: Date()))
      )
      logger.info("Successfully marked notifications as seen")

      // Tell the notification manager to update badge count
      NotificationCenter.default.post(
        name: NSNotification.Name("NotificationsMarkedAsSeen"), object: nil)
    } catch {
      logger.error("Failed to mark notifications as seen: \(error.localizedDescription)")
      throw error
    }
  }

  /// Sets the filter and refreshes notifications
  func setFilter(_ filter: NotificationFilter) async {
    guard filter != currentFilter, !Task.isCancelled,
      !useClassicNotifications || filter == .all || filter == .mentions
    else { return }

    fetchGeneration += 1
    cancelSpamHydrationTasks()
    currentFilter = filter
    cursor = nil
    page = 0
    lastFetchDate = nil
    // Cached groups belong to the prior reason filter and cursor chain.
    unfilteredGroupedNotifications = []
    hasMoreNotifications = false
    await refreshNotifications(force: true)
  }
  
  /// Clears the current error state
  func clearError() {
    error = nil
    paginationError = nil
  }

  // MARK: - Private Methods

  /// Clears expired entries from the post cache
  private func cleanupCache() async {
    let now = Date()
    await postCache.cleanup(now: now)
  }

  /// Fetches notifications from the API
  private func fetchNotifications(resetCursor: Bool) async {
    guard !Task.isCancelled else { return }
    let filter = currentFilter
    let generation = fetchGeneration
    let requestedCursor = resetCursor ? nil : cursor
    let nextPage = resetCursor ? 0 : page + 1
    do {
      let result = try await loadTimelinePage(filter, cursor: requestedCursor, page: nextPage)
      try Task.checkCancellation()
      guard generation == fetchGeneration, filter == currentFilter else { return }
      if resetCursor {
        emptyGroupPages = 0
        visitedCursors.removeAll()
        usingLegacyEndpoint = result.legacy
        if sessionSeenAt == nil || filter == .all { sessionSeenAt = result.seenAt }
        unfilteredGroupedNotifications = result.groups
      } else {
        let loaded = Set(unfilteredGroupedNotifications.map(\.id))
        unfilteredGroupedNotifications.append(contentsOf: result.groups.filter { !loaded.contains($0.id) })
      }
      page = nextPage
      emptyGroupPages = result.groups.isEmpty ? emptyGroupPages + 1 : 0
      cursor = result.cursor.flatMap {
        guard !$0.isEmpty, visitedCursors.insert($0).inserted,
          result.legacy || emptyGroupPages < 5
        else { return nil }
        return $0
      }
      lastFetchDate = Date()
      hasMoreNotifications = cursor != nil
      scheduleBackgroundSpamHydration(for: result.missingSpamLabelDIDs, generation: generation, filter: filter)
    } catch {
      guard !Task.isCancelled, !error.isCancellation else { return }
      logger.error("Error fetching notifications: \(error.localizedDescription)")
      await recordFetchError(error, resetCursor: resetCursor, generation: generation, filter: filter)
    }
  }

  /// The production page loader: one `listNotifications` call on the client.
  private nonisolated static func clientPageLoader(_ client: ATProtoClient) -> PageLoader {
    { reasons, cursor in
      // Use the filter reasons when creating parameters
      let params = AppBskyNotificationListNotifications.Parameters(
        reasons: reasons,
        limit: 50,  // Increased from 30 to batch more notifications
        cursor: cursor
      )
      return try await NotificationPreferencesService.listSocialNotifications(client, input: params)
    }
  }

  private func recordFetchError(
    _ error: Error,
    resetCursor: Bool,
    generation: Int,
    filter: NotificationFilter
  ) async {
    let message =
      UserFacingError.message(
        for: error,
        action: String(
          localized: "load notifications",
          comment: "Action phrase interpolated into an error message when loading notifications fails"
        )
      )
      ?? String(
        localized: "Couldn’t load notifications. Try again.",
        comment: "Fallback error message when loading notifications fails"
      )
    let failure = NSError(
      domain: "NotificationsError", code: (error as NSError).code,
      userInfo: [NSLocalizedDescriptionKey: message])
    await MainActor.run {
      guard generation == self.fetchGeneration, filter == self.currentFilter else { return }
      self.recordFailure(failure, resetCursor: resetCursor)
    }
  }

  /// Refresh failures go to `error`; next-page failures go to `paginationError` and keep the cursor.
  private func recordFailure(_ failure: Error, resetCursor: Bool) {
    if resetCursor {
      error = failure
    } else {
      paginationError = failure
    }
  }

  private struct TimelinePage {
    let groups: [GroupedNotification]
    let cursor: String?
    let legacy: Bool
    var seenAt: Date?
    var missingSpamLabelDIDs: [String] = []
  }

  private nonisolated static func groupedClientPageLoader(_ client: ATProtoClient) -> GroupedPageLoader {
    { feed, cursor in
      let configured = await client.configuredLabelers()
      let labelers = NotificationPreferencesService.notificationLabelers(configured)
      return try await NetworkService.withCallOptions(.init(acceptLabelers: labelers)) {
        try await client.app.bsky.notification.getGroupedNotifications(
          input: .init(feed: feed, limit: 30, cursor: cursor))
      }
    }
  }

  private func loadTimelinePage(
    _ filter: NotificationFilter, cursor: String?, page: Int
  ) async throws -> TimelinePage {
    if !useClassicNotifications, !usingLegacyEndpoint, let groupedPageLoader {
      do {
        let (code, output) = try await groupedPageLoader(filter.rawValue, cursor)
        try Task.checkCancellation()
        guard code == 200, let output else {
          if code == 200 { throw URLError(.cannotDecodeContentData) }
          throw ATProtoXRPCError(error: "GroupedNotificationsUnavailable", statusCode: code)
        }
        let resolved = GroupedNotificationPage(output, viewer: accountDID)
        let cached = await lookupCachedSpamLabels(for: resolved.authorDIDs)
        let seenAt = (page == 0 && filter == .all ? nil : sessionSeenAt) ?? output.seenAt?.date
        let rows = resolved.resolve(page: page, labels: cached.labelsByDID, seenAt: seenAt)
        return TimelinePage(
          groups: rows,
          cursor: output.cursor,
          legacy: false,
          seenAt: seenAt,
          missingSpamLabelDIDs: cached.missingDIDs
        )
      } catch {
        // An unsupported or incompatible endpoint can fall back at a page boundary.
        // Never replay a grouped cursor on listNotifications or mask an auth or transport failure.
        let status = (error as? ATProtoXRPCError)?.statusCode ?? 0
        let incompatible =
          error is XRPCResponseDecodingError || error is DecodingError
          || (error as? URLError)?.code == .cannotDecodeContentData
        guard cursor == nil, !Task.isCancelled, incompatible || [400, 404, 405, 410, 501].contains(status)
        else { throw error }
      }
    }

    guard let loadPage = pageLoader ?? client.map(Self.clientPageLoader) else { throw URLError(.badServerResponse) }
    let (code, output) = try await loadPage(filter.reasonFilters, cursor)
    try Task.checkCancellation()
    guard code == 200, let output else { throw ATProtoXRPCError(error: "NotificationsUnavailable", statusCode: code) }
    let items = output.notifications.filter {
      $0.reason != "contact-match" && (filter != .following || $0.author.viewer?.following != nil)
    }
    let (groups, missingDIDs) = await groupNotificationsWithCache(items, pageNumber: page)
    return TimelinePage(
      groups: groups,
      cursor: output.cursor,
      legacy: true,
      missingSpamLabelDIDs: missingDIDs
    )
  }

  /// Groups notifications based on type and subject
  func groupNotifications(
    _ notifications: [AppBskyNotificationListNotifications.Notification],
    pageNumber: Int
  ) async -> [GroupedNotification] {
    await groupNotificationsWithCache(notifications, pageNumber: pageNumber).groups
  }

  private func groupNotificationsWithCache(
    _ notifications: [AppBskyNotificationListNotifications.Notification],
    pageNumber: Int
  ) async -> (groups: [GroupedNotification], missingSpamLabelDIDs: [String]) {

    // Collect URIs to fetch for post subjects and parent posts
    var urisToFetch = Set<ATProtocolURI>()

    for notification in notifications {
      switch notification.reason {
      case "like":
        if let reasonSubject = notification.reasonSubject,
           !reasonSubject.uriString().contains("app.bsky.feed.generator") {
          urisToFetch.insert(reasonSubject)
        }
      case "repost":
        if let reasonSubject = notification.reasonSubject {
          urisToFetch.insert(reasonSubject)
        }
      case "like-via-repost", "repost-via-repost":
        // For via repost notifications, the original post URI is directly in record.subject.uri
        if let likeRecord = notification.record.decoded(AppBskyFeedLike.self) {
          urisToFetch.insert(likeRecord.subject.uri)
        } else if let repostRecord = notification.record.decoded(AppBskyFeedRepost.self) {
          urisToFetch.insert(repostRecord.subject.uri)
        }
      case "reply":
        urisToFetch.insert(notification.uri)
        // Extract parent URI directly from the reply record
        if let feedPost = notification.record.decoded(AppBskyFeedPost.self),
           let replyRef = feedPost.reply {
          urisToFetch.insert(replyRef.parent.uri)
        }
      case "mention", "quote", "subscribed-post":
        urisToFetch.insert(notification.uri)
      default:
        break
      }
    }

    // Fetch posts, viewer follow records, and cached Catbird spam labels concurrently
    let urisSnapshot = Array(urisToFetch)
    let authorDIDs = notifications.map { $0.author.did.didString() }
    async let fetchedPostsTask = fetchPosts(uris: urisSnapshot)
    async let viewerFollowCreatedAtTask = fetchViewerFollowCreatedAtByURI(for: notifications)
    async let cachedSpamTask = lookupCachedSpamLabels(for: authorDIDs)
    var fetchedPosts = await fetchedPostsTask
    let viewerFollowCreatedAtByURI = await viewerFollowCreatedAtTask
    let cachedSpam = await cachedSpamTask
    let spamLabelsByDID = cachedSpam.labelsByDID

    // Fallback: check if any reply parent was not decoded from notification.record
    var missingParentUris = Set<ATProtocolURI>()
    for notification in notifications where notification.reason == "reply" {
      if let replyPost = fetchedPosts[notification.uri],
         let feedPost = replyPost.record.decoded(AppBskyFeedPost.self),
         let replyRef = feedPost.reply,
         fetchedPosts[replyRef.parent.uri] == nil {
        missingParentUris.insert(replyRef.parent.uri)
      }
    }
    if !missingParentUris.isEmpty {
      let missingParents = await fetchPosts(uris: Array(missingParentUris))
      for (uri, post) in missingParents {
        fetchedPosts[uri] = post
      }
    }

    let hydratedNotifications: [AppBskyNotificationListNotifications.Notification]
    if !spamLabelsByDID.isEmpty {
      hydratedNotifications = CatbirdSpamLabelHydrator.hydrateNotifications(
        notifications,
        labelsByDID: spamLabelsByDID
      )
      for (uri, post) in fetchedPosts {
        fetchedPosts[uri] = CatbirdSpamLabelHydrator.hydratePost(post, labelsByDID: spamLabelsByDID)
      }
    } else {
      hydratedNotifications = notifications
    }

    let groups = await makeGroups(
      hydratedNotifications, pageNumber: pageNumber,
      fetchedPosts: fetchedPosts, viewerFollowCreatedAtByURI: viewerFollowCreatedAtByURI
    )
    return (groups: groups, missingSpamLabelDIDs: cachedSpam.missingDIDs)
  }

  @concurrent
  private nonisolated func makeGroups(
    _ notifications: [AppBskyNotificationListNotifications.Notification],
    pageNumber: Int,
    fetchedPosts: [ATProtocolURI: AppBskyFeedDefs.PostView],
    viewerFollowCreatedAtByURI: [ATProtocolURI: Date]
  ) async -> [GroupedNotification] {
    // Sort raw notifications newest-first so grouping anchors are the newest notifications
    let sortedRawNotifications = notifications.sorted {
      $0.indexedAt.date > $1.indexedAt.date
    }

    struct GroupBucket {
      let key: String
      let type: NotificationType
      var items: [AppBskyNotificationListNotifications.Notification]
    }

    var orderedBuckets: [GroupBucket] = []
    orderedBuckets.reserveCapacity(min(sortedRawNotifications.count, 128))
    var bucketIndexByKey: [String: Int] = [:]
    bucketIndexByKey.reserveCapacity(min(sortedRawNotifications.count, 128))
    var activityGroupAnchors: [String: (bucketIndex: Int, anchorDate: Date)] = [:]

    for notification in sortedRawNotifications {
      guard let type = mapReasonToNotificationType(
        notification.reason,
        notification: notification,
        viewerFollowCreatedAtByURI: viewerFollowCreatedAtByURI
      ) else { continue }

      if type == .activitySubscription {
        let subjectKey = notification.reasonSubject?.uriString() ?? notification.author.did.didString()
        let notifDate = notification.indexedAt.date
        // Each new anchor is older than the previous one. If this item is outside
        // the most recent bucket's window, it is too old for all previous buckets.
        if let anchor = activityGroupAnchors[subjectKey],
           anchor.anchorDate.timeIntervalSince(notifDate) <= 48 * 3600 {
          orderedBuckets[anchor.bucketIndex].items.append(notification)
        } else {
          let newKey = "activitySubscription_\(subjectKey)_\(notification.uri.uriString())"
          let bucketIdx = orderedBuckets.count
          orderedBuckets.append(GroupBucket(key: newKey, type: type, items: [notification]))
          activityGroupAnchors[subjectKey] = (bucketIndex: bucketIdx, anchorDate: notifDate)
        }
      } else if type.isGroupable {
        let key: String
        switch type {
        case .like, .repost, .feedgenLike:
          key = "\(type.rawValue)_\(notification.reasonSubject?.uriString() ?? "")"
        case .likeViaRepost, .repostViaRepost:
          key = "\(type.rawValue)_\(Self.viaRepostGroupingSubject(for: notification))"
        case .starterpackJoined:
          key = "\(type.rawValue)_\(notification.reasonSubject?.uriString() ?? "")"
        case .follow:
          key = notification.reason
        case .followBack:
          key = "followBack"
        default:
          key = "\(notification.reason)_\(notification.uri.uriString())_\(notification.cid)"
        }

        if let bucketIdx = bucketIndexByKey[key] {
          orderedBuckets[bucketIdx].items.append(notification)
        } else {
          let bucketIdx = orderedBuckets.count
          bucketIndexByKey[key] = bucketIdx
          orderedBuckets.append(GroupBucket(key: key, type: type, items: [notification]))
        }
      } else {
        // Non-groupable (mention, reply, quote, verified, unverified, contactMatch)
        let uniqueKey = "\(notification.reason)_\(notification.uri.uriString())_\(notification.cid)"
        guard bucketIndexByKey[uniqueKey] == nil else { continue }
        bucketIndexByKey[uniqueKey] = orderedBuckets.count
        orderedBuckets.append(GroupBucket(key: uniqueKey, type: type, items: [notification]))
      }
    }

    // Because `sortedRawNotifications` is sorted newest-first, both `orderedBuckets`
    // (by first-seen newest item) and each `bucket.items` are already in descending
    // `indexedAt.date` order without re-sorting or re-classifying.
    var newGroups: [GroupedNotification] = []
    newGroups.reserveCapacity(orderedBuckets.count)

    for bucket in orderedBuckets {
      guard let firstNotification = bucket.items.first else { continue }
      let type = bucket.type

      var subjectPost: AppBskyFeedDefs.PostView?
      var parentPost: AppBskyFeedDefs.PostView?

      switch type {
      case .like, .repost:
        if let reasonSubject = firstNotification.reasonSubject {
          subjectPost = fetchedPosts[reasonSubject]
        }
      case .likeViaRepost, .repostViaRepost:
        if let likeRecord = firstNotification.record.decoded(AppBskyFeedLike.self) {
          subjectPost = fetchedPosts[likeRecord.subject.uri]
        } else if let repostRecord = firstNotification.record.decoded(AppBskyFeedRepost.self) {
          subjectPost = fetchedPosts[repostRecord.subject.uri]
        }
      case .reply, .mention, .quote:
        subjectPost = fetchedPosts[firstNotification.uri]
        if type == .reply, let replyPost = subjectPost,
           let feedPost = replyPost.record.decoded(AppBskyFeedPost.self),
           let replyRef = feedPost.reply {
          parentPost = fetchedPosts[replyRef.parent.uri]
        }
      case .follow, .followBack, .starterpackJoined, .verified, .unverified, .contactMatch, .feedgenLike:
        break
      case .activitySubscription:
        subjectPost = fetchedPosts[firstNotification.uri]
      }

      let uniqueId = "\(bucket.key)_page\(pageNumber)_\(firstNotification.indexedAt)"
      newGroups.append(
        GroupedNotification(
          id: uniqueId,
          type: type,
          notifications: bucket.items,
          subjectPost: subjectPost,
          parentPost: parentPost,
          pageNumber: pageNumber
        )
      )
    }

    return newGroups
  }

  /// Match the hydrated original post, even when the server omits reasonSubject.
  nonisolated static func viaRepostGroupingSubject(
    for notification: AppBskyNotificationListNotifications.Notification
  ) -> String {
    if let record = notification.record.erasedValue {
      if let like = record as? AppBskyFeedLike {
        return like.subject.uri.uriString()
      }
      if let repost = record as? AppBskyFeedRepost {
        return repost.subject.uri.uriString()
      }
    }
    return notification.reasonSubject?.uriString()
      ?? "\(notification.uri.uriString())_\(notification.cid)"
  }

  nonisolated static func classifyFollowNotification(
    inboundFollowCreatedAt: Date?,
    viewerFollowCreatedAt: Date?
  ) -> NotificationType {
    guard let inboundFollowCreatedAt, let viewerFollowCreatedAt else {
      return .follow
    }

    return viewerFollowCreatedAt < inboundFollowCreatedAt ? .followBack : .follow
  }

  /// Maps API reason strings to our NotificationType enum
  nonisolated func mapReasonToNotificationType(
    _ reason: String,
    notification: AppBskyNotificationListNotifications.Notification,
    viewerFollowCreatedAtByURI: [ATProtocolURI: Date] = [:]
  ) -> NotificationType? {
    switch reason {
    case "like":
      if let reasonSubject = notification.reasonSubject,
         reasonSubject.collection == "app.bsky.feed.generator" || reasonSubject.uriString().contains("app.bsky.feed.generator") {
        return .feedgenLike
      }
      return .like
    case "repost": return .repost
    case "follow":
      return Self.classifyFollowNotification(
        inboundFollowCreatedAt: Self.followRecordCreatedAt(in: notification),
        viewerFollowCreatedAt: notification.author.viewer?.following.flatMap {
          viewerFollowCreatedAtByURI[$0]
        }
      )
    case "mention": return .mention
    case "reply": return .reply
    case "quote": return .quote
    case "like-via-repost": return .likeViaRepost
    case "repost-via-repost": return .repostViaRepost
    case "subscribed-post": return .activitySubscription
    case "starterpack-joined": return .starterpackJoined
    case "verified": return .verified
    case "unverified": return .unverified
    case "contact-match": return .contactMatch
    default: return nil
    }
  }
  private nonisolated static func followRecordCreatedAt(
    in notification: AppBskyNotificationListNotifications.Notification
  ) -> Date? {
    guard let follow = notification.record.decoded(AppBskyGraphFollow.self) else {
      return nil
    }

    return follow.createdAt.date
  }

  private func fetchViewerFollowCreatedAtByURI(
    for notifications: [AppBskyNotificationListNotifications.Notification]
  ) async -> [ATProtocolURI: Date] {
    guard let client = client else { return [:] }

    let followRecordURIs = Set(notifications.compactMap { notification -> ATProtocolURI? in
      guard notification.reason == "follow",
            Self.followRecordCreatedAt(in: notification) != nil else {
        return nil
      }
      return notification.author.viewer?.following
    })

    guard !followRecordURIs.isEmpty else {
      return [:]
    }

    var createdAtByURI: [ATProtocolURI: Date] = [:]

    for uri in followRecordURIs {
      if let cachedDate = await followRecordCreatedAtCache.get(uri) {
        createdAtByURI[uri] = cachedDate
        continue
      }
      guard let recordKey = uri.recordKey else {
        logger.warning("Skipping viewer follow record without rkey: \(uri.uriString())")
        continue
      }

      // Fast path: parse creation timestamp directly from the TID record key without network calls
      if let tid = try? TID(tidString: recordKey) {
        let createdAt = tid.date
        await followRecordCreatedAtCache.set(uri, createdAt: createdAt)
        createdAtByURI[uri] = createdAt
        continue
      }
      do {
        let params = ComAtprotoRepoGetRecord.Parameters(
          repo: try ATIdentifier(string: uri.authority),
          collection: AppBskyGraphFollow.typeNSID,
          rkey: try RecordKey(keyString: recordKey)
        )

        let (responseCode, output) = try await client.com.atproto.repo.getRecord(input: params)

        guard (200...299).contains(responseCode), let output = output else {
          logger.warning(
            "Failed to fetch viewer follow record \(uri.uriString()); response=\(responseCode)"
          )
          continue
        }

        guard let followRecord = output.value.decoded(AppBskyGraphFollow.self) else {
          logger.warning("Viewer follow record was not app.bsky.graph.follow: \(uri.uriString())")
          continue
        }

        let createdAt = followRecord.createdAt.date
        await followRecordCreatedAtCache.set(uri, createdAt: createdAt)
        createdAtByURI[uri] = createdAt
      } catch {
        logger.warning(
          "Error fetching viewer follow record \(uri.uriString()): \(error.localizedDescription)"
        )
      }
    }

    return createdAtByURI
  }

  /// Fetches multiple posts by their URIs, using cache when possible and batching requests in groups of 25
  private func fetchPosts(uris: [ATProtocolURI]) async -> [ATProtocolURI: AppBskyFeedDefs.PostView] {
    guard !uris.isEmpty, let client = client else { return [:] }

    // Get cached posts in a thread-safe way
    let now = Date()
    let cachedPosts = await postCache.getCachedPosts(for: uris, now: now)

    // Only fetch URIs that aren't in the cache or expired
    let urisToFetch = uris.filter { uri in
      cachedPosts[uri] == nil
    }

    // If all posts are in cache, return them immediately
    if urisToFetch.isEmpty {
      return cachedPosts
    }

    // Deduplicate URIs to avoid sending the same URI multiple times
    let uniqueUrisToFetch = Array(Set(urisToFetch))

    // Split URIs into batches of 25 (API limit)
    let batchSize = 25
    let batches = stride(from: 0, to: uniqueUrisToFetch.count, by: batchSize).map {
      Array(uniqueUrisToFetch[$0..<min($0 + batchSize, uniqueUrisToFetch.count)])
    }

    // Process batches concurrently with TaskGroup
    let fetchedBatchPosts: [[AppBskyFeedDefs.PostView]] = await withTaskGroup(
      of: [AppBskyFeedDefs.PostView].self,
      returning: [[AppBskyFeedDefs.PostView]].self
    ) { group in
      for batch in batches {
        group.addTask {
          do {
            let params = AppBskyFeedGetPosts.Parameters(uris: batch)
            let (responseCode, output) = try await client.app.bsky.feed.getPosts(input: params)

            guard responseCode == 200, let posts = output?.posts else {
              return []
            }
            return posts
          } catch {
            return []
          }
        }
      }

      var results: [[AppBskyFeedDefs.PostView]] = []
      for await batchPosts in group {
        results.append(batchPosts)
      }
      return results
    }

    let allFetchedPosts = fetchedBatchPosts.flatMap { $0 }
    let fetchTime = Date()
    if !allFetchedPosts.isEmpty {
      await postCache.setBatch(allFetchedPosts, timestamp: fetchTime)
    }
    // Combine cached and newly fetched posts
    var result = cachedPosts
    for post in allFetchedPosts {
      result[post.uri] = post
    }

    return result
  }
}
