import Foundation
import Observation
import PetrelCatbird

/// Featured suggestions are a sample, not a page of the directory. The first
/// explicit continuation requests the start of the list, then follows its cursor.
@MainActor @Observable
final class CommunitySetupPagination {
  struct Scope: Equatable, Sendable {
    let version: String
    let query: String?
    let category: String?
    let scene: String?

    var unfiltered: Bool { query == nil && category == nil && scene == nil }
  }

  enum Phase: Equatable {
    case idle, ready, loading, failed, repeatedCursor, exhausted
  }

  enum Outcome {
    case received([BlueCatbirdIntelDefs.CommunitySummary])
    case failed, catalogChanged, cancelled
  }

  private(set) var phase: Phase = .idle
  private(set) var hasListed = false
  private(set) var lastPageWasEmpty = false
  private let request = CommunityRequest<BlueCatbirdIntelListCommunities.Output>()
  @ObservationIgnored private(set) var generation: UInt64 = 0
  @ObservationIgnored private var scope: Scope?
  @ObservationIgnored private var cursor: String?
  @ObservationIgnored private var seen: Set<String> = []

  func reset(for scope: Scope? = nil) {
    generation &+= 1
    request.cancel()
    self.scope = scope
    cursor = nil
    seen = []
    hasListed = false
    lastPageWasEmpty = false
    phase = scope == nil ? .idle : .ready
  }

  /// Dismissing or covering the explorer must not consume a continuation.
  func cancel() {
    generation &+= 1
    request.cancel()
    if phase == .loading { phase = .ready }
  }

  func load(
    for scope: Scope, excluding visibleIDs: Set<Int>, service: any CatbirdIntelligenceServicing,
    ifCurrent: @MainActor () -> Bool
  ) async -> Outcome {
    guard self.scope == scope, phase == .ready || phase == .failed, !Task.isCancelled, ifCurrent()
    else { return .cancelled }
    phase = .loading
    let token = generation
    let response = await request.run { [cursor] in
      try await service.listCommunities(
        query: scope.query, macroCategory: scope.category, sceneSlug: scope.scene, limit: 48, cursor: cursor)
    }
    // A replacement request owns all state, even if it has the same scope.
    guard generation == token, let response else { return .cancelled }
    guard !Task.isCancelled, ifCurrent() else {
      phase = .ready
      return .cancelled
    }
    guard case .success(let page) = response,
      !page.catalogVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      (page.cursor?.utf8.count ?? 0) <= 64, page.communities.allSatisfy({ $0.communityId >= 0 })
    else {
      phase = .failed
      return .failed
    }
    guard scope.version.isEmpty || scope.version == page.catalogVersion else {
      reset()
      return .catalogChanged
    }
    hasListed = true
    if let next = page.cursor, !next.isEmpty {
      if seen.insert(next).inserted {
        cursor = next
        phase = .ready
      } else {
        cursor = nil
        phase = .repeatedCursor
      }
    } else {
      cursor = nil
      phase = .exhausted
    }
    var visible = visibleIDs
    let added = page.communities.filter { visible.insert($0.communityId).inserted }
    lastPageWasEmpty = added.isEmpty
    return .received(added)
  }
}
