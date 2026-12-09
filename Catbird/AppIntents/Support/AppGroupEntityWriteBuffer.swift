//
//  AppGroupEntityWriteBuffer.swift
//  Catbird
//
//  Coalesces the App Group writes behind the App Intents entity caches.
//  Every rendered post and profile used to decode, merge, re-encode and
//  rewrite a whole App Group blob (a cfprefsd round trip each time). Entries
//  now collect in memory and reach the shared defaults in one write, shortly
//  after the last change and before the app resigns active or enters the
//  background, so the out-of-process Siri path still finds them.
//

import Foundation
import OSLog

#if canImport(UIKit)
  import UIKit
#endif

enum AppGroupEntityWrites {
  /// How long a buffer waits after its most recent write before flushing.
  /// Long enough that continuous feed scrolling does not repeatedly trigger
  /// mid-scroll App Group encodes; lifecycle notifications still flush immediately
  /// before Siri/Shortcuts or background suspension can read the App Group.
  static let flushDelay: TimeInterval = 15.0

  /// Notifications that flush synchronously, before the process can be suspended.
  static var lifecycleNotifications: [Notification.Name] {
    #if canImport(UIKit)
      [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification]
    #else
      []
    #endif
  }
}

/// A most-recent-first list of entities stored as one JSON blob in App Group
/// defaults. Writes land in an in-memory buffer; `entries()` merges that buffer
/// over the stored list, so readers in this process see every write immediately.
final class AppGroupEntityWriteBuffer<Entry: Codable & Equatable & Sendable>: @unchecked Sendable {
  private let defaults: UserDefaults
  private let storageKey: String
  private let capacity: Int
  private let flushDelay: TimeInterval
  private let entryID: @Sendable (Entry) -> String
  private let encode: @Sendable ([Entry]) throws -> Data
  private let decode: @Sendable (Data) throws -> [Entry]
  private let flushQueue = DispatchQueue(label: "blue.catbird.app-intents.entity-writes", qos: .utility)
  private let logger = Logger(subsystem: "blue.catbird", category: "AppGroupEntityWriteBuffer")

  /// Guards `pending`, `inFlight` and `scheduledFlush`.
  private let lock = NSLock()
  /// Writes not yet handed to a flush, newest first and unique by ID.
  private var pending: [Entry] = []
  /// Entries a running flush is writing; reads keep seeing them until the write lands.
  private var inFlight: [Entry] = []
  private var scheduledFlush: DispatchWorkItem?
  /// Serializes flushes so a lifecycle flush never interleaves with a timer flush.
  private let flushLock = NSLock()
  /// Leaf lock caching the last decoded App Group blob so unchanged flushes and reads
  /// do not re-run `JSONDecoder` over up to 200 persisted entities.
  private let cacheLock = NSLock()
  private var cachedStoredRawData: Data?
  private var cachedStoredEntries: [Entry]?
  private var lifecycleObservers: [NSObjectProtocol] = []

  init(
    defaults: UserDefaults,
    storageKey: String,
    capacity: Int,
    flushDelay: TimeInterval = AppGroupEntityWrites.flushDelay,
    lifecycleNotifications: [Notification.Name] = AppGroupEntityWrites.lifecycleNotifications,
    id: @escaping @Sendable (Entry) -> String,
    encode: @escaping @Sendable ([Entry]) throws -> Data = { try JSONEncoder().encode($0) },
    decode: @escaping @Sendable (Data) throws -> [Entry] = { try JSONDecoder().decode([Entry].self, from: $0) }
  ) {
    self.defaults = defaults
    self.storageKey = storageKey
    self.capacity = capacity
    self.flushDelay = flushDelay
    self.entryID = id
    self.encode = encode
    self.decode = decode
    lifecycleObservers = lifecycleNotifications.map { name in
      // A nil queue delivers on the posting thread, so the flush finishes
      // before the app returns from its resign or background notification.
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
        self?.flush()
      }
    }
  }

  deinit {
    lifecycleObservers.forEach(NotificationCenter.default.removeObserver)
  }

  /// Buffers `fresh` ahead of everything already known, keeping the first copy of
  /// each ID, and schedules a flush `flushDelay` after this, the latest write.
  ///
  /// When `promoteUnchanged` is `false`, entries already present with identical
  /// fields inside the buffer's live `capacity` window (unless they would be
  /// pushed out of the tail by accompanying changed entries) do not trigger a
  /// redundant MRU-reorder flush.
  func enqueue(_ fresh: [Entry], promoteUnchanged: Bool = true) {
    let batch = merge(fresh, over: [])
    guard !batch.isEmpty else { return }

    lock.lock()
    let validStored: [Entry]
    if (pending.isEmpty && inFlight.isEmpty) || !promoteUnchanged {
      cacheLock.lock()
      let cachedRaw = cachedStoredRawData
      let cachedEntries = cachedStoredEntries
      cacheLock.unlock()

      if let cachedEntries,
         let currentRawData = defaults.data(forKey: storageKey),
         cachedRaw == currentRawData {
        validStored = cachedEntries
      } else {
        validStored = []
      }
    } else {
      validStored = []
    }

    if pending.isEmpty && inFlight.isEmpty && !validStored.isEmpty && validStored.starts(with: batch) {
      lock.unlock()
      return
    }

    let toEnqueue: [Entry]
    if !promoteUnchanged {
      let buffered = merge(pending, over: inFlight)
      let effective = merge(buffered, over: validStored)
      if !effective.isEmpty {
        var effectiveIndexByID: [String: Int] = [:]
        effectiveIndexByID.reserveCapacity(effective.count)
        for (index, entry) in effective.enumerated() {
          effectiveIndexByID[entryID(entry)] = index
        }

        var changedCount = 0
        var includeFlags: [Bool] = []
        includeFlags.reserveCapacity(batch.count)
        for entry in batch {
          let isUnchanged: Bool
          if let idx = effectiveIndexByID[entryID(entry)], effective[idx] == entry {
            isUnchanged = true
          } else {
            isUnchanged = false
            changedCount += 1
          }
          includeFlags.append(!isUnchanged)
        }

        if changedCount == 0 {
          lock.unlock()
          return
        }

        // Keep every changed item plus any unchanged item near the tail whose index in
        // `effective` would be pushed past `capacity - 1` by prepending the kept entries.
        var keptCount = changedCount
        var grew = true
        while grew {
          grew = false
          let safeTail = capacity - keptCount
          for i in batch.indices where !includeFlags[i] {
            if let idx = effectiveIndexByID[entryID(batch[i])], idx >= safeTail {
              includeFlags[i] = true
              keptCount += 1
              grew = true
            }
          }
        }

        var filtered: [Entry] = []
        filtered.reserveCapacity(keptCount)
        for (entry, keep) in zip(batch, includeFlags) where keep {
          filtered.append(entry)
        }
        toEnqueue = filtered
      } else {
        toEnqueue = batch
      }
    } else {
      toEnqueue = batch
    }

    let work = DispatchWorkItem { [weak self] in self?.flush() }
    pending = merge(toEnqueue, over: pending)
    scheduledFlush?.cancel()
    scheduledFlush = work
    lock.unlock()
    flushQueue.asyncAfter(deadline: .now() + flushDelay, execute: work)
  }

  /// The list as this process sees it: buffered writes merged over the stored blob.
  func entries() -> [Entry] {
    lock.lock()
    let buffered = merge(pending, over: inFlight)
    lock.unlock()
    return merge(buffered, over: storedEntries())
  }

  /// Writes buffered entries to the App Group now. Skips the write when the
  /// merged list matches what is already stored.
  func flush() {
    flushLock.lock()
    defer { flushLock.unlock() }

    lock.lock()
    scheduledFlush?.cancel()
    scheduledFlush = nil
    let batch = pending
    inFlight = batch
    pending = []
    lock.unlock()
    guard !batch.isEmpty else { return }

    // Covers the read, merge, encode and App Group write, so Instruments shows
    // what each coalesced export costs (blue.catbird.performance / Intervals).
    let signpost = PerformanceSignposts.beginInterval("EntityExport")
    defer { PerformanceSignposts.endInterval("EntityExport", signpost) }

    let stored = storedEntries()
    let merged = merge(batch, over: stored)
    if merged != stored {
      do {
        let encoded = try encode(merged)
        defaults.set(encoded, forKey: storageKey)
        cacheLock.lock()
        cachedStoredRawData = encoded
        cachedStoredEntries = merged
        cacheLock.unlock()
      } catch {
        logger.error("Failed to encode \(self.storageKey, privacy: .public): \(error.localizedDescription)")
      }
    }

    lock.lock()
    inFlight = []
    lock.unlock()
  }

  /// Drops the buffered writes and the stored list, as when the account signs out: the list
  /// names no account, so the next one would otherwise resolve these entries. A flush already
  /// running finishes first, so it cannot write the old entries back afterwards, and a
  /// scheduled one finds nothing to write.
  func removeAll() {
    flushLock.lock()
    defer { flushLock.unlock() }

    lock.lock()
    scheduledFlush?.cancel()
    scheduledFlush = nil
    pending = []
    inFlight = []
    lock.unlock()
    defaults.removeObject(forKey: storageKey)
    cacheLock.lock()
    cachedStoredRawData = nil
    cachedStoredEntries = nil
    cacheLock.unlock()
  }

  private func storedEntries() -> [Entry] {
    guard let data = defaults.data(forKey: storageKey) else {
      cacheLock.lock()
      cachedStoredRawData = nil
      cachedStoredEntries = nil
      cacheLock.unlock()
      return []
    }
    cacheLock.lock()
    if cachedStoredRawData == data, let cached = cachedStoredEntries {
      cacheLock.unlock()
      return cached
    }
    cacheLock.unlock()

    do {
      let decoded = try decode(data)
      cacheLock.lock()
      cachedStoredRawData = data
      cachedStoredEntries = decoded
      cacheLock.unlock()
      return decoded
    } catch {
      logger.error("Failed to decode \(self.storageKey, privacy: .public): \(error.localizedDescription)")
      return []
    }
  }

  /// `newer` (first copy of each ID wins) followed by the `older` entries it
  /// doesn't replace, trimmed to `capacity`.
  private func merge(_ newer: [Entry], over older: [Entry]) -> [Entry] {
    var seen = Set<String>()
    var merged: [Entry] = []
    merged.reserveCapacity(min(capacity, newer.count + older.count))
    for entry in newer + older where merged.count < capacity {
      if seen.insert(entryID(entry)).inserted {
        merged.append(entry)
      }
    }
    return merged
  }
}
