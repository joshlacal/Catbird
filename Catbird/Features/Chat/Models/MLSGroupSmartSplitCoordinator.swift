import Foundation
import Observation
import Petrel

/// Snapshot identifying a specific group member selection and viewer account for Smart Split reuse.
struct MLSGroupSmartSplitSnapshot: Equatable, Sendable {
  let selectionOrder: [String]
  let viewerDID: String
}

/// Coordinates Smart Split prefill resolution so tapping Create reuses a recent, complete task.
@MainActor
@Observable
final class MLSGroupSmartSplitCoordinator {
  nonisolated static let defaultMaxResultAge: TimeInterval = 30

  typealias ResolveHandler = @Sendable ([String], String) async -> MLSGroupSmartSplitResult

  private(set) var result: MLSGroupSmartSplitResult = .empty
  private(set) var isResolving = false

  @ObservationIgnored private let maxResultAge: TimeInterval
  @ObservationIgnored private let now: @Sendable () -> Date
  @ObservationIgnored private var activeSnapshot: MLSGroupSmartSplitSnapshot?
  @ObservationIgnored private var activeTask: Task<MLSGroupSmartSplitResult, Never>?
  @ObservationIgnored private var completedSnapshot: MLSGroupSmartSplitSnapshot?
  @ObservationIgnored private var completedAt: Date?

  init(
    maxResultAge: TimeInterval = MLSGroupSmartSplitCoordinator.defaultMaxResultAge,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.maxResultAge = maxResultAge
    self.now = now
  }

  /// Starts or keeps a Smart Split resolution task for `(selectionOrder, viewerDID)`.
  ///
  /// Repeated calls with the same snapshot are a no-op so SwiftUI `onChange` ticks
  /// immediately following prefill do not cancel and restart the in-flight task.
  func schedule(
    selectionOrder: [String],
    viewerDID: String,
    resolve: @escaping ResolveHandler
  ) {
    guard !selectionOrder.isEmpty else {
      reset()
      return
    }

    let snapshot = MLSGroupSmartSplitSnapshot(selectionOrder: selectionOrder, viewerDID: viewerDID)
    if hasReusableCompletedResult(for: snapshot) {
      return
    }
    if activeSnapshot == snapshot, activeTask != nil {
      return
    }

    startTask(for: snapshot, resolve: resolve)
  }

  /// Convenience overload resolving live eligibility via `MLSGroupInviteEligibilityResolver`.
  func schedule(
    selectionOrder: [String],
    viewerDID: String,
    client: ATProtoClient?
  ) {
    schedule(selectionOrder: selectionOrder, viewerDID: viewerDID) { dids, viewer in
      await MLSGroupInviteEligibilityResolver.resolve(
        dids: dids,
        viewerDID: viewer,
        client: client
      )
    }
  }

  /// Reuses a recent complete or matching in-flight Smart Split result, or runs a fresh resolve.
  func resolveForCreation(
    selectionOrder: [String],
    viewerDID: String,
    client: ATProtoClient?
  ) async -> MLSGroupSmartSplitResult {
    await resolveForCreation(selectionOrder: selectionOrder, viewerDID: viewerDID) { dids, viewer in
      await MLSGroupInviteEligibilityResolver.resolve(
        dids: dids,
        viewerDID: viewer,
        client: client,
        forceRefresh: true
      )
    }
  }

  /// Reuses a recent complete or matching in-flight Smart Split result, or runs a fresh resolve.
  func resolveForCreation(
    selectionOrder: [String],
    viewerDID: String,
    resolve: @escaping ResolveHandler
  ) async -> MLSGroupSmartSplitResult {
    guard !selectionOrder.isEmpty else {
      reset()
      return .empty
    }

    let snapshot = MLSGroupSmartSplitSnapshot(selectionOrder: selectionOrder, viewerDID: viewerDID)
    if hasReusableCompletedResult(for: snapshot) {
      return result
    }
    if activeSnapshot == snapshot, let inFlight = activeTask {
      let inFlightResult = await inFlight.value
      if inFlightResult.isComplete || Task.isCancelled {
        return inFlightResult
      }
    }

    let freshTask = startTask(for: snapshot, resolve: resolve)
    return await freshTask.value
  }

  /// Clears any cached completed result so a subsequent creation retry resolves fresh eligibility.
  func invalidateCompletedResult() {
    completedSnapshot = nil
    completedAt = nil
  }

  /// Cancels any in-flight resolution without discarding an already-completed snapshot.
  func cancel() {
    activeTask?.cancel()
    activeTask = nil
    activeSnapshot = nil
    isResolving = false
  }

  /// Cancels any in-flight resolution and clears cached results (e.g. mode or account switch).
  func reset() {
    activeTask?.cancel()
    activeTask = nil
    activeSnapshot = nil
    completedSnapshot = nil
    completedAt = nil
    result = .empty
    isResolving = false
  }

  private func hasReusableCompletedResult(for snapshot: MLSGroupSmartSplitSnapshot) -> Bool {
    guard completedSnapshot == snapshot,
      activeTask == nil,
      result.isComplete,
      let completedAt
    else {
      return false
    }
    let age = now().timeIntervalSince(completedAt)
    return age >= 0 && age < maxResultAge
  }

  @discardableResult
  private func startTask(
    for snapshot: MLSGroupSmartSplitSnapshot,
    resolve: @escaping ResolveHandler
  ) -> Task<MLSGroupSmartSplitResult, Never> {
    activeTask?.cancel()
    activeSnapshot = snapshot
    completedSnapshot = nil
    completedAt = nil
    isResolving = true

    let didsSnapshot = snapshot.selectionOrder
    let viewerDID = snapshot.viewerDID
    let task = Task<MLSGroupSmartSplitResult, Never> { @MainActor [weak self] in
      let resolved = await resolve(didsSnapshot, viewerDID)
      guard !Task.isCancelled, let self, self.activeSnapshot == snapshot else {
        return resolved
      }
      self.result = resolved
      if resolved.isComplete {
        self.completedSnapshot = snapshot
        self.completedAt = self.now()
      } else {
        self.completedSnapshot = nil
        self.completedAt = nil
      }
      self.activeTask = nil
      self.isResolving = false
      return resolved
    }
    activeTask = task
    return task
  }
}
