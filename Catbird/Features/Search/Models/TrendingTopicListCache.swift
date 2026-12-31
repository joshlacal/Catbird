import Foundation
import Petrel

/// Per-account trend and trending-video lists shared by Search and the timeline interstitial, with at
/// most one request per account and list in flight.
///
/// Global trends are also kept on disk (`TrendingTopicsDiskCache`) so the next launch paints them at once.
/// A list counts as fresh, and skips the network, only when it was fetched within `freshAge` and after
/// the last invalidation; anything older is shown while a refresh runs. That includes every list read
/// back from disk in a new process, so a mute, block or label applied elsewhere is picked up by the
/// refresh instead of waiting out the fresh window.
@MainActor
final class TrendingTopicListCache {
  typealias Trend = AppBskyUnspeccedDefs.TrendView
  typealias ClusterTrend = ClusterTrendItem
  typealias Video = AppBskyFeedDefs.FeedViewPost

  /// How long a list fetched in this session skips the network.
  static let freshAge: TimeInterval = 10 * 60

  struct CachedTrends: Equatable {
    let trends: [Trend]
    let fetchedAt: Date
    let version: UInt64
    let isFresh: Bool
  }

  struct CachedClusterTrends: Equatable {
    let trends: [ClusterTrend]
    let fetchedAt: Date
    let version: UInt64
    let isFresh: Bool
  }

  struct CachedVideos: Equatable {
    let videos: [Video]
    let fetchedAt: Date
    let version: UInt64
    let isFresh: Bool
  }

  private struct Cached<Value> {
    let value: [Value]
    let fetchedAt: Date
    let version: UInt64
  }

  private struct InFlight<Value: Sendable> {
    let id: UUID
    let task: Task<[Value], Error>
  }

  private struct ListObserver {
    weak var owner: AnyObject?
    let handler: @MainActor (String) -> Void
  }

  private let disk: TrendingTopicsDiskCache
  private let now: () -> Date
  private var trends: [String: Cached<Trend>] = [:]
  private var clusterTrends: [String: Cached<ClusterTrend>] = [:]
  private var withdrawnTrendIDs: [String: Set<String>] = [:]
  private var clusterExpirations: [String: Task<Void, Never>] = [:]
  private var videos: [String: Cached<Video>] = [:]
  private var trendsInFlight: [String: InFlight<Trend>] = [:]
  private var clusterTrendsInFlight: [String: InFlight<ClusterTrend>] = [:]
  private var videosInFlight: [String: InFlight<Video>] = [:]
  private var listObservers: [UUID: ListObserver] = [:]
  private var nextVersion: UInt64 = 0
  /// Incremented on every invalidation (suspension, graph change, labeler change).
  private(set) var invalidationVersion: UInt64 = 0
  /// Incremented only on hard invalidations that wipe disk as well (graph or labeler changes).
  private(set) var hardInvalidationVersion: UInt64 = 0
  /// Lists fetched before this instant are never fresh.
  private var trustedSince: Date
  /// False while the account is suspended for a switch, when the shared client may already carry
  /// another account's credentials: no request starts then, and no answer that arrives then is stored.
  /// `AppState` points this at its own suspension state.
  var admitsRequests: @MainActor () -> Bool = { true }

  /// Replace any previews built from the previous list before notifying readers.
  var onClusterTrendsReplaced: (@MainActor ([ClusterTrend]) -> Void)?

  /// A graph or labeler change also invalidates external copies such as the widget.
  var onHardInvalidation: (@MainActor () -> Void)?

  init(disk: TrendingTopicsDiskCache = TrendingTopicsDiskCache(), now: @escaping () -> Date = Date.init) {
    self.disk = disk
    self.now = now
    trustedSince = now()
  }

  // MARK: Observation

  /// Notify readers when a list is stored or community trends are withdrawn.
  @discardableResult
  func addObserver(owner: AnyObject, handler: @escaping @MainActor (String) -> Void) -> UUID {
    let id = UUID()
    listObservers[id] = ListObserver(owner: owner, handler: handler)
    return id
  }

  func removeObserver(_ id: UUID) {
    listObservers.removeValue(forKey: id)
  }

  // MARK: Trends

  /// This account's trends from memory, else from disk (up to `TrendingTopicsDiskCache.maxAge` old).
  func cachedTrends(for accountDID: String) -> CachedTrends? {
    guard !accountDID.isEmpty else { return nil }
    if let memory = trends[accountDID] {
      if now().timeIntervalSince(memory.fetchedAt) < TrendingTopicsDiskCache.maxAge {
        return CachedTrends(
          trends: memory.value,
          fetchedAt: memory.fetchedAt,
          version: memory.version,
          isFresh: isFresh(memory.fetchedAt)
        )
      }
      trends[accountDID] = nil
    }
    guard let stored = disk.load(accountDID: accountDID) else { return nil }
    let version = allocateVersion()
    trends[accountDID] = Cached(value: stored.trends, fetchedAt: stored.savedAt, version: version)
    return CachedTrends(
      trends: stored.trends,
      fetchedAt: stored.savedAt,
      version: version,
      isFresh: isFresh(stored.savedAt)
    )
  }

  func fetchOrCoalesceTrends(
    for accountDID: String,
    force: Bool = false,
    fetch: @escaping @MainActor () async throws -> [Trend]
  ) async throws -> [Trend] {
    if !force, let cached = cachedTrends(for: accountDID), cached.isFresh {
      return cached.trends
    }
    return try await coalesce(\.trendsInFlight, accountDID: accountDID, fetch: fetch) { cache, list in
      cache.storeTrends(list, for: accountDID)
      return list
    }
  }

  private func storeTrends(_ list: [Trend], for accountDID: String) {
    guard !accountDID.isEmpty else { return }
    let fetchedAt = now()
    trends[accountDID] = Cached(value: list, fetchedAt: fetchedAt, version: allocateVersion())
    if list.isEmpty {
      disk.removeGlobalTrends(accountDID: accountDID)
    } else {
      disk.store(list, accountDID: accountDID, savedAt: fetchedAt)
    }
    notifyObservers(for: accountDID)
  }

  // MARK: Cluster Trends

  /// Recheck at the service refresh cadence. This only limits local reuse.
  /// The wire response does not include the remaining lifetime of its evidence.
  static let clusterFreshAge: TimeInterval = 2 * 60

  /// Never infer a successful check in this session from a disk timestamp.
  func currentClusterTrends(for accountDID: String) -> CachedClusterTrends? {
    guard admitsRequests(), let memory = clusterTrends[accountDID] else { return nil }
    let age = now().timeIntervalSince(memory.fetchedAt)
    guard age >= 0, age < Self.clusterFreshAge else { return nil }
    return CachedClusterTrends(
      trends: memory.value, fetchedAt: memory.fetchedAt, version: memory.version, isFresh: true
    )
  }

  func cachedClusterTrends(for accountDID: String) -> CachedClusterTrends? {
    if let current = currentClusterTrends(for: accountDID) { return current }
    guard let stored = disk.loadClusterTrends(accountDID: accountDID) else { return nil }
    return CachedClusterTrends(
      trends: stored.trends, fetchedAt: stored.savedAt, version: allocateVersion(), isFresh: false
    )
  }

  func fetchOrCoalesceClusterTrends(
    for accountDID: String,
    force: Bool = false,
    fetch: @escaping @MainActor () async throws -> [ClusterTrend]
  ) async throws -> [ClusterTrend] {
    if !force, let cached = cachedClusterTrends(for: accountDID), cached.isFresh {
      return cached.trends
    }
    return try await coalesce(
      \.clusterTrendsInFlight, accountDID: accountDID, fetch: fetch,
      onFailure: { cache in
        cache.withdrawnTrendIDs[accountDID] = nil
        cache.expireClusterTrends(for: accountDID)
      },
      store: { cache, list in
        // A request already in flight can still contain a topic the reader just lost.
        let withdrawn = cache.withdrawnTrendIDs.removeValue(forKey: accountDID) ?? []
        let current = list.filter { !withdrawn.contains($0.trendId) }
        cache.storeClusterTrends(current, for: accountDID, fetchedAt: cache.now())
        return current
      }
    )
  }

  /// Withdraw only from the list that was current when the reader started its request.
  /// Keep the other rows' original deadline while Search and Home share one recheck.
  @discardableResult
  func withdrawClusterTrend(
    _ trendID: String, for accountDID: String, version: UInt64,
    fetch: @escaping @MainActor () async throws -> [ClusterTrend]
  ) -> Task<Void, Never>? {
    guard let current = currentClusterTrends(for: accountDID), current.version == version,
      current.trends.contains(where: { $0.trendId == trendID })
    else { return nil }
    let generation = invalidationVersion
    withdrawnTrendIDs[accountDID, default: []].insert(trendID)
    storeClusterTrends(current.trends.filter { $0.trendId != trendID }, for: accountDID, fetchedAt: current.fetchedAt)
    return Task { @MainActor [weak self] in
      guard let self, self.invalidationVersion == generation,
        self.withdrawnTrendIDs[accountDID]?.contains(trendID) == true
      else { return }
      _ = try? await self.fetchOrCoalesceClusterTrends(for: accountDID, force: true, fetch: fetch)
    }
  }

  private func storeClusterTrends(_ list: [ClusterTrend], for accountDID: String, fetchedAt: Date) {
    guard !accountDID.isEmpty else { return }
    let lifetime = max(0, Self.clusterFreshAge - now().timeIntervalSince(fetchedAt))
    let version = allocateVersion()
    clusterTrends[accountDID] = Cached(value: list, fetchedAt: fetchedAt, version: version)
    clusterExpirations[accountDID]?.cancel()
    clusterExpirations[accountDID] = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(lifetime))
      guard !Task.isCancelled, self?.clusterTrends[accountDID]?.version == version else { return }
      self?.expireClusterTrends(for: accountDID)
    }
    if list.isEmpty {
      disk.removeClusterTrends(accountDID: accountDID)
    } else {
      disk.storeClusterTrends(list, accountDID: accountDID, savedAt: fetchedAt)
    }
    onClusterTrendsReplaced?(list)
    notifyObservers(for: accountDID)
  }

  private func expireClusterTrends(for accountDID: String) {
    clusterExpirations.removeValue(forKey: accountDID)?.cancel()
    clusterTrends[accountDID] = nil
    disk.removeClusterTrends(accountDID: accountDID)
    onClusterTrendsReplaced?([])
    notifyObservers(for: accountDID)
  }

  // MARK: Videos (memory only)

  func cachedVideos(for accountDID: String) -> CachedVideos? {
    guard !accountDID.isEmpty, let memory = videos[accountDID] else { return nil }
    return CachedVideos(
      videos: memory.value,
      fetchedAt: memory.fetchedAt,
      version: memory.version,
      isFresh: isFresh(memory.fetchedAt)
    )
  }

  func fetchOrCoalesceVideos(
    for accountDID: String,
    force: Bool = false,
    fetch: @escaping @MainActor () async throws -> [Video]
  ) async throws -> [Video] {
    if !force, let cached = cachedVideos(for: accountDID), cached.isFresh {
      return cached.videos
    }
    return try await coalesce(\.videosInFlight, accountDID: accountDID, fetch: fetch) { cache, list in
      cache.storeVideos(list, for: accountDID)
      return list
    }
  }

  private func storeVideos(_ list: [Video], for accountDID: String) {
    guard !accountDID.isEmpty else { return }
    videos[accountDID] = Cached(value: list, fetchedAt: now(), version: allocateVersion())
    notifyObservers(for: accountDID)
  }

  // MARK: Invalidation

  /// Forgets every list in memory and every request in flight, and stops trusting anything fetched
  /// so far. Requests already sent still answer their callers but are not cached. Only Global may
  /// draw from disk on reopen. Used when the app leaves the foreground and when
  /// an account is suspended or retired.
  func invalidate() {
    let affectedAccounts = Array(clusterTrends.keys)
    for task in clusterExpirations.values { task.cancel() }
    clusterExpirations.removeAll()
    trends.removeAll()
    clusterTrends.removeAll()
    withdrawnTrendIDs.removeAll()
    videos.removeAll()
    trendsInFlight.removeAll()
    clusterTrendsInFlight.removeAll()
    videosInFlight.removeAll()
    trustedSince = now()
    invalidationVersion &+= 1
    onClusterTrendsReplaced?([])
    for account in affectedAccounts { notifyObservers(for: account) }
  }

  /// `invalidate()`, and also removes every account's stored trends. Used after a mute, block or
  /// labeler change, which every stored list predates.
  func invalidateIncludingDisk() {
    hardInvalidationVersion &+= 1
    disk.removeAll()
    invalidate()
    onHardInvalidation?()
  }
}

// MARK: Helpers

extension TrendingTopicListCache {
  private func allocateVersion() -> UInt64 {
    nextVersion &+= 1
    return nextVersion
  }

  private func notifyObservers(for accountDID: String) {
    var staleIDs: [UUID] = []
    let snapshot = Array(listObservers)
    for (id, entry) in snapshot {
      if entry.owner == nil {
        staleIDs.append(id)
      } else {
        entry.handler(accountDID)
      }
    }
    for id in staleIDs {
      listObservers.removeValue(forKey: id)
    }
  }

  private func isFresh(_ fetchedAt: Date) -> Bool {
    fetchedAt >= trustedSince && now().timeIntervalSince(fetchedAt) < Self.freshAge
  }

  private func coalesce<Value: Sendable>(
    _ inFlight: ReferenceWritableKeyPath<TrendingTopicListCache, [String: InFlight<Value>]>,
    accountDID: String,
    fetch: @escaping @MainActor () async throws -> [Value],
    onFailure: (@MainActor (TrendingTopicListCache) -> Void)? = nil,
    store: @escaping @MainActor (TrendingTopicListCache, [Value]) -> [Value]
  ) async throws -> [Value] {
    if let existing = self[keyPath: inFlight][accountDID] {
      return try await existing.task.value
    }
    // Suspension invalidates every request in flight, so none is joined above; a new one would be
    // sent with whichever account's credentials the client holds mid-switch.
    guard admitsRequests() else { return [] }
    let id = UUID()
    let task = Task { @MainActor [weak self] () throws -> [Value] in
      defer {
        if self?[keyPath: inFlight][accountDID]?.id == id {
          self?[keyPath: inFlight][accountDID] = nil
        }
      }
      let values: [Value]
      do {
        values = try await fetch()
      } catch {
        if let self, self.admitsRequests(), self[keyPath: inFlight][accountDID]?.id == id {
          onFailure?(self)
        }
        throw error
      }
      // Invalidation drops the entry: a response to a request sent before it is not cached.
      if let self, self.admitsRequests(), self[keyPath: inFlight][accountDID]?.id == id {
        return store(self, values)
      }
      return values
    }
    self[keyPath: inFlight][accountDID] = InFlight(id: id, task: task)
    return try await task.value
  }
}
