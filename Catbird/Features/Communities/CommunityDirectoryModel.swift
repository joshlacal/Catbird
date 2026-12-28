import Foundation
import Observation
import PetrelCatbird

enum CommunityLoadPhase: Equatable {
  case idle, loading, loaded, empty, failed, stale, missing
}

/// Forward SwiftUI cancellation to the service. An older request may ignore cancellation
/// and finish after its replacement, so only the current task can publish a result.
@MainActor
final class CommunityRequest<Response: Sendable> {
  private var current: Task<Response, Error>?

  func cancel() {
    current?.cancel()
    current = nil
  }

  func run(
    _ fetch: @escaping @Sendable () async throws -> Response
  ) async -> Result<Response, Error>? {
    current?.cancel()
    let task = Task {
      try Task.checkCancellation()
      return try await fetch()
    }
    current = task
    let result = await withTaskCancellationHandler {
      await task.result
    } onCancel: {
      task.cancel()
    }
    guard current == task else { return nil }
    current = nil
    return result
  }
}

@MainActor
@Observable
final class CommunityDirectoryModel {
  typealias Fetch = @Sendable (String?, String?, Int, String?) async throws -> BlueCatbirdIntelListCommunities.Output

  let categories = OnboardingMacroCategory.allCases.compactMap(\.queryValue)
  private(set) var query = ""
  private(set) var category: String?
  private(set) var rows: [CommunityDirectoryRow] = []
  private(set) var shortcuts: [CommunityShortcut] = []
  private(set) var phase: CommunityLoadPhase = .idle
  private(set) var lastLoadedAt: Date?
  private(set) var isLoadingMore = false
  private(set) var repeatedCursor = false
  private(set) var pageFailed = false
  private(set) var saveFailed = false
  var hasMore: Bool { cursor != nil }

  private let viewerDID: String
  private let fetch: Fetch
  private let pageSize: Int
  private let store: CommunityShortcutStore
  private let isActive: @MainActor () -> Bool
  private let request = CommunityRequest<BlueCatbirdIntelListCommunities.Output>()
  private var cursor: String?
  @ObservationIgnored private var catalogVersion: String?
  @ObservationIgnored private var seenCursors: Set<String> = []

  convenience init(
    viewerDID: String,
    service: any CatbirdIntelligenceServicing,
    pageSize: Int = 24,
    store: CommunityShortcutStore = .init(),
    isActive: @escaping @MainActor () -> Bool = { true }
  ) {
    self.init(
      viewerDID: viewerDID, pageSize: pageSize, store: store, isActive: isActive
    ) { query, category, limit, cursor in
      try await service.listCommunities(
        query: query, macroCategory: category, sceneSlug: nil, limit: limit, cursor: cursor)
    }
  }

  init(
    viewerDID: String,
    pageSize: Int = 24,
    store: CommunityShortcutStore,
    isActive: @escaping @MainActor () -> Bool = { true },
    fetch: @escaping Fetch
  ) {
    self.viewerDID = viewerDID
    self.pageSize = min(200, max(1, pageSize))
    self.store = store
    self.isActive = isActive
    self.fetch = fetch
    refreshShortcuts()
  }

  /// The catalog accepts plain text. Empty text opens the category browser.
  nonisolated static func isCatalogQuery(_ text: String) -> Bool {
    let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard query.utf8.count <= 160, !query.contains("@"), !query.contains("://") else { return false }
    let identifier = #"(?:^|\s)(?:-?[\w-]+:|(?:[\w-]+\.)+[a-zA-Z]{2,}(?:[/?#]|\s|$))"#
    return query.range(of: identifier, options: .regularExpression) == nil
  }

  /// A saved title may resemble a handle, URL or search operator. Use the
  /// broader scene when available, otherwise browse without sending text.
  nonisolated static func recoveryQuery(_ text: String, sceneTitle: String = "") -> String {
    for candidate in [text, sceneTitle] {
      let query = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
      if !query.isEmpty, isCatalogQuery(query) { return query }
    }
    return ""
  }

  func load(query: String = "", category: String? = nil) async {
    guard checkAccess(), !Task.isCancelled else { return }
    request.cancel()
    let submitted = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if self.query != submitted || self.category != category { resetPages() }
    self.query = submitted
    self.category = category
    isLoadingMore = false
    pageFailed = false
    guard Self.isCatalogQuery(submitted), category.map(categories.contains) ?? true else {
      phase = .empty
      return
    }
    phase = .loading
    await loadPage(after: nil)
  }

  func loadMore() async {
    guard checkAccess(), !Task.isCancelled, let cursor, !isLoadingMore, phase != .loading else { return }
    isLoadingMore = true
    pageFailed = false
    await loadPage(after: cursor)
  }

  func retry() async {
    if pageFailed {
      await loadMore()
    } else {
      await load(query: query, category: category)
    }
  }

  func cancel() {
    request.cancel()
    query = ""
    category = nil
    shortcuts = []
    saveFailed = false
    resetPages()
    phase = .idle
  }

  func refreshShortcuts() {
    guard checkAccess() else { return }
    do {
      shortcuts = try store.list(viewerDID: viewerDID)
      saveFailed = false
    } catch {
      saveFailed = true
    }
  }

  func removeShortcut(_ id: CommunityIdentity) {
    guard checkAccess(), id.viewerDID == viewerDID else { return }
    do {
      try store.remove(id)
      refreshShortcuts()
    } catch {
      saveFailed = true
    }
  }

  private func checkAccess() -> Bool {
    guard !viewerDID.isEmpty, isActive() else {
      cancel()
      return false
    }
    return true
  }

  private func resetPages() {
    rows = []
    catalogVersion = nil
    lastLoadedAt = nil
    seenCursors = []
    cursor = nil
    repeatedCursor = false
    pageFailed = false
    isLoadingMore = false
  }

  private func loadPage(after offset: String?) async {
    let result = await request.run { [fetch, query, category, pageSize] in
      try await fetch(query.isEmpty ? nil : query, category, pageSize, offset)
    }
    guard let result, checkAccess() else { return }
    isLoadingMore = false
    if Task.isCancelled {
      phase = lastLoadedAt == nil ? .idle : (rows.isEmpty ? .empty : .loaded)
      return
    }
    guard case .success(let page) = result,
      !page.catalogVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      (page.cursor?.utf8.count ?? 0) <= 64, page.communities.allSatisfy({ $0.communityId >= 0 })
    else {
      if offset != nil {
        pageFailed = true
      } else {
        phase = lastLoadedAt == nil ? .failed : .stale
      }
      return
    }

    if offset != nil, page.catalogVersion != catalogVersion {
      // A cursor is scoped to its generation. Start once from the new first page.
      resetPages()
      await load(query: query, category: category)
      return
    }
    if offset == nil { resetPages() }
    catalogVersion = page.catalogVersion
    var seen = Set(rows.map(\.id))
    for summary in page.communities {
      let row = CommunityDirectoryRow(summary, viewerDID: viewerDID, catalogVersion: page.catalogVersion)
      if seen.insert(row.id).inserted { rows.append(row) }
    }
    cursor = page.cursor.flatMap { $0.isEmpty ? nil : $0 }
    if let cursor, !seenCursors.insert(cursor).inserted {
      repeatedCursor = true
      self.cursor = nil
    }
    lastLoadedAt = Date()
    phase = rows.isEmpty ? .empty : .loaded
  }
}
