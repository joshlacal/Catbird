import Foundation
import Observation

/// A profile tap is a read. It neither selects a row nor shares the review's
/// write approval. Recheck the exact suggestion before handing it to navigation.
@MainActor @Observable
final class CommunityProfileInspection {
  enum Result: Equatable {
    case open(String)
    case refresh
    case interrupted
  }

  private(set) var checking: String?
  private var generation: UInt64 = 0

  func cancel() {
    generation &+= 1
    checking = nil
  }

  static func canInspect(_ person: HydratedRecommendedProfile, in session: CommunityReviewSession) -> Bool {
    let model = session.current
    guard session.prepared, !session.ended, !session.isBusy, !session.needsCheck,
      model.canDisplay(.follow(person.did)), !model.accountChanged, !model.catalogChanged, !model.reviewSuperseded,
      model.people.contains(person)
    else { return false }
    switch model.followStatus(person.did) {
    case .checking, .pendingSync, .unavailable: return false
    case .pending, .alreadySatisfied, .confirmed, .failed: return true
    }
  }

  /// Pin management shares the navigation gate with profiles. A server-confirmed
  /// pin can predate this window's feed list after an interrupted review.
  func verifyPin(
    _ uri: String, in session: CommunityReviewSession, isCurrent: () -> Bool,
    locallyPinned: () -> Bool, refresh: () async throws -> Void
  ) async -> Result {
    guard checking == nil, !Task.isCancelled, isCurrent(),
      CommunityReviewView.canManagePin(uri, in: session)
    else { return .interrupted }
    let request = generation
    checking = uri
    defer { if generation == request { checking = nil } }
    await session.load()
    guard !Task.isCancelled, request == generation, isCurrent(),
      CommunityReviewView.canManagePin(uri, in: session)
    else { return .interrupted }
    if locallyPinned() { return .open(uri) }
    let refreshed: Void? = try? await refresh()
    guard !Task.isCancelled, request == generation, isCurrent() else { return .interrupted }
    // The refresh can race an unpin or a retry in another window. Reconcile
    // the receipt and the server state before navigating to the feed.
    if refreshed != nil { await session.load() }
    guard !Task.isCancelled, request == generation, isCurrent(),
      CommunityReviewView.canManagePin(uri, in: session)
    else { return .interrupted }
    return refreshed != nil && locallyPinned() ? .open(uri) : .refresh
  }

  func verify(
    _ person: HydratedRecommendedProfile, viewerDID: String, catalogVersion: String,
    dependencies: CommunityReviewDependencies, isCurrent: () -> Bool
  ) async -> Result {
    let target = CommunityReviewTarget.follow(person.did)
    guard checking == nil, !Task.isCancelled, !viewerDID.isEmpty,
      dependencies.accountDID == viewerDID, dependencies.isCurrent(), isCurrent(),
      !catalogVersion.isEmpty, !person.did.isEmpty, person.did != viewerDID, !person.isBlockedOrMuted,
      let source = dependencies.sourceID(target), source >= 0
    else { return .interrupted }
    let request = generation
    checking = person.did
    defer { if generation == request { checking = nil } }
    let checks = try? await dependencies.inspect([target], catalogVersion)
    guard !Task.isCancelled, request == generation, dependencies.isCurrent(), isCurrent() else {
      return .interrupted
    }
    switch checks?[target] {
    case .ready, .alreadySatisfied: return .open(person.did)
    case .unknown, .pendingSync, .unavailable, nil: return .refresh
    }
  }
}
