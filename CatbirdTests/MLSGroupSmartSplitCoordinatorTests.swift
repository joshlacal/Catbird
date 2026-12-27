import CatbirdMLSCore
import Foundation
import Petrel
import Testing
import os
@testable import Catbird

private struct SmartSplitTestBatchFailure: Error {}

private final class SmartSplitTestClock: Sendable {
  private let currentDate: OSAllocatedUnfairLock<Date>

  init(initial: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
    self.currentDate = OSAllocatedUnfairLock(initialState: initial)
  }

  func now() -> Date {
    currentDate.withLock { $0 }
  }

  func advance(by seconds: TimeInterval) {
    currentDate.withLock { date in
      date = date.addingTimeInterval(seconds)
    }
  }
}

private actor SequencedSmartSplitResolver {
  private var results: [MLSGroupSmartSplitResult]
  private let holdFirstCall: Bool
  private var firstCallStarted: CheckedContinuation<Void, Never>?
  private var firstCallRelease: CheckedContinuation<Void, Never>?
  private(set) var invocationCount = 0

  init(results: [MLSGroupSmartSplitResult], holdFirstCall: Bool = false) {
    self.results = results
    self.holdFirstCall = holdFirstCall
  }

  func resolve(dids: [String], viewerDID: String) async -> MLSGroupSmartSplitResult {
    invocationCount += 1
    let callIndex = invocationCount - 1

    if holdFirstCall, callIndex == 0 {
      firstCallStarted?.resume()
      firstCallStarted = nil
      await withCheckedContinuation { continuation in
        firstCallRelease = continuation
      }
    }

    if callIndex < results.count {
      return results[callIndex]
    }
    return results.last ?? .empty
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

private actor FailingThenSucceedingBatchCounter {
  private(set) var relationshipAttempts = 0
  private(set) var capabilityAttempts = 0
  private let failFirstRelationshipBatch: Bool
  private let failFirstCapabilityLookup: Bool

  init(failFirstRelationshipBatch: Bool = false, failFirstCapabilityLookup: Bool = false) {
    self.failFirstRelationshipBatch = failFirstRelationshipBatch
    self.failFirstCapabilityLookup = failFirstCapabilityLookup
  }

  func nextCapabilityAttempt() -> Bool {
    capabilityAttempts += 1
    return failFirstCapabilityLookup && capabilityAttempts == 1
  }

  func nextRelationshipAttempt() -> Bool {
    relationshipAttempts += 1
    return failFirstRelationshipBatch && relationshipAttempts == 1
  }
}

@Suite("MLS Group Smart Split Coordinator Completeness & Freshness Tests")
struct MLSGroupSmartSplitCoordinatorTests {
  private static let viewerDID = "did:plc:viewer0000000000000001"
  private static let blockedDID = "did:plc:blocked000000000000001"
  private static let followerOnlyDID = "did:plc:follow0000000000000002"

  @Test("A failed or partial 2xx relationship prefill triggers a new lookup on Create", arguments: [false, true])
  @MainActor
  func failedRelationshipBatchInPrefillCausesCreateToResolveAgain(partialResponse: Bool) async {
    let coordinator = MLSGroupSmartSplitCoordinator()
    let counter = FailingThenSucceedingBatchCounter(failFirstRelationshipBatch: true)
    let members = [Self.blockedDID, Self.followerOnlyDID]

    let resolveHandler: MLSGroupSmartSplitCoordinator.ResolveHandler = { dids, viewer in
      await MLSGroupInviteEligibilityResolver.resolve(
        dids: dids,
        viewerDID: viewer,
        fetchCapabilities: { _ in
          [
            Self.blockedDID: MLSChatCapabilityInfo(capability: .capable, allowIncoming: .all),
            Self.followerOnlyDID: MLSChatCapabilityInfo(capability: .capable, allowIncoming: .following)
          ]
        },
        fetchRelationships: { uniqueDIDs, viewerDID in
          let shouldFail = await counter.nextRelationshipAttempt()
          return await MLSGroupInviteEligibilityResolver.fetchRelationshipsWithStatus(
            dids: uniqueDIDs,
            viewerDID: viewerDID
          ) { _, _ in
            if shouldFail {
              guard partialResponse else { throw SmartSplitTestBatchFailure() }
              // Simulate a successful batch missing one selected person. An unrelated
              // row keeps the count unchanged to ensure coverage is checked by DID.
              return [
                Self.followerOnlyDID: .neutral,
                "did:plc:unrelated": .neutral
              ]
            }
            return [
              Self.blockedDID: MLSContactRelationshipSnapshot(targetFollowsViewer: false, isBlocked: true),
              Self.followerOnlyDID: MLSContactRelationshipSnapshot(targetFollowsViewer: true, isBlocked: false)
            ]
          }
        }
      )
    }

    coordinator.schedule(selectionOrder: members, viewerDID: Self.viewerDID, resolve: resolveHandler)
    while coordinator.isResolving {
      await Task.yield()
    }

    #expect(!coordinator.result.isComplete)
    #expect(await counter.relationshipAttempts == 1)

    let creationResult = await coordinator.resolveForCreation(
      selectionOrder: members,
      viewerDID: Self.viewerDID,
      resolve: resolveHandler
    )

    #expect(await counter.relationshipAttempts == 2)
    #expect(creationResult.isComplete)
    #expect(creationResult.excludedBlocked == [Self.blockedDID])
    #expect(creationResult.directNativeInvite == [Self.followerOnlyDID])
    #expect(creationResult.scopedInviteLink.isEmpty)
  }

  @Test("Failed capability lookup in prefill is not reused and Create resolves again")
  @MainActor
  func failedCapabilityLookupInPrefillCausesCreateToResolveAgain() async {
    let coordinator = MLSGroupSmartSplitCoordinator()
    let counter = FailingThenSucceedingBatchCounter(failFirstCapabilityLookup: true)
    let members = [Self.followerOnlyDID]

    let resolveHandler: MLSGroupSmartSplitCoordinator.ResolveHandler = { dids, viewer in
      await MLSGroupInviteEligibilityResolver.resolve(
        dids: dids,
        viewerDID: viewer,
        fetchCapabilities: { _ in
          if await counter.nextCapabilityAttempt() {
            return [
              Self.followerOnlyDID: MLSChatCapabilityInfo(capability: .unknown(.network), allowIncoming: nil)
            ]
          }
          return [
            Self.followerOnlyDID: MLSChatCapabilityInfo(capability: .capable, allowIncoming: .all)
          ]
        },
        fetchRelationships: { _, _ in
          MLSRelationshipBatchResult(
            relationships: [
              Self.followerOnlyDID: MLSContactRelationshipSnapshot(targetFollowsViewer: false, isBlocked: false)
            ],
            allSucceeded: true
          )
        }
      )
    }

    coordinator.schedule(selectionOrder: members, viewerDID: Self.viewerDID, resolve: resolveHandler)
    while coordinator.isResolving {
      await Task.yield()
    }

    #expect(!coordinator.result.isComplete)
    #expect(await counter.capabilityAttempts == 1)

    let creationResult = await coordinator.resolveForCreation(
      selectionOrder: members,
      viewerDID: Self.viewerDID,
      resolve: resolveHandler
    )

    #expect(await counter.capabilityAttempts == 2)
    #expect(creationResult.isComplete)
    #expect(creationResult.directNativeInvite == members)
  }

  @Test("Completed prefill result expires after maxResultAge and Create resolves again")
  @MainActor
  func staleCompletedResultTriggersFreshResolveAtCreation() async {
    let clock = SmartSplitTestClock()
    let coordinator = MLSGroupSmartSplitCoordinator(maxResultAge: 30, now: { clock.now() })
    let members = [Self.followerOnlyDID]
    let complete = MLSGroupSmartSplitResult(
      directNativeInvite: members,
      scopedInviteLink: [],
      excludedAllowIncomingNone: [],
      excludedBlocked: [],
      bucketByDID: [Self.followerOnlyDID: .directNativeInvite],
      isComplete: true
    )
    let resolver = SequencedSmartSplitResolver(results: [complete, complete])

    _ = await coordinator.resolveForCreation(
      selectionOrder: members,
      viewerDID: Self.viewerDID
    ) { dids, viewer in
      await resolver.resolve(dids: dids, viewerDID: viewer)
    }
    #expect(await resolver.invocationCount == 1)

    clock.advance(by: 29)
    _ = await coordinator.resolveForCreation(
      selectionOrder: members,
      viewerDID: Self.viewerDID
    ) { dids, viewer in
      await resolver.resolve(dids: dids, viewerDID: viewer)
    }
    #expect(await resolver.invocationCount == 1)

    clock.advance(by: 1)
    _ = await coordinator.resolveForCreation(
      selectionOrder: members,
      viewerDID: Self.viewerDID
    ) { dids, viewer in
      await resolver.resolve(dids: dids, viewerDID: viewer)
    }
    #expect(await resolver.invocationCount == 2)
  }

  @Test("Invalidating completed result after creation failure forces next Create to resolve again")
  @MainActor
  func invalidatingCompletedResultAfterCreationFailureForcesFreshResolve() async {
    let coordinator = MLSGroupSmartSplitCoordinator()
    let members = [Self.followerOnlyDID]
    let allExcluded = MLSGroupSmartSplitResult(
      directNativeInvite: [],
      scopedInviteLink: [],
      excludedAllowIncomingNone: members,
      excludedBlocked: [],
      bucketByDID: [Self.followerOnlyDID: .excludedAllowIncomingNone],
      isComplete: true
    )
    let nowEligible = MLSGroupSmartSplitResult(
      directNativeInvite: members,
      scopedInviteLink: [],
      excludedAllowIncomingNone: [],
      excludedBlocked: [],
      bucketByDID: [Self.followerOnlyDID: .directNativeInvite],
      isComplete: true
    )
    let resolver = SequencedSmartSplitResolver(results: [allExcluded, nowEligible])

    let first = await coordinator.resolveForCreation(
      selectionOrder: members,
      viewerDID: Self.viewerDID
    ) { dids, viewer in
      await resolver.resolve(dids: dids, viewerDID: viewer)
    }
    #expect(first.totalEligibleCount == 0)
    #expect(await resolver.invocationCount == 1)

    // Mirrors NewConversationView.createMLSGroup clearing the cached result on creation error.
    coordinator.invalidateCompletedResult()

    let retry = await coordinator.resolveForCreation(
      selectionOrder: members,
      viewerDID: Self.viewerDID
    ) { dids, viewer in
      await resolver.resolve(dids: dids, viewerDID: viewer)
    }
    #expect(await resolver.invocationCount == 2)
    #expect(retry.directNativeInvite == members)
  }

  @Test("In-flight prefill finishing incomplete causes Create to resolve again")
  @MainActor
  func inFlightIncompletePrefillCausesCreateToResolveAgain() async {
    let coordinator = MLSGroupSmartSplitCoordinator()
    let members = [Self.followerOnlyDID]
    let incomplete = MLSGroupSmartSplitResult(
      directNativeInvite: [],
      scopedInviteLink: members,
      excludedAllowIncomingNone: [],
      excludedBlocked: [],
      bucketByDID: [Self.followerOnlyDID: .scopedInviteLink],
      isComplete: false
    )
    let complete = MLSGroupSmartSplitResult(
      directNativeInvite: members,
      scopedInviteLink: [],
      excludedAllowIncomingNone: [],
      excludedBlocked: [],
      bucketByDID: [Self.followerOnlyDID: .directNativeInvite],
      isComplete: true
    )
    let resolver = SequencedSmartSplitResolver(results: [incomplete, complete], holdFirstCall: true)

    coordinator.schedule(selectionOrder: members, viewerDID: Self.viewerDID) { dids, viewer in
      await resolver.resolve(dids: dids, viewerDID: viewer)
    }
    await resolver.waitForFirstCall()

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

    #expect(await resolver.invocationCount == 2)
    #expect(resolved.isComplete)
    #expect(resolved.directNativeInvite == members)
  }
}
