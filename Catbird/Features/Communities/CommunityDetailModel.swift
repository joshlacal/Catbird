import Foundation
import Observation
import PetrelCatbird

/// Only the service's explicit missing-community response maps to this error.
enum CommunityResolutionError: Error, Sendable {
  case notFound
}

@MainActor
@Observable
final class CommunityDetailModel {
  typealias Fetch = @Sendable (Int) async throws -> BlueCatbirdIntelGetCommunity.Output

  let id: CommunityIdentity
  private(set) var phase: CommunityLoadPhase = .idle
  private(set) var detail: BlueCatbirdIntelGetCommunity.Output?
  private(set) var neighbors: [CommunityDirectoryRow] = []
  private(set) var shortcut: CommunityShortcut?
  private(set) var lastLoadedAt: Date?
  private(set) var saveFailed = false
  private(set) var epoch: UInt64 = 0
  private(set) var hiddenExamples = CommunityExampleHideStore.Snapshot.empty
  private(set) var lastHiddenExample: String?
  private(set) var exampleReload = 0
  var extraExamples = 0
  var isSaved: Bool { shortcut != nil }
  var examplePreferencesChanged: Bool { hiddenExamples != hides.read() }

  private let fetch: Fetch
  private let store: CommunityShortcutStore
  private let hides: CommunityExampleHideStore
  private let isActive: @MainActor () -> Bool
  private let request = CommunityRequest<BlueCatbirdIntelGetCommunity.Output>()

  convenience init(
    id: CommunityIdentity,
    service: any CatbirdIntelligenceServicing,
    store: CommunityShortcutStore = .init(),
    isActive: @escaping @MainActor () -> Bool = { true }
  ) {
    self.init(id: id, store: store, isActive: isActive) { communityID in
      try await service.getCommunity(communityId: communityID)
    }
  }

  init(
    id: CommunityIdentity,
    store: CommunityShortcutStore,
    hideDefaults: UserDefaults = .standard,
    isActive: @escaping @MainActor () -> Bool = { true },
    fetch: @escaping Fetch
  ) {
    self.id = id
    self.store = store
    self.hides = CommunityExampleHideStore(
      viewerDID: id.viewerDID, serviceDID: id.serviceDID, defaults: hideDefaults)
    self.isActive = isActive
    self.fetch = fetch
    refreshShortcuts()
  }

  func load() async {
    guard checkAccess(), !Task.isCancelled else { return }
    clearDetail()
    refreshShortcuts()
    phase = .loading
    let result = await request.run { [fetch, id] in try await fetch(id.communityID) }
    guard let result, checkAccess() else { return }
    guard !Task.isCancelled else {
      phase = .idle
      return
    }
    switch result {
    case .failure(CommunityResolutionError.notFound):
      phase = .missing
    case .failure:
      phase = .failed
    case .success(let response):
      resolve(response)
    }
  }

  /// Dropping the public records alone is insufficient. A publisher can
  /// withdraw from recommendations while the underlying post remains public.
  func suspend() {
    request.cancel()
    clearDetail()
    phase = .idle
  }

  func acceptsExamples(from epoch: UInt64) -> Bool {
    self.epoch == epoch && phase == .loaded && detail != nil && isActive()
  }

  func cancel() {
    suspend()
    lastHiddenExample = nil
    hiddenExamples = .empty
    extraExamples = 0
    shortcut = nil
    saveFailed = false
  }

  @discardableResult
  func updateExamples(_ change: CommunityExampleHideStore.Change, from epoch: UInt64) -> Bool {
    guard id.isValid, acceptsExamples(from: epoch) else { return false }
    let changed = hides.apply(change)
    refreshHiddenExamples()
    if changed, case .hide(let uri) = change { lastHiddenExample = uri }
    return changed
  }

  /// Never bring an old snapshot back when clearing, undoing or aging out
  /// a hide. Re-fetch the catalog, then recheck moderation and availability.
  func refreshHiddenExamples() {
    guard acceptsExamples(from: epoch) else { return }
    let current = hides.read()
    guard current != hiddenExamples else { return }
    if current.revealsAnything(from: hiddenExamples) {
      suspend()
      exampleReload += 1
    }
    lastHiddenExample = nil
    hiddenExamples = current
  }

  func refreshShortcuts() {
    guard checkAccess() else { return }
    do {
      shortcut = try store.list(viewerDID: id.viewerDID).first { $0.id == id }
      saveFailed = false
    } catch {
      saveFailed = true
    }
  }

  /// This action is local even if the service is unavailable. Only a verified
  /// result can create a shortcut, but an old shortcut can always be removed.
  func toggleSaved() {
    guard checkAccess() else { return }
    do {
      if isSaved {
        try store.remove(id)
      } else if let detail, let lastLoadedAt {
        try store.save(row(detail.community), verifiedAt: lastLoadedAt)
      }
      refreshShortcuts()
    } catch {
      saveFailed = true
    }
  }

  private func resolve(_ response: BlueCatbirdIntelGetCommunity.Output) {
    guard response.community.communityId == id.communityID,
      !response.catalogVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      phase = .failed
      return
    }
    guard response.catalogVersion == id.catalogVersion else {
      phase = .stale
      return
    }

    let verifiedAt = Date()
    let current = hides.read()
    if current != hiddenExamples { lastHiddenExample = nil }
    hiddenExamples = current
    detail = response
    lastLoadedAt = verifiedAt
    var seen = Set([id])
    neighbors = response.neighborCommunities.compactMap { summary in
      let candidate = row(summary)
      guard candidate.id.isValid, seen.insert(candidate.id).inserted else { return nil }
      return candidate
    }
    phase = .loaded
    if isSaved {
      do {
        try store.save(row(response.community), verifiedAt: verifiedAt, onlyIfSaved: true)
        refreshShortcuts()
      } catch {
        saveFailed = true
      }
    }
  }

  private func row(_ summary: BlueCatbirdIntelDefs.CommunitySummary) -> CommunityDirectoryRow {
    CommunityDirectoryRow(summary, viewerDID: id.viewerDID, catalogVersion: id.catalogVersion)
  }

  private func clearDetail() {
    epoch &+= 1
    detail = nil
    neighbors = []
    lastLoadedAt = nil
  }

  private func checkAccess() -> Bool {
    guard id.isValid, isActive() else {
      cancel()
      return false
    }
    return true
  }
}
