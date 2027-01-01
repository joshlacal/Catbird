import CatbirdMLSCore
import Foundation
import Petrel
import PetrelCatbird

/// Parallel key re-wrap pass and coalesced `CircleKeyStore` persistence.
/// Call only through `serialized`.
extension CircleKeyManager {
  private struct LoadedRewrapKey {
    let version: UInt64
    let key: Data
    let meta: (createdAt: Date, reason: String)?
  }

  private struct RewrapCandidate: Sendable {
    let version: UInt64
    let key: Data
    let createdAt: Date
    let reason: String
  }

  /// Wraps the versions `from...current` again, newest first: at most
  /// `maxRewrapVersions`, none older than `maxRewrapAge` except the current one.
  /// Candidate keys and metadata are loaded upfront, FFI `wrap` and `replace`
  /// execute with bounded concurrency (max 4 in flight), and outcomes plus
  /// history-pending clears are persisted in a single `CircleKeyStore` write.
  /// On partial failure, any already-uploaded outcomes are flushed to
  /// `CircleKeyStore` without clearing history-pending markers before rethrowing.
  /// Returns the members every one of those records reached.
  @discardableResult
  func rewrap(
    circle: CircleSummary, from: UInt64, current: UInt64, skipping: UInt64?, view: ServerView,
    reason: String? = nil
  ) async throws -> Set<String> {
    guard from <= current else { return [] }
    // Without it the pass would skip the current version and still succeed.
    try await requireKey(circle: circle, version: current)
    let space = circle.uri.uriString()
    let candidates = try await loadRewrapCandidates(
      circle: circle, from: from, current: current, skipping: skipping, reason: reason
    )
    guard !candidates.isEmpty else { return [] }

    let (outcomes, firstError) = await executeParallelRewraps(
      circle: circle, candidates: candidates, view: view
    )
    return try await persistRewrapOutcomes(space: space, outcomes: outcomes, firstError: firstError)
  }

  /// Serves this device's pending list. Entries of accounts that are no longer
  /// approved are dropped.
  func rewrapPending(circle: CircleSummary, roster: CircleRoster, view: ServerView) async throws {
    let space = circle.uri.uriString()
    let historyFrom = Dictionary(
      roster.members.filter(\.approved).map { ($0.did, $0.historyFrom) }, uniquingKeysWith: { first, _ in first })
    var from: UInt64?
    for entry in try await store.pendingRewraps(spaceURI: space) where !entry.did.hasPrefix("__") {
      guard let first = historyFrom[entry.did] else {
        try await store.clearPendingRewrap(spaceURI: space, did: entry.did)
        continue
      }
      let wanted = entry.reason.hasPrefix(Self.historyPendingPrefix) ? first : roster.currentKeyVersion
      from = min(from ?? wanted, wanted)
    }
    guard let from else { return }
    try await rewrap(
      circle: circle, from: from, current: roster.currentKeyVersion, skipping: nil, view: view,
      reason: from == roster.currentKeyVersion ? "memberEpochRotated" : nil)
  }

  private func loadRewrapCandidates(
    circle: CircleSummary,
    from: UInt64,
    current: UInt64,
    skipping: UInt64?,
    reason: String?
  ) async throws -> [RewrapCandidate] {
    let space = circle.uri.uriString()
    let oldest = Date().addingTimeInterval(-CircleConfiguration.maxRewrapAge)
    let versions = Array(
      try await store.allVersions(spaceURI: space)
        .filter { (from...current).contains($0) && $0 != skipping }
        .sorted(by: >)
        .prefix(CircleConfiguration.maxRewrapVersions)
    )
    var loaded: [LoadedRewrapKey] = []
    var needsRemoteMeta = false
    for version in versions {
      guard let key = try await store.key(spaceURI: space, keyVersion: version) else { continue }
      let meta = try await store.versionMeta(spaceURI: space, keyVersion: version)
      if meta == nil { needsRemoteMeta = true }
      loaded.append(LoadedRewrapKey(version: version, key: key, meta: meta))
    }
    let remoteMeta: [UInt64: (createdAt: Date, reason: String)]? =
      needsRemoteMeta ? try await fetchRemoteMeta(circle: circle) : nil
    return loaded.compactMap { entry in
      guard let meta = entry.meta ?? remoteMeta?[entry.version] else { return nil }
      guard entry.version == current || meta.createdAt >= oldest else { return nil }
      return RewrapCandidate(
        version: entry.version,
        key: entry.key,
        createdAt: meta.createdAt,
        reason: reason ?? meta.reason
      )
    }
  }

  private func executeParallelRewraps(
    circle: CircleSummary,
    candidates: [RewrapCandidate],
    view: ServerView
  ) async -> ([CircleKeyWrapOutcome], (any Error)?) {
    let maxConcurrent = Self.maxConcurrentOperations
    var completedOutcomes: [CircleKeyWrapOutcome] = []
    var firstError: (any Error)?

    await withTaskGroup(of: Result<CircleKeyWrapOutcome, any Error>.self) { group in
      var nextIndex = 0
      while nextIndex < min(maxConcurrent, candidates.count) {
        let candidate = candidates[nextIndex]
        group.addTask { await self.wrapAndReplaceCandidate(circle: circle, candidate: candidate, view: view) }
        nextIndex += 1
      }

      while let result = await group.next() {
        switch result {
        case .success(let outcome):
          completedOutcomes.append(outcome)
          if firstError == nil && nextIndex < candidates.count {
            let candidate = candidates[nextIndex]
            group.addTask { await self.wrapAndReplaceCandidate(circle: circle, candidate: candidate, view: view) }
            nextIndex += 1
          }
        case .failure(let error):
          if firstError == nil {
            firstError = error
            group.cancelAll()
          }
        }
      }
    }

    let sortedOutcomes = completedOutcomes.sorted { $0.keyVersion > $1.keyVersion }
    return (sortedOutcomes, firstError)
  }

  private func wrapAndReplaceCandidate(
    circle: CircleSummary,
    candidate: RewrapCandidate,
    view: ServerView
  ) async -> Result<CircleKeyWrapOutcome, any Error> {
    do {
      try Task.checkCancellation()
      let outcome = try await wrap(
        circle: circle,
        WrapRequest(
          version: candidate.version,
          key: candidate.key,
          createdAt: candidate.createdAt,
          reason: candidate.reason
        ),
        view: view
      )
      try await replace(circle: circle, outcome: outcome)
      return .success(outcome)
    } catch {
      return .failure(error)
    }
  }

  /// Returns the members every outcome reached.
  private func persistRewrapOutcomes(
    space: String,
    outcomes: [CircleKeyWrapOutcome],
    firstError: (any Error)?
  ) async throws -> Set<String> {
    if let error = firstError {
      if !outcomes.isEmpty {
        try? await store.update(spaceURI: space) { batch in
          for outcome in outcomes {
            Self.applyOutcome(to: &batch, outcome: outcome)
          }
        }
      }
      throw error
    }

    // Every version in range succeeded: persist all outcomes and clear satisfied
    // history-pending entries in a single Keychain write.
    var wrapped: Set<String> = []
    var excluded: Set<String> = []
    for outcome in outcomes {
      wrapped.formUnion(outcome.recipients)
      excluded.formUnion(outcome.excluded.map(\.did))
    }
    let satisfied = wrapped.subtracting(excluded)
    try await store.update(spaceURI: space) { batch in
      for outcome in outcomes {
        Self.applyOutcome(to: &batch, outcome: outcome)
      }
      for (did, reason) in batch.pendingRewraps
      where reason.hasPrefix(Self.historyPendingPrefix) && satisfied.contains(did) {
        batch.clearPendingRewrap(did: did)
      }
    }
    return satisfied
  }
}
