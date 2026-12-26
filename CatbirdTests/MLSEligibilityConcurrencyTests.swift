import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("MLS Group Invite Eligibility Concurrency & Prefill Reuse Tests")
struct MLSEligibilityConcurrencyTests {
  private static let viewerDID = "did:plc:viewer0000000000000001"

  private struct ChunkFailure: Error {}

  /// Tracks concurrent chunk execution and enforces an arrival barrier.
  private actor ConcurrentChunkTracker {
    private let expectedConcurrent: Int
    private let failingDID: String?
    private var activeCount = 0
    private var arrivedCount = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var maxObservedConcurrency = 0
    private(set) var chunkSizes: [Int] = []

    init(expectedConcurrent: Int, failingDID: String? = nil) {
      self.expectedConcurrent = expectedConcurrent
      self.failingDID = failingDID
    }

    func fetch(others: [ATIdentifier]) async throws -> [String: MLSContactRelationshipSnapshot] {
      chunkSizes.append(others.count)

      activeCount += 1
      if activeCount > maxObservedConcurrency {
        maxObservedConcurrency = activeCount
      }
      arrivedCount += 1

      if arrivedCount < expectedConcurrent {
        await withCheckedContinuation { continuation in
          waiters.append(continuation)
        }
      } else if !waiters.isEmpty {
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
          waiter.resume()
        }
      }

      defer { activeCount -= 1 }

      let chunkDIDs: [String] = others.compactMap { identifier in
        if case .did(let did) = identifier {
          return did.didString()
        }
        return nil
      }
      if let failingDID, chunkDIDs.contains(failingDID) {
        throw ChunkFailure()
      }

      var result: [String: MLSContactRelationshipSnapshot] = [:]
      for did in chunkDIDs {
        result[did] = MLSContactRelationshipSnapshot(
          targetFollowsViewer: true,
          isBlocked: false
        )
      }
      return result
    }
  }

  /// Controls an async Smart Split resolver for testing prefill reuse and invalidation.
  private actor ControlledSmartSplitResolver {
    private let holdFirstCall: Bool
    private var firstCallStarted: CheckedContinuation<Void, Never>?
    private var firstCallRelease: CheckedContinuation<Void, Never>?
    private(set) var invocationCount = 0
    private(set) var recordedCalls: [(dids: [String], viewerDID: String)] = []

    init(holdFirstCall: Bool = false) {
      self.holdFirstCall = holdFirstCall
    }

    func resolve(dids: [String], viewerDID: String) async -> MLSGroupSmartSplitResult {
      invocationCount += 1
      let callNumber = invocationCount
      recordedCalls.append((dids: dids, viewerDID: viewerDID))

      if holdFirstCall, callNumber == 1 {
        firstCallStarted?.resume()
        firstCallStarted = nil
        await withCheckedContinuation { continuation in
          firstCallRelease = continuation
        }
      }

      return MLSGroupSmartSplitResult(
        directNativeInvite: dids,
        scopedInviteLink: [],
        excludedAllowIncomingNone: [],
        excludedBlocked: [],
        bucketByDID: Dictionary(uniqueKeysWithValues: dids.map { ($0, .directNativeInvite) })
      )
    }

    func waitForFirstCall() async {
      if invocationCount > 0 { return }
      await withCheckedContinuation { continuation in
        firstCallStarted = continuation
      }
    }

    func releaseFirstCall() {
      firstCallRelease?.resume()
      firstCallRelease = nil
    }
  }

  // MARK: - Concurrent Relationship Batches

  @Test("fetchRelationships runs multiple 30-DID chunks concurrently up to the worker cap")
  func fetchRelationshipsRunsChunksConcurrently() async {
    let dids = (1...99).map { index in
      String(format: "did:plc:member%018d", index)
    }
    // 99 DIDs split into 4 chunks (30, 30, 30, 9); all 4 must reach the barrier concurrently.
    let tracker = ConcurrentChunkTracker(expectedConcurrent: 4)

    let batch = await MLSGroupInviteEligibilityResolver.fetchRelationshipsWithStatus(
      dids: dids,
      viewerDID: Self.viewerDID,
      maxConcurrentBatches: 4
    ) { _, others in
      try await tracker.fetch(others: others)
    }
    let relationships = batch.relationships

    let chunkSizes = await tracker.chunkSizes
    let peakConcurrency = await tracker.maxObservedConcurrency

    #expect(batch.allSucceeded)
    #expect(chunkSizes.count == 4)
    #expect(chunkSizes.allSatisfy { $0 <= MLSGroupSmartSplit.relationshipBatchLimit })
    #expect(chunkSizes.reduce(0, +) == 99)
    #expect(peakConcurrency == 4)
    #expect(relationships.count == 99)
    for did in dids {
      #expect(relationships[did] == MLSContactRelationshipSnapshot(targetFollowsViewer: true, isBlocked: false))
    }
  }

  @Test("fetchRelationships preserves valid relationships from other chunks when one chunk fails")
  func fetchRelationshipsPreservesPartialSuccessOnChunkFailure() async {
    let dids = (1...65).map { index in
      String(format: "did:plc:member%018d", index)
    }
    // 65 DIDs split into 3 chunks (30, 30, 5); fail the second 30-DID chunk, keep the other 35 DIDs.
    let tracker = ConcurrentChunkTracker(expectedConcurrent: 3, failingDID: dids[30])

    let batch = await MLSGroupInviteEligibilityResolver.fetchRelationshipsWithStatus(
      dids: dids,
      viewerDID: Self.viewerDID,
      maxConcurrentBatches: 4
    ) { _, others in
      try await tracker.fetch(others: others)
    }
    let relationships = batch.relationships

    let chunkSizes = await tracker.chunkSizes
    #expect(!batch.allSucceeded)
    #expect(chunkSizes.count == 3)
    #expect(relationships.count == 35)
    #expect(relationships[dids[0]] != nil)
    #expect(relationships[dids[30]] == nil)
    #expect(relationships[dids[64]] != nil)
  }

  // MARK: - Smart Split Prefill Reuse

  @Test("Coordinator reuses completed prefill result when selectionOrder and viewerDID match")
  @MainActor
  func coordinatorReusesCompletedPrefillResult() async {
    let coordinator = MLSGroupSmartSplitCoordinator()
    let resolver = ControlledSmartSplitResolver()
    let members = ["did:plc:alice0000000000000001", "did:plc:bob000000000000000002"]

    coordinator.schedule(selectionOrder: members, viewerDID: Self.viewerDID) { dids, viewer in
      await resolver.resolve(dids: dids, viewerDID: viewer)
    }
    // Wait for prefill resolution to complete, then create with the same snapshot.
    let firstResult = await coordinator.resolveForCreation(
      selectionOrder: members,
      viewerDID: Self.viewerDID
    ) { dids, viewer in
      await resolver.resolve(dids: dids, viewerDID: viewer)
    }
    let secondResult = await coordinator.resolveForCreation(
      selectionOrder: members,
      viewerDID: Self.viewerDID
    ) { dids, viewer in
      await resolver.resolve(dids: dids, viewerDID: viewer)
    }

    #expect(firstResult.directNativeInvite == members)
    #expect(secondResult == firstResult)
    #expect(await resolver.invocationCount == 1)
  }

  @Test("Coordinator awaits matching in-flight prefill task without starting a duplicate resolve")
  @MainActor
  func coordinatorAwaitsMatchingInFlightPrefillTask() async {
    let coordinator = MLSGroupSmartSplitCoordinator()
    let resolver = ControlledSmartSplitResolver(holdFirstCall: true)
    let members = ["did:plc:alice0000000000000001", "did:plc:bob000000000000000002"]

    coordinator.schedule(selectionOrder: members, viewerDID: Self.viewerDID) { dids, viewer in
      await resolver.resolve(dids: dids, viewerDID: viewer)
    }
    await resolver.waitForFirstCall()

    // Duplicate schedule (e.g. SwiftUI onChange after applyGroupPrefill) must not restart.
    coordinator.schedule(selectionOrder: members, viewerDID: Self.viewerDID) { dids, viewer in
      await resolver.resolve(dids: dids, viewerDID: viewer)
    }

    let creationTask = Task { @MainActor in
      await coordinator.resolveForCreation(
        selectionOrder: members,
        viewerDID: Self.viewerDID
      ) { dids, viewer in
        await resolver.resolve(dids: dids, viewerDID: viewer)
      }
    }

    await resolver.releaseFirstCall()
    let resolved = await creationTask.value

    #expect(resolved.directNativeInvite == members)
    #expect(coordinator.result == resolved)
    #expect(!coordinator.isResolving)
    #expect(await resolver.invocationCount == 1)
  }

  @Test("Coordinator triggers a fresh resolve when selectionOrder or viewerDID changes")
  @MainActor
  func coordinatorTriggersFreshResolveWhenSelectionOrViewerChanges() async {
    let coordinator = MLSGroupSmartSplitCoordinator()
    let resolver = ControlledSmartSplitResolver()
    let initialMembers = ["did:plc:alice0000000000000001"]
    let updatedMembers = ["did:plc:alice0000000000000001", "did:plc:carol0000000000000003"]
    let otherViewer = "did:plc:viewer0000000000000002"

    _ = await coordinator.resolveForCreation(
      selectionOrder: initialMembers,
      viewerDID: Self.viewerDID
    ) { dids, viewer in
      await resolver.resolve(dids: dids, viewerDID: viewer)
    }
    #expect(await resolver.invocationCount == 1)

    let selectionChanged = await coordinator.resolveForCreation(
      selectionOrder: updatedMembers,
      viewerDID: Self.viewerDID
    ) { dids, viewer in
      await resolver.resolve(dids: dids, viewerDID: viewer)
    }
    #expect(selectionChanged.directNativeInvite == updatedMembers)
    #expect(await resolver.invocationCount == 2)

    let viewerChanged = await coordinator.resolveForCreation(
      selectionOrder: updatedMembers,
      viewerDID: otherViewer
    ) { dids, viewer in
      await resolver.resolve(dids: dids, viewerDID: viewer)
    }
    #expect(viewerChanged.directNativeInvite == updatedMembers)
    #expect(await resolver.invocationCount == 3)
  }
}
