import CatbirdShared
import Foundation
import OSLog
import Petrel

/// Response payload for `GET /xrpc/blue.catbird.intel.getSpamLabels`.
struct CatbirdSpamLabelsOutput: Decodable, Sendable {
  let labels: [ComAtprotoLabelDefs.Label]
}

/// Batch fetcher and in-memory TTL cache for Catbird's `blue.catbird.intel.getSpamLabels` endpoint.
///
/// Positive entries cache for 10 minutes (bounded by label expiry); negative/empty results
/// cache for 5 minutes so scrolling feeds, notifications, and threads never hammers Nest.
/// Network, HTTP, and decoding errors fail open without poisoning the negative cache.
actor CatbirdSpamLabelHydrator {
  typealias BatchFetcher = @Sendable ([String]) async throws -> [ComAtprotoLabelDefs.Label]

  static let shared = CatbirdSpamLabelHydrator()
  static let endpoint = "blue.catbird.intel.getSpamLabels"
  static let maxBatchSize = 100
  static let maxConcurrentBatches = 4
  static let defaultPositiveTTL: TimeInterval = 600
  static let defaultNegativeTTL: TimeInterval = 300
  static let maxCacheEntries = 4_000

  struct CachedBatchLookup: Sendable {
    let labelsByDID: [String: [ComAtprotoLabelDefs.Label]]
    let missingDIDs: [String]
  }

  private struct CacheEntry: Sendable {
    let labels: [ComAtprotoLabelDefs.Label]
    let expiresAt: Date
    let insertedAt: Date
  }

  private struct InFlightBatch: Sendable {
    let id: UUID
    let task: Task<[String: [ComAtprotoLabelDefs.Label]], Never>
  }

  private let positiveTTL: TimeInterval
  private let negativeTTL: TimeInterval
  private let nowProvider: @Sendable () -> Date
  private let logger = Logger(subsystem: "blue.catbird", category: "CatbirdSpamLabelHydrator")
  private var cache: [String: CacheEntry] = [:]
  private var inFlight: [String: InFlightBatch] = [:]
  private var activeBatchCount = 0
  private var batchSlotWaiters: [CheckedContinuation<Void, Never>] = []

  init(
    positiveTTL: TimeInterval = defaultPositiveTTL,
    negativeTTL: TimeInterval = defaultNegativeTTL,
    now: @escaping @Sendable () -> Date = Date.init
  ) {
    self.positiveTTL = positiveTTL
    self.negativeTTL = negativeTTL
    self.nowProvider = now
  }

  /// Returns cached spam labels for `did`, or `nil` on a cache miss / expired entry.
  /// An empty array `[]` indicates a fresh negative-cache hit.
  func cachedLabels(for did: String) -> [ComAtprotoLabelDefs.Label]? {
    guard let canonical = Self.canonicalActorDID(did) else { return nil }
    let now = nowProvider()
    guard let entry = cache[canonical] else { return nil }
    guard entry.expiresAt > now else {
      cache.removeValue(forKey: canonical)
      return nil
    }
    return entry.labels
  }

  /// Returns fresh cached spam labels (non-empty hits) and canonical uncached/expired DIDs
  /// without starting any network work. Fresh negative-cache entries are omitted from both.
  func cachedBatchLookup(for dids: [String]) -> CachedBatchLookup {
    let normalizedDIDs = Self.normalizedUniqueDIDs(dids)
    guard !normalizedDIDs.isEmpty else {
      return CachedBatchLookup(labelsByDID: [:], missingDIDs: [])
    }
    let (hits, missing) = collectCacheHitsAndMisses(for: normalizedDIDs, now: nowProvider())
    return CachedBatchLookup(labelsByDID: hits, missingDIDs: missing)
  }

  /// The fresh answers for `dids`: an empty list means the service reports no labels, and a
  /// missing entry means it gave no answer, for example because the lookup failed.
  func cachedAnswers(for dids: [String]) -> [String: [ComAtprotoLabelDefs.Label]] {
    var answers: [String: [ComAtprotoLabelDefs.Label]] = [:]
    for did in Self.normalizedUniqueDIDs(dids) {
      answers[did] = cachedLabels(for: did)
    }
    return answers
  }

  /// Applies `answers` to labels a view already holds. An empty answer removes the account's
  /// labels; an account without an answer keeps what it had.
  static func merging(
    _ answers: [String: [ComAtprotoLabelDefs.Label]],
    into current: [String: [ComAtprotoLabelDefs.Label]]
  ) -> [String: [ComAtprotoLabelDefs.Label]] {
    current.merging(answers) { _, answer in answer }.filter { !$0.value.isEmpty }
  }

  /// Clears all cached entries (used in unit tests and account reset paths).
  func reset() {
    cache.removeAll()
    inFlight.removeAll()
  }

  /// Batch-fetches Catbird spam labels via `blue.catbird.intel.getSpamLabels` through the
  /// authenticated Nest BFF proxy (`atproto-proxy: did:web:intel.catbird.blue#catbird_intel`).
  /// Strictly fails open on errors/offline.
  func getSpamLabels(
    dids: [String],
    client: ATProtoClient
  ) async -> [String: [ComAtprotoLabelDefs.Label]] {
    await getSpamLabels(dids: dids) { batch in
      try await Self.fetchBatch(dids: batch, client: client)
    }
  }

  /// Batch-fetches Catbird spam labels using an injectable batch fetcher (used by tests and live calls).
  /// Coalesces concurrent requests per canonical DID and runs 100-DID batches in parallel with bounded concurrency.
  func getSpamLabels(
    dids: [String],
    fetcher: @escaping BatchFetcher
  ) async -> [String: [ComAtprotoLabelDefs.Label]] {
    let normalizedDIDs = Self.normalizedUniqueDIDs(dids)
    guard !normalizedDIDs.isEmpty else { return [:] }

    var (result, missing) = collectCacheHitsAndMisses(for: normalizedDIDs, now: nowProvider())
    guard !missing.isEmpty, !Task.isCancelled else { return result }

    let pendingBatches = registerOrJoinBatches(for: missing, fetcher: fetcher)
    let fetchedByBatch = await awaitBatches(pendingBatches)
    for (requestedDIDs, batchLabels) in fetchedByBatch {
      for did in requestedDIDs {
        if let labels = batchLabels[did], !labels.isEmpty {
          result[did] = labels
        }
      }
    }

    return result
  }

  private func registerOrJoinBatches(
    for missing: [String],
    fetcher: @escaping BatchFetcher
  ) -> [(task: Task<[String: [ComAtprotoLabelDefs.Label]], Never>, dids: [String])] {
    var joinedOrder: [UUID] = []
    var joinedByID: [UUID: (task: Task<[String: [ComAtprotoLabelDefs.Label]], Never>, dids: [String])] = [:]
    var unclaimed: [String] = []
    unclaimed.reserveCapacity(missing.count)

    for did in missing {
      if let existing = inFlight[did] {
        if var entry = joinedByID[existing.id] {
          entry.dids.append(did)
          joinedByID[existing.id] = entry
        } else {
          joinedOrder.append(existing.id)
          joinedByID[existing.id] = (task: existing.task, dids: [did])
        }
      } else {
        unclaimed.append(did)
      }
    }

    var pending: [(task: Task<[String: [ComAtprotoLabelDefs.Label]], Never>, dids: [String])] =
      joinedOrder.compactMap { joinedByID[$0] }

    for batch in Self.chunk(unclaimed, size: Self.maxBatchSize) {
      let batchID = UUID()
      let task = Task<[String: [ComAtprotoLabelDefs.Label]], Never> {
        await self.runBatch(batch, batchID: batchID, fetcher: fetcher)
      }
      let entry = InFlightBatch(id: batchID, task: task)
      for did in batch {
        inFlight[did] = entry
      }
      pending.append((task: task, dids: batch))
    }

    return pending
  }

  private nonisolated func awaitBatches(
    _ pending: [(task: Task<[String: [ComAtprotoLabelDefs.Label]], Never>, dids: [String])]
  ) async -> [(dids: [String], labels: [String: [ComAtprotoLabelDefs.Label]])] {
    if pending.count == 1, let only = pending.first {
      let labels = await only.task.value
      return [(dids: only.dids, labels: labels)]
    }
    return await withTaskGroup(
      of: (dids: [String], labels: [String: [ComAtprotoLabelDefs.Label]]).self
    ) { group in
      for entry in pending {
        let task = entry.task
        let dids = entry.dids
        group.addTask {
          let labels = await task.value
          return (dids: dids, labels: labels)
        }
      }
      var collected: [(dids: [String], labels: [String: [ComAtprotoLabelDefs.Label]])] = []
      collected.reserveCapacity(pending.count)
      for await item in group {
        collected.append(item)
      }
      return collected
    }
  }

  private func runBatch(
    _ batch: [String],
    batchID: UUID,
    fetcher: @escaping BatchFetcher
  ) async -> [String: [ComAtprotoLabelDefs.Label]] {
    await acquireBatchSlot()
    let fetched = await fetchAndCacheBatch(batch, fetcher: fetcher)
    releaseBatchSlot()
    clearInFlight(for: batch, batchID: batchID)
    return fetched
  }

  private func acquireBatchSlot() async {
    if activeBatchCount < Self.maxConcurrentBatches {
      activeBatchCount += 1
      return
    }
    await withCheckedContinuation { continuation in
      batchSlotWaiters.append(continuation)
    }
  }

  private func releaseBatchSlot() {
    if !batchSlotWaiters.isEmpty {
      let next = batchSlotWaiters.removeFirst()
      next.resume()
    } else {
      activeBatchCount = max(0, activeBatchCount - 1)
    }
  }

  private func clearInFlight(for batch: [String], batchID: UUID) {
    for did in batch where inFlight[did]?.id == batchID {
      inFlight.removeValue(forKey: did)
    }
  }
}

// MARK: - Cache Storage & Live XRPC Transport

extension CatbirdSpamLabelHydrator {
  private func collectCacheHitsAndMisses(
    for dids: [String],
    now: Date
  ) -> (hits: [String: [ComAtprotoLabelDefs.Label]], missing: [String]) {
    var hits: [String: [ComAtprotoLabelDefs.Label]] = [:]
    var missing: [String] = []
    missing.reserveCapacity(dids.count)
    for did in dids {
      if let entry = cache[did], entry.expiresAt > now {
        if !entry.labels.isEmpty {
          hits[did] = entry.labels
        }
      } else {
        cache.removeValue(forKey: did)
        missing.append(did)
      }
    }
    return (hits, missing)
  }

  private func fetchAndCacheBatch(
    _ batch: [String],
    fetcher: BatchFetcher
  ) async -> [String: [ComAtprotoLabelDefs.Label]] {
    do {
      let fetchedLabels = try await fetcher(batch)
      let grouped = Self.groupLabelsByActorDID(fetchedLabels)
      storeBatchResult(requestedDIDs: batch, grouped: grouped, now: nowProvider())
      var batchResult: [String: [ComAtprotoLabelDefs.Label]] = [:]
      for did in batch {
        if let labels = grouped[did], !labels.isEmpty {
          batchResult[did] = labels
        }
      }
      return batchResult
    } catch {
      if !(Task.isCancelled || error is CancellationError) {
        logger.debug("Spam label batch lookup failed open: \(error.localizedDescription)")
      }
      return [:]
    }
  }

  private func storeBatchResult(
    requestedDIDs: [String],
    grouped: [String: [ComAtprotoLabelDefs.Label]],
    now: Date
  ) {
    for did in requestedDIDs {
      let labels = grouped[did] ?? []
      let ttl: TimeInterval
      if labels.isEmpty {
        ttl = negativeTTL
      } else {
        let earliestFutureExp = labels.compactMap { $0.exp?.date }.filter { $0 > now }.min()
        if let earliestFutureExp {
          ttl = min(positiveTTL, max(1, earliestFutureExp.timeIntervalSince(now)))
        } else {
          ttl = positiveTTL
        }
      }
      cache[did] = CacheEntry(
        labels: labels,
        expiresAt: now.addingTimeInterval(ttl),
        insertedAt: now
      )
    }

    if cache.count > Self.maxCacheEntries {
      pruneCache(now: now)
    }
  }

  private func pruneCache(now: Date) {
    cache = cache.filter { $0.value.expiresAt > now }
    guard cache.count > Self.maxCacheEntries else { return }
    let overflow = cache.count - Self.maxCacheEntries
    let oldestKeys = cache.sorted { $0.value.insertedAt < $1.value.insertedAt }.prefix(overflow).map(\.key)
    for key in oldestKeys {
      cache.removeValue(forKey: key)
    }
  }

  // MARK: - Live XRPC Transport

  private static func fetchBatch(
    dids: [String],
    client: ATProtoClient
  ) async throws -> [ComAtprotoLabelDefs.Label] {
    guard !dids.isEmpty else { return [] }
    let intelDID = CatbirdGatewayConfiguration.current.intelServiceDID
    await client.setServiceDID(intelDID, for: "blue.catbird.intel")

    let network = await client.networkService
    let queryItems = dids.map { URLQueryItem(name: "dids", value: $0) }
    var urlRequest = try await network.createURLRequest(
      endpoint: endpoint,
      method: "GET",
      headers: ["Accept": "application/json"],
      body: nil,
      queryItems: queryItems
    )
    urlRequest.timeoutInterval = 3.0
    let serviceDID = await network.getServiceDID(for: endpoint) ?? intelDID
    let (responseData, response) = try await network.performRequestReturningHTTPErrorResponses(
      urlRequest,
      skipTokenRefresh: false,
      additionalHeaders: ["atproto-proxy": serviceDID]
    )
    guard (200..<300).contains(response.statusCode) else {
      throw CatbirdIntelligenceError.invalidResponse(response.statusCode)
    }
    let decoded = try JSONDecoder().decode(CatbirdSpamLabelsOutput.self, from: responseData)
    return decoded.labels
  }
}
