import CatbirdMLSCore
import Foundation
import OSLog
import Petrel
import PetrelCatbird

/// The steps behind the owner's member flows. Call them only through
/// `serialized`.
extension CircleKeyManager {
  nonisolated func requireOwner(_ circle: CircleSummary) throws {
    guard try Self.trustedOwner(circle) == ownerDID else { throw CircleError.notAuthorized }
  }

  func serverMembers(_ circle: CircleSummary) async throws -> [DID] {
    try await transport.listMembers(space: circle.uri).map(\.did).filter { $0 != ownerDID }
  }

  /// Maximum number of concurrent operations for bounded task groups (rewrap, recipient checks).
  static let maxConcurrentOperations = 4

  /// Syncs keys other devices wrote and reads the server's member list concurrently.
  func serverView(_ circle: CircleSummary) async throws -> ServerView {
    async let latest = syncRemote(circle: circle, full: false)
    async let members = serverMembers(circle)
    let resolvedLatest = try await latest
    let resolvedMembers = try await members
    return ServerView(members: resolvedMembers, highestKeyVersion: UInt64(max(resolvedLatest, 0)))
  }

  func roster(circle: CircleSummary, view: ServerView) async throws -> CircleRoster {
    try await crypto.circleRoster(
      circleID: circle.circleId.description, serverMemberDIDs: view.memberDIDs,
      serverHighestKeyVersion: view.highestKeyVersion)
  }

  func confirm(
    circle: CircleSummary, view: ServerView, _ confirmation: CircleMemberConfirmation
  ) async throws {
    _ = try await crypto.confirmCircleRoster(
      CircleRosterConfirmRequest(
        circleId: circle.circleId.description,
        spaceUri: circle.uri.uriString(),
        approvedDids: confirmation.approved.map { $0.didString() },
        rejectedDids: confirmation.rejected.map { $0.didString() },
        serverMemberDids: view.memberDIDs,
        newMembersSeeHistory: confirmation.newMembersSeeHistory,
        serverHighestKeyVersion: view.highestKeyVersion
      ))
  }

  func finishAll(circle: CircleSummary, view: ServerView, reason: String, for dids: [DID]) async throws {
    let finished = try await finish(circle: circle, view: view, reason: reason)
    for did in dids { try finished.throwFailure(of: did) }
  }

  func finish(circle: CircleSummary, reason: String) async throws -> Finished {
    try await finish(circle: circle, view: try await serverView(circle), reason: reason)
  }

  /// Brings the server in line with the approved list, in this order:
  /// 1. a version this device wrote and never recorded is recorded;
  /// 2. a version the list owes is created;
  /// 3. each open grant or removal is made on the server and settled.
  /// Stops before 2 when the list needs the owner's confirmation, or while a
  /// key version nobody recorded is unexplained.
  func finish(circle: CircleSummary, view initial: ServerView, reason: String) async throws -> Finished {
    var view = initial
    var known = try await roster(circle: circle, view: view)
    guard known.needsConfirmation == nil else { return Finished(roster: known) }
    var recorded = false
    if let version = known.uncommittedKeyVersion {
      recorded = try await recordIfWritten(circle: circle, version: version)
      if recorded {
        view.noteKeyVersion(version)
        known = try await roster(circle: circle, view: view)
      }
    }
    guard known.unrecordedKeyVersion == nil else { return Finished(roster: known) }
    var current = known.currentKeyVersion
    var created: UInt64?
    if known.needsNewKeyVersion || known.uncommittedKeyVersion != nil {
      let version = try await newKey(circle: circle, reason: reason, view: view)
      view.noteKeyVersion(version)
      current = version
      created = version
    }
    let open = known.members.filter { !$0.settled }
    let failures = await settle(circle: circle, open: open, current: current, created: created, view: &view)
    if recorded || created != nil || !open.isEmpty {
      known = try await roster(circle: circle, view: view)
    }
    return Finished(roster: known, failures: failures, createdKeyVersion: created)
  }

  /// Creates the next key version: wrap, write, read back, keep the key, record
  /// it. The key becomes current on this device only once the server returned
  /// the very record that was sent (D14).
  func newKey(circle: CircleSummary, reason: String, view: ServerView) async throws -> UInt64 {
    let key = try await crypto.generateCircleKey()
    let createdAt = Date()
    let outcome = try await wrap(
      circle: circle, WrapRequest(version: nil, key: key, createdAt: createdAt, reason: reason), view: view)
    guard outcome.createsVersion else { throw CircleError.invalidResponse }
    let version = outcome.keyVersion
    let rkey = Self.rkey(for: version)
    // Another device may have taken this version since the last read.
    guard try await transport.getKeyRecord(space: circle.uri, rkey: rkey) == nil else {
      throw CircleError.keyVersionConflict
    }
    try await put(circle: circle, outcome: outcome)
    guard let stored = try await transport.getKeyRecord(space: circle.uri, rkey: rkey) else {
      throw CircleError.upstreamUnavailable
    }
    // Raw to raw: the served bytes against the FFI's bytes, never typed
    // re-encodings (which would hide a dropped or injected field).
    guard Self.sameJSON(stored.recordJSON, outcome.recordJSON) else {
      logger.error("Circles: key record read-back mismatch; local key not adopted")
      throw CircleError.keyVersionConflict
    }
    try await store.update(spaceURI: circle.uri.uriString()) { batch in
      batch.store(keyVersion: version, circleKey: key, createdAt: createdAt, reason: reason)
      if let cid = stored.cid { batch.setRecordCID(keyVersion: version, cid: cid) }
      Self.applyOutcome(to: &batch, outcome: outcome)
    }
    try await crypto.recordCircleKeyVersion(
      circleID: circle.circleId.description, recordJSON: stored.recordJSON)
    return version
  }

  /// Makes each open decision true on the server. Open grants and open removals
  /// are batched into array-capable PDS calls, falling back to per-member calls
  /// if a batch call fails so valid members still settle. A granted member is
  /// settled only after every version they may read was wrapped to them.
  func settle(
    circle: CircleSummary, open: [CircleRosterMember], current: UInt64, created: UInt64?, view: inout ServerView
  ) async -> [String: any Error] {
    var failures: [String: any Error] = [:]
    var granted: [CircleRosterMember] = []
    var toAdd: [(member: CircleRosterMember, did: DID)] = []
    var toRemove: [(member: CircleRosterMember, did: DID)] = []
    var removedToSettle: [CircleRosterMember] = []

    for member in open {
      do {
        let did = try DID(didString: member.did)
        let listed = view.members.contains(did)
        if member.approved {
          if listed {
            granted.append(member)
          } else {
            toAdd.append((member: member, did: did))
          }
        } else {
          if listed {
            toRemove.append((member: member, did: did))
          } else {
            removedToSettle.append(member)
          }
        }
      } catch {
        logger.info("Circles: a member change is still open: \(error.localizedDescription)")
        failures[member.did] = error
      }
    }

    if toAdd.count > 1 {
      do {
        try await transport.addMembers(space: circle.uri, dids: toAdd.map(\.did))
        for entry in toAdd {
          if !view.members.contains(entry.did) { view.members.append(entry.did) }
          granted.append(entry.member)
        }
      } catch {
        // Batch PDS grant failed; fall back to per-member grants so valid members still settle.
        for entry in toAdd {
          do {
            try await transport.addMember(space: circle.uri, did: entry.did)
            if !view.members.contains(entry.did) { view.members.append(entry.did) }
            granted.append(entry.member)
          } catch {
            logger.info("Circles: a member change is still open: \(error.localizedDescription)")
            failures[entry.member.did] = error
          }
        }
      }
    } else if let entry = toAdd.first {
      do {
        try await transport.addMember(space: circle.uri, did: entry.did)
        if !view.members.contains(entry.did) { view.members.append(entry.did) }
        granted.append(entry.member)
      } catch {
        logger.info("Circles: a member change is still open: \(error.localizedDescription)")
        failures[entry.member.did] = error
      }
    }

    if toRemove.count > 1 {
      do {
        try await transport.removeMembers(space: circle.uri, dids: toRemove.map(\.did))
        let removedSet = Set(toRemove.map(\.did))
        view.members.removeAll { removedSet.contains($0) }
        removedToSettle.append(contentsOf: toRemove.map(\.member))
      } catch {
        // Batch PDS removal failed; fall back to per-member removals so valid removals still settle.
        for entry in toRemove {
          do {
            try await transport.removeMember(space: circle.uri, did: entry.did)
            view.members.removeAll { $0 == entry.did }
            removedToSettle.append(entry.member)
          } catch {
            logger.info("Circles: a member change is still open: \(error.localizedDescription)")
            failures[entry.member.did] = error
          }
        }
      }
    } else if let entry = toRemove.first {
      do {
        try await transport.removeMember(space: circle.uri, did: entry.did)
        view.members.removeAll { $0 == entry.did }
        removedToSettle.append(entry.member)
      } catch {
        logger.info("Circles: a member change is still open: \(error.localizedDescription)")
        failures[entry.member.did] = error
      }
    }

    for member in removedToSettle {
      do {
        try await settle(circle: circle, member)
      } catch {
        logger.info("Circles: a member change is still open: \(error.localizedDescription)")
        failures[member.did] = error
      }
    }

    guard let from = granted.map(\.historyFrom).min() else { return failures }
    do {
      try await rewrap(circle: circle, from: from, current: current, skipping: created, view: view)
      for member in granted { try await settle(circle: circle, member) }
    } catch {
      logger.info("Circles: granted members still wait for their keys: \(error.localizedDescription)")
      for member in granted { failures[member.did] = error }
    }
    return failures
  }

  func settle(circle: CircleSummary, _ member: CircleRosterMember) async throws {
    try await crypto.settleCircleMember(
      circleID: circle.circleId.description, did: member.did, seq: member.seq)
  }

  // MARK: - Wrapping again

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
  func rewrap(
    circle: CircleSummary, from: UInt64, current: UInt64, skipping: UInt64?, view: ServerView,
    reason: String? = nil
  ) async throws {
    guard from <= current else { return }
    // Without it the pass would skip the current version and still succeed.
    try await requireKey(circle: circle, version: current)
    let space = circle.uri.uriString()
    let oldest = Date().addingTimeInterval(-CircleConfiguration.maxRewrapAge)
    let versions = Array(
      try await store.allVersions(spaceURI: space)
        .filter { (from...current).contains($0) && $0 != skipping }
        .sorted(by: >)
        .prefix(CircleConfiguration.maxRewrapVersions)
    )
    var loaded: [(version: UInt64, key: Data, meta: (createdAt: Date, reason: String)?)] = []
    var needsRemoteMeta = false
    for version in versions {
      guard let key = try await store.key(spaceURI: space, keyVersion: version) else { continue }
      let meta = try await store.versionMeta(spaceURI: space, keyVersion: version)
      if meta == nil { needsRemoteMeta = true }
      loaded.append((version: version, key: key, meta: meta))
    }
    let remoteMeta: [UInt64: (createdAt: Date, reason: String)]? =
      needsRemoteMeta ? try await fetchRemoteMeta(circle: circle) : nil
    let candidates: [RewrapCandidate] = loaded.compactMap { entry in
      guard let meta = entry.meta ?? remoteMeta?[entry.version] else { return nil }
      guard entry.version == current || meta.createdAt >= oldest else { return nil }
      return RewrapCandidate(
        version: entry.version, key: entry.key, createdAt: meta.createdAt, reason: reason ?? meta.reason
      )
    }
    guard !candidates.isEmpty else { return }

    let maxConcurrent = Self.maxConcurrentOperations
    var completedOutcomes: [CircleKeyWrapOutcome] = []
    var firstError: (any Error)?

    await withTaskGroup(of: Result<CircleKeyWrapOutcome, any Error>.self) { group in
      var nextIndex = 0
      while nextIndex < min(maxConcurrent, candidates.count) {
        let candidate = candidates[nextIndex]
        group.addTask {
          do {
            try Task.checkCancellation()
            let outcome = try await self.wrap(
              circle: circle,
              WrapRequest(
                version: candidate.version, key: candidate.key,
                createdAt: candidate.createdAt, reason: candidate.reason),
              view: view
            )
            try await self.replace(circle: circle, outcome: outcome)
            return .success(outcome)
          } catch {
            return .failure(error)
          }
        }
        nextIndex += 1
      }

      while let result = await group.next() {
        switch result {
        case .success(let outcome):
          completedOutcomes.append(outcome)
          if firstError == nil && nextIndex < candidates.count {
            let candidate = candidates[nextIndex]
            group.addTask {
              do {
                try Task.checkCancellation()
                let outcome = try await self.wrap(
                  circle: circle,
                  WrapRequest(
                    version: candidate.version, key: candidate.key,
                    createdAt: candidate.createdAt, reason: candidate.reason),
                  view: view
                )
                try await self.replace(circle: circle, outcome: outcome)
                return .success(outcome)
              } catch {
                return .failure(error)
              }
            }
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
    if let error = firstError {
      if !sortedOutcomes.isEmpty {
        try? await store.update(spaceURI: space) { batch in
          for outcome in sortedOutcomes {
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
    for outcome in sortedOutcomes {
      wrapped.formUnion(outcome.recipients)
      excluded.formUnion(outcome.excluded.map(\.did))
    }
    let satisfied = wrapped.subtracting(excluded)
    try await store.update(spaceURI: space) { batch in
      for outcome in sortedOutcomes {
        Self.applyOutcome(to: &batch, outcome: outcome)
      }
      for (did, reason) in batch.pendingRewraps
      where reason.hasPrefix(Self.historyPendingPrefix) && satisfied.contains(did) {
        batch.clearPendingRewrap(did: did)
      }
    }
  }

  /// Rules 5–6. Returns whether the current version was written again.
  func rewrapAfterEpochChange(
    circle: CircleSummary, roster: CircleRoster, view: ServerView
  ) async throws -> Bool {
    let space = circle.uri.uriString()
    let version = roster.currentKeyVersion
    guard let key = try await store.key(spaceURI: space, keyVersion: version),
      let meta = try await store.versionMeta(spaceURI: space, keyVersion: version)
    else { return false }
    func write(_ outcome: CircleKeyWrapOutcome, reason: String) async throws {
      try await replace(circle: circle, outcome: outcome)
      try await store.update(spaceURI: space) { batch in
        batch.store(keyVersion: version, circleKey: key, createdAt: meta.createdAt, reason: reason)
        Self.applyOutcome(to: &batch, outcome: outcome)
      }
    }
    if let storedHead = try await store.senderEpochHead(spaceURI: space, keyVersion: version) {
      let fresh = try await wrap(
        circle: circle, WrapRequest(version: version, key: key, createdAt: meta.createdAt, reason: "ownerEpochRotated"),
        view: view)
      if let freshHead = Self.senderEpochHead(fromRecordJSON: fresh.recordJSON), freshHead != storedHead {
        try await write(fresh, reason: "ownerEpochRotated")
        return true
      }
    } else {
      logger.warning("Circles: no stored owner epoch head for the current key version; skipping rule 5 check")
    }
    let last = try await store.lastRewrapAt(spaceURI: space)
    guard last.map({ Date().timeIntervalSince($0) >= Self.weeklyRewrapInterval }) ?? true else { return false }
    let outcome = try await wrap(
      circle: circle, WrapRequest(version: version, key: key, createdAt: meta.createdAt, reason: "memberEpochRotated"),
      view: view)
    try await write(outcome, reason: "memberEpochRotated")
    return true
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

  // MARK: - Records

  /// `version` nil creates the next one.
  struct WrapRequest: Sendable {
    let version: UInt64?
    let key: Data
    let createdAt: Date
    let reason: String
  }

  /// The server's member list goes along
  /// unchanged; who receives the key is decided from the approved list.
  func wrap(circle: CircleSummary, _ request: WrapRequest, view: ServerView) async throws -> CircleKeyWrapOutcome {
    try await crypto.wrapCircleKey(
      circleID: circle.circleId.description,
      keyVersion: request.version,
      spaceURI: circle.uri.uriString(),
      reason: request.reason,
      serverMemberDIDs: view.memberDIDs,
      serverHighestKeyVersion: view.highestKeyVersion,
      circleKey: request.key,
      createdAt: request.createdAt
    )
  }

  /// Writes an existing version again. The write replaces the whole record, so
  /// it does not happen when it would drop a member who has this version and
  /// whose keys just could not be looked up; the next run tries again.
  func replace(circle: CircleSummary, outcome: CircleKeyWrapOutcome) async throws {
    guard try await !dropsCoveredMember(circle: circle, outcome: outcome) else {
      logger.notice("Circles: a member's keys could not be looked up; keeping the key record as it is")
      throw CircleError.upstreamUnavailable
    }
    try await put(circle: circle, outcome: outcome)
  }

  /// The record does not name its recipients, so the approved list says who has
  /// this version: a settled member it is meant for, unless this device queued
  /// them because an earlier wrap already left them out.
  private func dropsCoveredMember(circle: CircleSummary, outcome: CircleKeyWrapOutcome) async throws -> Bool {
    let unreachable = Set(outcome.excluded.filter { $0.reason != Self.noPublishedEpoch }.map(\.did))
    guard !unreachable.isEmpty else { return false }
    let circleID = circle.circleId.description
    guard let members = try await crypto.cachedCircleMembers(circleID: circleID) else { return true }
    let space = circle.uri.uriString()
    let isCurrent = try await store.latestVersion(spaceURI: space) == outcome.keyVersion
    let queued = try await store.pendingRewraps(spaceURI: space)
      .filter { $0.reason.hasPrefix(Self.historyPendingPrefix) != isCurrent }
    let leftOut = Set(queued.map(\.did))
    return members.contains {
      $0.approved && $0.settled && $0.historyFrom <= outcome.keyVersion
        && unreachable.contains($0.did) && !leftOut.contains($0.did)
    }
  }

  func put(circle: CircleSummary, outcome: CircleKeyWrapOutcome) async throws {
    // One record per version, always at the canonical rkey (spec §4.2, D8).
    guard outcome.rkey == Self.rkey(for: outcome.keyVersion) else { throw CircleError.invalidResponse }
    _ = try await transport.putKeyRecord(space: circle.uri, rkey: outcome.rkey, recordJSON: outcome.recordJSON)
  }

  /// Persists the record's owner epoch head and updates the pending list.
  /// Members the wrap left out are queued (D15): for the current version by
  /// reason, for an older one with `historyRewrapPending`. A wrap of the
  /// current version clears a member's plain entry; a history entry is cleared
  /// only after a complete pass (`rewrap`).
  static func applyOutcome(to batch: inout CircleSpaceUpdate, outcome: CircleKeyWrapOutcome) {
    let version = outcome.keyVersion
    if let head = senderEpochHead(fromRecordJSON: outcome.recordJSON) {
      batch.setSenderEpochHead(keyVersion: version, head: head)
    }
    let isCurrent = batch.latestVersion == version
    let existing = batch.pendingRewraps
    for member in outcome.excluded {
      let keepsHistory = existing[member.did]?.hasPrefix(historyPendingPrefix) ?? false
      batch.setPendingRewrap(
        did: member.did, reason: isCurrent && !keepsHistory ? member.reason : historyPendingPrefix + member.reason)
    }
    guard isCurrent else { return }
    for did in outcome.recipients {
      if let reason = existing[did], !reason.hasPrefix(historyPendingPrefix) { batch.clearPendingRewrap(did: did) }
    }
    batch.setLastRewrapAt(Date())
  }
}
