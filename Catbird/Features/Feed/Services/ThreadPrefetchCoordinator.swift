//
//  ThreadPrefetchCoordinator.swift
//  Catbird
//

import Foundation
import Petrel
import os

// MARK: - Thread Prefetch Key & Result

/// Scopes a speculative thread prefetch to one account and the active thread fetch parameters.
struct ThreadPrefetchKey: Hashable, Sendable {
  let userDID: String
  let uri: String
  let fetchDepth: Int
  let fetchBranchingFactor: Int?
  let sort: String

  init(
    userDID: String,
    uri: ATProtocolURI,
    fetchDepth: Int,
    fetchBranchingFactor: Int?,
    sort: String
  ) {
    self.userDID = userDID
    self.uri = uri.uriString()
    self.fetchDepth = fetchDepth
    self.fetchBranchingFactor = fetchBranchingFactor
    self.sort = sort
  }

  init(
    userDID: String,
    uriString: String,
    fetchDepth: Int,
    fetchBranchingFactor: Int?,
    sort: String
  ) {
    self.userDID = userDID
    self.uri = uriString
    self.fetchDepth = fetchDepth
    self.fetchBranchingFactor = fetchBranchingFactor
    self.sort = sort
  }
}

/// Result produced by a speculative thread fetch task.
enum ThreadPrefetchResult: Sendable {
  case loaded(AppBskyUnspeccedGetPostThreadV2.Output)
  case httpStatus(Int)
  case failed(Error)
  case cancelled
}

// MARK: - Bounded Deduplicating Thread Prefetch Cache

/// Maintains a bounded (8-entry, 20s monotonic TTL) cache of speculative thread fetch tasks so
/// `ThreadManager.loadThread` can await an already in-flight or resolved `Task` on tap-up instead
/// of issuing a duplicate XRPC request.
final class ThreadPrefetchCache: @unchecked Sendable {
  static let defaultMaxEntries = 8
  static let defaultTTL: Duration = .seconds(20)

  private struct Entry: Sendable {
    let task: Task<ThreadPrefetchResult, Never>
    let createdAt: ContinuousClock.Instant
  }

  private struct Storage: Sendable {
    var entries: [ThreadPrefetchKey: Entry] = [:]
    var accessOrder: [ThreadPrefetchKey] = []

    mutating func pruneExpired(now: ContinuousClock.Instant, ttl: Duration) -> [Task<ThreadPrefetchResult, Never>] {
      guard !entries.isEmpty else { return [] }
      var expiredTasks: [Task<ThreadPrefetchResult, Never>] = []
      var expiredKeys: Set<ThreadPrefetchKey> = []
      for (key, entry) in entries where entry.createdAt.duration(to: now) >= ttl {
        expiredKeys.insert(key)
        expiredTasks.append(entry.task)
      }
      if !expiredKeys.isEmpty {
        for key in expiredKeys {
          entries.removeValue(forKey: key)
        }
        accessOrder.removeAll { expiredKeys.contains($0) }
      }
      return expiredTasks
    }

    mutating func touch(_ key: ThreadPrefetchKey) {
      accessOrder.removeAll { $0 == key }
      accessOrder.append(key)
    }
  }

  let maxEntries: Int
  let ttl: Duration

  private let storage = OSAllocatedUnfairLock(initialState: Storage())
  private let nowProvider: @Sendable () -> ContinuousClock.Instant

  init(
    maxEntries: Int = ThreadPrefetchCache.defaultMaxEntries,
    ttl: Duration = ThreadPrefetchCache.defaultTTL,
    nowProvider: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
  ) {
    self.maxEntries = max(1, maxEntries)
    self.ttl = ttl
    self.nowProvider = nowProvider
  }

  deinit {
    clear()
  }

  /// Returns an existing non-expired in-flight or resolved `Task` for `key`, or spawns and caches
  /// a new speculative fetch `Task` while enforcing the bounded LRU limit and monotonic TTL.
  @discardableResult
  func prefetch(
    for key: ThreadPrefetchKey,
    operation: @escaping @Sendable () async -> ThreadPrefetchResult
  ) -> Task<ThreadPrefetchResult, Never> {
    let now = nowProvider()
    var tasksToCancel: [Task<ThreadPrefetchResult, Never>] = []

    let resultTask: Task<ThreadPrefetchResult, Never> = storage.withLock { store in
      tasksToCancel.append(contentsOf: store.pruneExpired(now: now, ttl: ttl))

      if let existing = store.entries[key], !existing.task.isCancelled {
        store.touch(key)
        return existing.task
      }

      let task = Task(priority: .utility) {
        await operation()
      }
      store.entries[key] = Entry(task: task, createdAt: now)
      store.touch(key)

      while store.accessOrder.count > maxEntries {
        let evictedKey = store.accessOrder.removeFirst()
        if let evicted = store.entries.removeValue(forKey: evictedKey) {
          tasksToCancel.append(evicted.task)
        }
      }
      return task
    }

    for task in tasksToCancel {
      task.cancel()
    }
    return resultTask
  }

  /// Removes and returns a fresh in-flight or resolved `Task` for `key` for single-use consumption
  /// by `ThreadManager.loadThread`. Returns `nil` when absent, cancelled, or expired.
  func consume(for key: ThreadPrefetchKey) -> Task<ThreadPrefetchResult, Never>? {
    let now = nowProvider()
    var expiredTasks: [Task<ThreadPrefetchResult, Never>] = []

    let consumed: Task<ThreadPrefetchResult, Never>? = storage.withLock { store in
      expiredTasks.append(contentsOf: store.pruneExpired(now: now, ttl: ttl))
      guard let entry = store.entries.removeValue(forKey: key) else { return nil }
      store.accessOrder.removeAll { $0 == key }
      guard !entry.task.isCancelled else { return nil }
      return entry.task
    }

    for task in expiredTasks {
      task.cancel()
    }
    return consumed
  }

  /// Cancels all in-flight speculative prefetches and empties the cache.
  func clear() {
    let tasksToCancel: [Task<ThreadPrefetchResult, Never>] = storage.withLock { store in
      let all = store.entries.values.map(\.task)
      store.entries.removeAll()
      store.accessOrder.removeAll()
      return all
    }
    for task in tasksToCancel {
      task.cancel()
    }
  }

  var entryCount: Int {
    let now = nowProvider()
    var expiredTasks: [Task<ThreadPrefetchResult, Never>] = []
    let count = storage.withLock { store -> Int in
      expiredTasks.append(contentsOf: store.pruneExpired(now: now, ttl: ttl))
      return store.entries.count
    }
    for task in expiredTasks {
      task.cancel()
    }
    return count
  }

  func containsEntry(for key: ThreadPrefetchKey) -> Bool {
    let now = nowProvider()
    var expiredTasks: [Task<ThreadPrefetchResult, Never>] = []
    let exists = storage.withLock { store -> Bool in
      expiredTasks.append(contentsOf: store.pruneExpired(now: now, ttl: ttl))
      return store.entries[key] != nil
    }
    for task in expiredTasks {
      task.cancel()
    }
    return exists
  }
}
