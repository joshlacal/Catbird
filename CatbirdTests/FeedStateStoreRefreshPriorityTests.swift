import Foundation
import Petrel
import SwiftUI
import Testing

#if os(iOS)
  import UIKit
#endif

@testable import Catbird

@Suite("Feed refresh priority and bounded concurrency")
@MainActor
struct FeedStateStoreRefreshPriorityTests {
  private let start = Date(timeIntervalSince1970: 1_700_000_000)

  @Test("Priority order places active feed first, then attached feeds, then unattached feeds in reverse recency")
  func priorityOrderFollowsThreeTiers() {
    let candidates = ["feed-1": 1, "feed-2": 2, "feed-3": 3, "feed-4": 4, "feed-5": 5]
    let accessOrder = ["feed-1", "feed-2", "feed-3", "feed-4", "feed-5"]
    let attached: Set<String> = ["feed-2", "feed-4", "feed-5"]

    let plan = FeedRefreshScheduler.makePlan(
      candidates: candidates,
      accessOrder: accessOrder,
      isAttached: { attached.contains($0) }
    )

    #expect(plan.active?.identifier == "feed-5")
    #expect(plan.remaining.map(\.identifier) == ["feed-4", "feed-2", "feed-3", "feed-1"])
    #expect(plan.orderedEntries.map(\.identifier) == ["feed-5", "feed-4", "feed-2", "feed-3", "feed-1"])
  }

  @Test("Active feed remains tier 1 when unattached, and filtered active feeds leave tier 2 ahead of tier 3")
  func activeFeedUnattachedOrFiltered() {
    let accessOrder = ["feed-1", "feed-2", "feed-3", "feed-4"]
    let attached: Set<String> = ["feed-2"]

    let unattachedActivePlan = FeedRefreshScheduler.makePlan(
      candidates: ["feed-1": 1, "feed-2": 2, "feed-3": 3, "feed-4": 4],
      accessOrder: accessOrder,
      isAttached: { attached.contains($0) }
    )
    #expect(unattachedActivePlan.active?.identifier == "feed-4")
    #expect(unattachedActivePlan.remaining.map(\.identifier) == ["feed-2", "feed-3", "feed-1"])

    let filteredActivePlan = FeedRefreshScheduler.makePlan(
      candidates: ["feed-1": 1, "feed-2": 2, "feed-3": 3],
      accessOrder: accessOrder,
      isAttached: { attached.contains($0) }
    )
    #expect(filteredActivePlan.active == nil)
    #expect(filteredActivePlan.remaining.map(\.identifier) == ["feed-2", "feed-3", "feed-1"])
  }

  @Test("Active feed starts before off-screen feeds, and attached feeds start ahead of unattached feeds")
  func activeStartsFirstAndAttachedAheadOfUnattached() async {
    let keys = ["unattached-old", "attached-window", "unattached-recent", "active-feed"]
    let candidates = Dictionary(uniqueKeysWithValues: keys.map { ($0, $0) })
    let attached: Set<String> = ["attached-window", "active-feed"]
    let plan = FeedRefreshScheduler.makePlan(
      candidates: candidates,
      accessOrder: keys,
      isAttached: { attached.contains($0) }
    )

    let probe = RefreshTestProbe()
    let activeStarted = RefreshTestGate()
    let releaseActive = RefreshTestGate()
    let attachedStarted = RefreshTestGate()
    let releaseAttached = RefreshTestGate()
    defer {
      releaseActive.open()
      releaseAttached.open()
    }

    let runTask = Task { @MainActor in
      await FeedRefreshScheduler.run(plan: plan, maxConcurrency: 2) { entry in
        probe.recordStart(entry.identifier)
        if entry.identifier == "active-feed" {
          activeStarted.open()
          await releaseActive.wait()
        } else if entry.identifier == "attached-window" {
          attachedStarted.open()
          await releaseAttached.wait()
        }
      }
    }

    await activeStarted.wait()
    #expect(probe.started == ["active-feed"], "Active feed must start before any off-screen feed")

    releaseActive.open()
    await attachedStarted.wait()
    #expect(probe.started.first == "active-feed")
    #expect(probe.started.count >= 2 && probe.started[1] == "attached-window")

    releaseAttached.open()
    await runTask.value
    #expect(probe.started.count == 4)
    let attachedIndex = probe.started.firstIndex(of: "attached-window") ?? .max
    let oldestUnattachedIndex = probe.started.firstIndex(of: "unattached-old") ?? -1
    #expect(attachedIndex < oldestUnattachedIndex)
  }

  @Test("Off-screen refreshes run concurrently up to the configured cap", arguments: [2, 3])
  func boundedConcurrencyRespectsCap(cap: Int) async {
    let keys = ["active", "off-1", "off-2", "off-3", "off-4", "off-5"]
    let candidates = Dictionary(uniqueKeysWithValues: keys.map { ($0, $0) })
    let plan = FeedRefreshScheduler.makePlan(
      candidates: candidates,
      accessOrder: Array(keys.reversed()),
      isAttached: { $0 == "active" }
    )

    let probe = RefreshTestProbe()
    let capReached = RefreshTestGate()
    defer { probe.releaseAll() }

    let runTask = Task { @MainActor in
      await FeedRefreshScheduler.run(plan: plan, maxConcurrency: cap) { entry in
        if entry.identifier == "active" {
          probe.recordCompleted(entry.identifier)
          return
        }
        let gate = probe.beginOffScreen()
        if probe.inFlight == cap { capReached.open() }
        await gate.wait()
        probe.endOffScreen(entry.identifier)
      }
    }

    await capReached.wait()
    #expect(probe.inFlight == cap)
    #expect(probe.maxObservedInFlight == cap)

    while probe.completed.count < keys.count {
      probe.releaseNext()
      await Task.yield()
    }

    await runTask.value
    #expect(probe.maxObservedInFlight == cap)
    #expect(probe.completed.count == keys.count)
  }

  private func makeActiveTransition(
    probe: RefreshTestProbe,
    scene: UUID,
    backgroundDuration: TimeInterval
  ) throws -> FeedSceneLifecycle.Transition {
    _ = probe.lifecycle.register(scene, phase: .active, now: start)
    _ = probe.lifecycle.update(.background, for: scene, now: start)
    let transition = probe.lifecycle.update(
      .active, for: scene, now: start.addingTimeInterval(backgroundDuration)
    )
    return try #require(transition)
  }

  @Test("Superseding scene transition cancels in-flight refreshes and skips queued feeds")
  func supersedingTransitionCancelsRemainingRefreshes() async throws {
    let probe = RefreshTestProbe()
    let scene = UUID()
    let activeTransition = try makeActiveTransition(probe: probe, scene: scene, backgroundDuration: 1801)
    let keys = ["off-4", "off-3", "off-2", "off-1", "active"]
    let plan = FeedRefreshScheduler.makePlan(
      candidates: Dictionary(uniqueKeysWithValues: keys.map { ($0, $0) }),
      accessOrder: keys,
      isAttached: { $0 == "active" }
    )
    let firstBatchStarted = RefreshTestGate()
    let releaseFirst = RefreshTestGate()
    let releaseSecond = RefreshTestGate()
    defer {
      releaseFirst.open()
      releaseSecond.open()
    }

    let runTask = Task { @MainActor in
      await FeedRefreshScheduler.run(
        plan: plan,
        maxConcurrency: 2,
        isCurrent: { probe.lifecycle.isCurrent(activeTransition) }
      ) { entry in
        probe.recordStart(entry.identifier)
        guard entry.identifier != "active" else { return }
        probe.offScreenStartedCount += 1
        if probe.offScreenStartedCount == 2 { firstBatchStarted.open() }
        if entry.identifier == "off-1" {
          await releaseFirst.wait()
        } else {
          await releaseSecond.wait()
          probe.sawCancellation = Task.isCancelled || !probe.lifecycle.isCurrent(activeTransition)
        }
      }
    }

    await firstBatchStarted.wait()
    #expect(probe.started == ["active", "off-1", "off-2"])
    _ = probe.lifecycle.update(.background, for: scene, now: start.addingTimeInterval(1802))
    #expect(!probe.lifecycle.isCurrent(activeTransition))
    releaseFirst.open()
    releaseSecond.open()
    await runTask.value
    #expect(probe.sawCancellation && !probe.started.contains("off-3") && !probe.started.contains("off-4"))
  }

  @Test("Non-disruptive check aborts before backgroundRefresh when transition becomes stale")
  func nonDisruptiveCheckRechecksTransitionBeforeBackgroundRefresh() async throws {
    let probe = RefreshTestProbe()
    let scene = UUID()
    let activeTransition = try makeActiveTransition(
      probe: probe, scene: scene, backgroundDuration: 700
    )

    let plan = FeedRefreshScheduler.makePlan(
      candidates: ["active": "active"],
      accessOrder: ["active"],
      isAttached: { $0 == "active" }
    )

    let checkStarted = RefreshTestGate()
    let finishCheck = RefreshTestGate()
    defer { finishCheck.open() }

    let runTask = Task { @MainActor in
      await FeedRefreshScheduler.run(
        plan: plan,
        isCurrent: { probe.lifecycle.isCurrent(activeTransition) }
      ) { _ in
        guard probe.lifecycle.isCurrent(activeTransition) else { return }
        checkStarted.open()
        await finishCheck.wait()
        guard !Task.isCancelled, probe.lifecycle.isCurrent(activeTransition) else { return }
        probe.backgroundRefreshCount += 1
      }
    }

    await checkStarted.wait()
    _ = probe.lifecycle.update(.background, for: scene, now: start.addingTimeInterval(701))
    finishCheck.open()
    await runTask.value

    #expect(probe.backgroundRefreshCount == 0)
  }
}

#if os(iOS)
  @Suite("FeedStateStore refresh plan integration", .serialized)
  @MainActor
  struct FeedStateStoreRefreshPlanIntegrationTests {
    @Test("FeedStateStore snapshots prioritized managers and survives concurrent clear or memory warning")
    func storePrioritizedPlanSnapshotsSafely() async throws {
      let store = FeedStateStore.shared
      let client = await ATProtoClient(
        baseURL: try #require(URL(string: "https://feed-refresh-priority.invalid"))
      )
      let appState = AppState(
        userDID: "did:plc:feedrefreshpriority",
        client: client,
        regulatoryChecker: NoAgePrompt()
      )
      let feeds = (0..<4).map { FetchType.author("did:plc:priorityfeed\($0)") }
      var leases: [FeedStateLease] = []
      defer {
        leases.forEach { $0.release() }
        feeds.forEach { store.clearStateManager(for: $0.identifier) }
        appState.cleanup()
      }

      let managers = feeds.map { store.stateManager(for: $0, appState: appState) }
      let windowLease = FeedStateLease(store: store)
      windowLease.hold(managers[1])
      leases.append(windowLease)

      let activeLease = FeedStateLease(store: store)
      activeLease.hold(managers[3])
      leases.append(activeLease)

      let plan = store.prioritizedRefreshPlan()
      #expect(plan.active?.identifier == managers[3].cacheKey)
      #expect(
        plan.remaining.map(\.identifier) == [
          managers[1].cacheKey,
          managers[2].cacheKey,
          managers[0].cacheKey
        ]
      )

      store.handleMemoryWarning()
      #expect(managers[0].isCleanedUp && managers[2].isCleanedUp)
      #expect(!managers[1].isCleanedUp && !managers[3].isCleanedUp)
      #expect(plan.orderedEntries.count == 4)

      store.clearAllStateManagers()
      #expect(managers[1].isCleanedUp && managers[3].isCleanedUp)
      #expect(plan.orderedEntries.count == 4)
    }

    private struct NoAgePrompt: AgeRegulatoryChecking {
      func preflight() async -> PlatformAgeSignal { .none }
      func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
    }
  }
#endif

@MainActor
private final class RefreshTestProbe {
  var lifecycle = FeedSceneLifecycle()
  private(set) var started: [String] = []
  private(set) var inFlight = 0
  private(set) var maxObservedInFlight = 0
  private(set) var completed: [String] = []
  var offScreenStartedCount = 0
  var sawCancellation = false
  var backgroundRefreshCount = 0
  private var pendingGates: [RefreshTestGate] = []

  func recordStart(_ identifier: String) {
    started.append(identifier)
  }

  func beginOffScreen() -> RefreshTestGate {
    inFlight += 1
    maxObservedInFlight = max(maxObservedInFlight, inFlight)
    let gate = RefreshTestGate()
    pendingGates.append(gate)
    return gate
  }

  func endOffScreen(_ identifier: String) {
    inFlight -= 1
    completed.append(identifier)
  }

  func recordCompleted(_ identifier: String) {
    completed.append(identifier)
  }

  func releaseNext() {
    guard !pendingGates.isEmpty else { return }
    pendingGates.removeFirst().open()
  }

  func releaseAll() {
    let gates = pendingGates
    pendingGates.removeAll()
    for gate in gates {
      gate.open()
    }
  }
}

@MainActor
private final class RefreshTestGate {
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    guard !isOpen else { return }
    await withCheckedContinuation { continuation in
      self.waiters.append(continuation)
    }
  }

  func open() {
    isOpen = true
    let pending = waiters
    waiters.removeAll()
    for continuation in pending {
      continuation.resume()
    }
  }
}
