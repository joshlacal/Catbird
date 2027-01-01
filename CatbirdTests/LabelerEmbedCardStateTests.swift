import Foundation
import Petrel
import Testing

@testable import Catbird

@MainActor
private final class LabelerEmbedAsyncGate<Value: Sendable> {
  private var continuation: CheckedContinuation<Value, any Error>?
  private var startWaiter: CheckedContinuation<Void, Never>?
  private var hasStarted = false

  func wait() async throws -> Value {
    hasStarted = true
    startWaiter?.resume()
    startWaiter = nil
    return try await withCheckedThrowingContinuation { continuation in
      self.continuation = continuation
    }
  }

  func waitUntilStarted() async {
    if hasStarted { return }
    await withCheckedContinuation { continuation in
      self.startWaiter = continuation
    }
  }

  func finish(returning value: Value) {
    continuation?.resume(returning: value)
    continuation = nil
  }

  func finish(throwing error: any Error) {
    continuation?.resume(throwing: error)
    continuation = nil
  }
}

private struct LabelerEmbedTestError: Error {}

@Suite("Labeler embed card state")
@MainActor
struct LabelerEmbedCardStateTests {
  private static let accountOne = "did:plc:account-one"
  private static let accountTwo = "did:plc:account-two"
  private static let serviceAURI = "at://did:plc:labeler-a/app.bsky.labeler.service/self"
  private static let serviceBURI = "at://did:plc:labeler-b/app.bsky.labeler.service/self"

  private static func makeSnapshot(
    account: String,
    serviceURI: String,
    likeURI: ATProtocolURI?,
    count: Int
  ) -> LabelerEmbedCardSnapshot {
    LabelerEmbedCardSnapshot(
      identity: LabelerEmbedCardIdentity(accountDID: account, labelerURI: serviceURI),
      likeRecordURI: likeURI,
      likeCount: count
    )
  }

  @Test("Switching to service B while a like for service A is pending keeps B's like and enabled controls")
  func switchingServiceWhileLikeIsPending() async throws {
    let likeForA = try ATProtocolURI(uriString: "at://did:plc:account-one/app.bsky.feed.like/service-a")
    let likeForB = try ATProtocolURI(uriString: "at://did:plc:account-one/app.bsky.feed.like/service-b")
    let snapshotA = Self.makeSnapshot(account: Self.accountOne, serviceURI: Self.serviceAURI, likeURI: nil, count: 4)
    let snapshotB = Self.makeSnapshot(
      account: Self.accountOne, serviceURI: Self.serviceBURI, likeURI: likeForB, count: 19
    )

    let state = LabelerEmbedCardState(likeRecordURI: snapshotA.likeRecordURI, likeCount: snapshotA.likeCount)
    let gateA = LabelerEmbedAsyncGate<LabelerEmbedLikeOutcome>()
    var failures: [String] = []

    let taskA = state.toggleLike(
      shouldLike: true,
      snapshot: snapshotA,
      onFailure: { failures.append($0) },
      operation: { _ in try await gateA.wait() }
    )
    await gateA.waitUntilStarted()
    #expect(state.isLikeBusy(for: snapshotA.identity))
    #expect(state.displayedLikeCount(for: snapshotA) == 5)

    state.sync(to: snapshotB)
    #expect(state.isLiked(for: snapshotB))
    #expect(state.likeRecordURI == likeForB)
    #expect(state.displayedLikeCount(for: snapshotB) == 19)
    #expect(!state.isLikeBusy(for: snapshotB.identity))
    #expect(!state.isSubscriptionBusy(for: snapshotB.identity))

    gateA.finish(returning: .liked(likeForA))
    await taskA?.value

    #expect(state.isLiked(for: snapshotB))
    #expect(state.likeRecordURI == likeForB)
    #expect(state.displayedLikeCount(for: snapshotB) == 19)
    #expect(!state.isLikeBusy(for: snapshotB.identity))
    #expect(!state.isSubscriptionBusy(for: snapshotB.identity))
    #expect(failures.isEmpty)
  }

  @Test("Service B controls remain interactive after service A's delayed like completes")
  func controlsRemainInteractiveAfterServiceSwitch() async throws {
    let likeForA = try ATProtocolURI(uriString: "at://did:plc:account-one/app.bsky.feed.like/service-a")
    let likeForB = try ATProtocolURI(uriString: "at://did:plc:account-one/app.bsky.feed.like/service-b")
    let snapshotA = Self.makeSnapshot(account: Self.accountOne, serviceURI: Self.serviceAURI, likeURI: nil, count: 4)
    let snapshotB = Self.makeSnapshot(
      account: Self.accountOne, serviceURI: Self.serviceBURI, likeURI: likeForB, count: 19
    )

    let state = LabelerEmbedCardState(likeRecordURI: snapshotA.likeRecordURI, likeCount: snapshotA.likeCount)
    let gateA = LabelerEmbedAsyncGate<LabelerEmbedLikeOutcome>()
    var failures: [String] = []

    let taskA = state.toggleLike(
      shouldLike: true,
      snapshot: snapshotA,
      onFailure: { failures.append($0) },
      operation: { _ in try await gateA.wait() }
    )
    await gateA.waitUntilStarted()
    state.sync(to: snapshotB)
    gateA.finish(returning: .liked(likeForA))
    await taskA?.value

    let unlikeB = state.toggleLike(
      shouldLike: false,
      snapshot: snapshotB,
      onFailure: { failures.append($0) },
      operation: { previousURI in
        #expect(previousURI == likeForB)
        return .unliked
      }
    )
    await unlikeB?.value

    #expect(!state.isLiked(for: snapshotB))
    #expect(state.likeRecordURI == nil)
    #expect(state.displayedLikeCount(for: snapshotB) == 18)
    #expect(!state.isLikeBusy(for: snapshotB.identity))
    #expect(failures.isEmpty)
  }

  @Test("A failed delayed like for service A does not roll back service B or trigger a toast")
  func failedDelayedLikeForPreviousServiceIsIgnored() async throws {
    let likeForB = try ATProtocolURI(uriString: "at://did:plc:account-one/app.bsky.feed.like/service-b")
    let snapshotA = Self.makeSnapshot(account: Self.accountOne, serviceURI: Self.serviceAURI, likeURI: nil, count: 2)
    let snapshotB = Self.makeSnapshot(
      account: Self.accountOne, serviceURI: Self.serviceBURI, likeURI: likeForB, count: 11
    )

    let state = LabelerEmbedCardState(likeRecordURI: snapshotA.likeRecordURI, likeCount: snapshotA.likeCount)
    let gateA = LabelerEmbedAsyncGate<LabelerEmbedLikeOutcome>()
    var failures: [String] = []

    let taskA = state.toggleLike(
      shouldLike: true,
      snapshot: snapshotA,
      onFailure: { failures.append($0) },
      operation: { _ in try await gateA.wait() }
    )
    await gateA.waitUntilStarted()

    state.sync(to: snapshotB)
    gateA.finish(throwing: LabelerEmbedTestError())
    await taskA?.value

    #expect(state.isLiked(for: snapshotB))
    #expect(state.likeRecordURI == likeForB)
    #expect(state.displayedLikeCount(for: snapshotB) == 11)
    #expect(!state.isLikeBusy(for: snapshotB.identity))
    #expect(failures.isEmpty)
  }

  @Test("Switching accounts for the same service resets busy flags and ignores prior account completions")
  func switchingAccountsForSameService() async throws {
    let likeForOne = try ATProtocolURI(uriString: "at://did:plc:account-one/app.bsky.feed.like/same-service")
    let likeForTwo = try ATProtocolURI(uriString: "at://did:plc:account-two/app.bsky.feed.like/same-service")
    let snapshotOne = Self.makeSnapshot(account: Self.accountOne, serviceURI: Self.serviceAURI, likeURI: nil, count: 7)
    let snapshotTwo = Self.makeSnapshot(
      account: Self.accountTwo, serviceURI: Self.serviceAURI, likeURI: likeForTwo, count: 7
    )

    let state = LabelerEmbedCardState(likeRecordURI: snapshotOne.likeRecordURI, likeCount: snapshotOne.likeCount)
    let likeGate = LabelerEmbedAsyncGate<LabelerEmbedLikeOutcome>()
    let subscriptionGate = LabelerEmbedAsyncGate<Void>()
    var failures: [String] = []

    let likeTask = state.toggleLike(
      shouldLike: true, snapshot: snapshotOne,
      onFailure: { failures.append($0) }, operation: { _ in try await likeGate.wait() }
    )
    let subscriptionTask = state.toggleSubscription(
      canSubscribe: true, snapshot: snapshotOne,
      onFailure: { failures.append($0) }, operation: { try await subscriptionGate.wait() }
    )
    await likeGate.waitUntilStarted()
    await subscriptionGate.waitUntilStarted()
    #expect(state.isLikeBusy(for: snapshotOne.identity))
    #expect(state.isSubscriptionBusy(for: snapshotOne.identity))

    state.sync(to: snapshotTwo)
    #expect(!state.isLikeBusy(for: snapshotTwo.identity))
    #expect(!state.isSubscriptionBusy(for: snapshotTwo.identity))
    #expect(state.likeRecordURI == likeForTwo)

    likeGate.finish(returning: .liked(likeForOne))
    subscriptionGate.finish(throwing: LabelerEmbedTestError())
    await likeTask?.value
    await subscriptionTask?.value

    #expect(!state.isLikeBusy(for: snapshotTwo.identity))
    #expect(!state.isSubscriptionBusy(for: snapshotTwo.identity))
    #expect(state.isLiked(for: snapshotTwo))
    #expect(state.likeRecordURI == likeForTwo)
    #expect(state.displayedLikeCount(for: snapshotTwo) == 7)
    #expect(failures.isEmpty)
  }

  @Test("Switching away and back to the same account and service ignores the earlier pending task")
  func switchingAwayAndBackIgnoresEarlierTask() async throws {
    let staleLikeURI = try ATProtocolURI(uriString: "at://did:plc:account-one/app.bsky.feed.like/stale")
    let snapshotOne = Self.makeSnapshot(account: Self.accountOne, serviceURI: Self.serviceAURI, likeURI: nil, count: 7)
    let snapshotTwo = Self.makeSnapshot(account: Self.accountTwo, serviceURI: Self.serviceAURI, likeURI: nil, count: 7)

    let state = LabelerEmbedCardState(likeRecordURI: snapshotOne.likeRecordURI, likeCount: snapshotOne.likeCount)
    let gate = LabelerEmbedAsyncGate<LabelerEmbedLikeOutcome>()
    var failures: [String] = []

    let staleTask = state.toggleLike(
      shouldLike: true,
      snapshot: snapshotOne,
      onFailure: { failures.append($0) },
      operation: { _ in try await gate.wait() }
    )
    await gate.waitUntilStarted()

    state.sync(to: snapshotTwo)
    state.sync(to: snapshotOne)
    #expect(!state.isLikeBusy(for: snapshotOne.identity))
    #expect(state.displayedLikeCount(for: snapshotOne) == 7)

    gate.finish(returning: .liked(staleLikeURI))
    await staleTask?.value

    #expect(!state.isLiked(for: snapshotOne))
    #expect(state.likeRecordURI == nil)
    #expect(state.displayedLikeCount(for: snapshotOne) == 7)
    #expect(!state.isLikeBusy(for: snapshotOne.identity))
    #expect(failures.isEmpty)
  }
}
