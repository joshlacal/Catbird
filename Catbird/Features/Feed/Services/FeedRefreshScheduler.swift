import Foundation

/// Orders feed refresh candidates by visibility priority and executes off-screen
/// refreshes with bounded concurrency while honoring lifecycle cancellation.
@MainActor
enum FeedRefreshScheduler {
  static let defaultMaxConcurrentRefreshes = 2

  struct Entry<Candidate: Sendable>: Sendable {
    let identifier: String
    let candidate: Candidate
  }

  struct Plan<Candidate: Sendable>: Sendable {
    let active: Entry<Candidate>?
    let remaining: [Entry<Candidate>]

    var orderedEntries: [Entry<Candidate>] {
      if let active {
        return [active] + remaining
      }
      return remaining
    }
  }

  /// Builds a deterministic three-tier refresh plan from a candidate snapshot.
  ///
  /// - Tier 1: most recently accessed feed (`accessOrder.last`)
  /// - Tier 2: other attached feeds in reverse recency order
  /// - Tier 3: remaining unattached retained feeds in reverse recency order
  static func makePlan<Candidate: Sendable>(
    candidates: [String: Candidate],
    accessOrder: [String],
    isAttached: (String) -> Bool
  ) -> Plan<Candidate> {
    var seen = Set<String>()
    var active: Entry<Candidate>?

    if let activeKey = accessOrder.last, let activeCandidate = candidates[activeKey] {
      active = Entry(identifier: activeKey, candidate: activeCandidate)
      seen.insert(activeKey)
    }

    let reversedAccess = Array(accessOrder.reversed())
    let sortedKeys = candidates.keys.sorted()

    var attached = collectEntries(
      keys: reversedAccess,
      candidates: candidates,
      seen: &seen,
      include: isAttached
    )
    attached.append(
      contentsOf: collectEntries(
        keys: sortedKeys,
        candidates: candidates,
        seen: &seen,
        include: isAttached
      )
    )

    var unattached = collectEntries(
      keys: reversedAccess,
      candidates: candidates,
      seen: &seen,
      include: { _ in true }
    )
    unattached.append(
      contentsOf: collectEntries(
        keys: sortedKeys,
        candidates: candidates,
        seen: &seen,
        include: { _ in true }
      )
    )

    return Plan(active: active, remaining: attached + unattached)
  }

  /// Starts tier 1 immediately, then runs remaining feeds in a bounded `TaskGroup`.
  static func run<Candidate: Sendable>(
    plan: Plan<Candidate>,
    maxConcurrency: Int = defaultMaxConcurrentRefreshes,
    isCurrent: @escaping @MainActor @Sendable () -> Bool = { true },
    refresh: @escaping @MainActor @Sendable (Entry<Candidate>) async -> Void
  ) async {
    guard shouldContinue(isCurrent: isCurrent) else { return }

    if let active = plan.active {
      await refresh(active)
    }

    guard shouldContinue(isCurrent: isCurrent), !plan.remaining.isEmpty else { return }

    await runRemaining(
      plan.remaining,
      maxConcurrency: max(1, maxConcurrency),
      isCurrent: isCurrent,
      refresh: refresh
    )
  }

  private static func runRemaining<Candidate: Sendable>(
    _ queue: [Entry<Candidate>],
    maxConcurrency: Int,
    isCurrent: @escaping @MainActor @Sendable () -> Bool,
    refresh: @escaping @MainActor @Sendable (Entry<Candidate>) async -> Void
  ) async {
    var nextIndex = 0

    await withTaskGroup(of: Void.self) { group in
      while nextIndex < queue.count, nextIndex < maxConcurrency {
        guard shouldContinue(isCurrent: isCurrent) else {
          group.cancelAll()
          return
        }
        let entry = queue[nextIndex]
        nextIndex += 1
        enqueue(entry, in: &group, isCurrent: isCurrent, refresh: refresh)
      }

      while await group.next() != nil {
        guard shouldContinue(isCurrent: isCurrent) else {
          group.cancelAll()
          break
        }
        if nextIndex < queue.count {
          let entry = queue[nextIndex]
          nextIndex += 1
          enqueue(entry, in: &group, isCurrent: isCurrent, refresh: refresh)
        }
      }
    }
  }

  private static func enqueue<Candidate: Sendable>(
    _ entry: Entry<Candidate>,
    in group: inout TaskGroup<Void>,
    isCurrent: @escaping @MainActor @Sendable () -> Bool,
    refresh: @escaping @MainActor @Sendable (Entry<Candidate>) async -> Void
  ) {
    group.addTask { @MainActor in
      guard shouldContinue(isCurrent: isCurrent) else { return }
      await refresh(entry)
    }
  }

  private static func collectEntries<Candidate: Sendable>(
    keys: [String],
    candidates: [String: Candidate],
    seen: inout Set<String>,
    include: (String) -> Bool
  ) -> [Entry<Candidate>] {
    var result: [Entry<Candidate>] = []
    for key in keys {
      guard !seen.contains(key), include(key), let candidate = candidates[key] else { continue }
      seen.insert(key)
      result.append(Entry(identifier: key, candidate: candidate))
    }
    return result
  }

  private static func shouldContinue(isCurrent: @MainActor () -> Bool) -> Bool {
    !Task.isCancelled && isCurrent()
  }
}
