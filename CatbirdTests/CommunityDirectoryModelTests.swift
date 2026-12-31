import Foundation
import PetrelCatbird
import Testing

@testable import Catbird

private let viewer = "did:plc:viewer"
private let other = "did:plc:other"

private func identity(_ number: Int, account: String = viewer, version: String = "A") -> CommunityIdentity {
  CommunityIdentity(viewerDID: account, catalogVersion: version, communityID: number)
}

private func summary(_ number: Int, title: String = "Fungi") -> BlueCatbirdIntelDefs.CommunitySummary {
  BlueCatbirdIntelDefs.CommunitySummary(
    communityId: number, title: title, description: "Collection \(number)",
    sceneId: 1, sceneSlug: "field", sceneTitle: "Field notes", macroCategory: "science_nature",
    symbolName: "leaf", eligibleCount: 42, postCoherenceBps: 7000, socialCoherenceBps: 7000,
    curatedListTags: [], neighborCommunityIds: [], samplePostUris: [], sampleAccountDids: [],
    feedGeneratorUris: [], starterPackUris: [], alreadyFollowingCount: 8)
}

private func page(
  _ numbers: [Int], next: String? = nil, version: String = "A"
) -> BlueCatbirdIntelListCommunities.Output {
  .init(
    catalogVersion: version, totalCount: 100, cursor: next, scenes: [],
    communities: numbers.map { summary($0) })
}

private func detail(
  _ number: Int, version: String = "A", title: String = "Fungi"
) -> BlueCatbirdIntelGetCommunity.Output {
  .init(
    catalogVersion: version, community: summary(number, title: title), members: [], samplePosts: [],
    neighborCommunities: [summary(number), summary(8), summary(8), summary(9)])
}

private final class LocalShortcuts {
  private let name = "CommunityDirectoryModelTests.\(UUID().uuidString)"
  let defaults: UserDefaults
  var store: CommunityShortcutStore { .init(defaults: defaults) }

  init() throws {
    defaults = try #require(UserDefaults(suiteName: name))
  }

  deinit {
    defaults.removePersistentDomain(forName: name)
  }
}

private actor Pages {
  private var pages: [BlueCatbirdIntelListCommunities.Output?]
  private(set) var cursors: [String?] = []
  private(set) var queries: [String?] = []
  private(set) var categories: [String?] = []
  private(set) var limits: [Int] = []

  init(_ pages: [BlueCatbirdIntelListCommunities.Output?]) {
    self.pages = pages
  }

  nonisolated var fetch: CommunityDirectoryModel.Fetch {
    { try await self.next($0, $1, $2, $3) }
  }

  private func next(
    _ query: String?, _ category: String?, _ limit: Int, _ cursor: String?
  ) throws -> BlueCatbirdIntelListCommunities.Output {
    cursors.append(cursor)
    queries.append(query)
    categories.append(category)
    limits.append(limit)
    guard !pages.isEmpty, let next = pages.removeFirst() else { throw URLError(.timedOut) }
    return next
  }
}

/// Simulate a service that completes even after a caller cancels.
private actor SuspendedResponse {
  private var response: CheckedContinuation<Void, Never>?
  private var observer: CheckedContinuation<Void, Never>?
  private(set) var wasCancelled = false

  func pause() async {
    await withCheckedContinuation { continuation in
      response = continuation
      observer?.resume()
    }
    wasCancelled = Task.isCancelled
  }

  func waitUntilRequested() async {
    if response == nil {
      await withCheckedContinuation { observer = $0 }
    }
  }

  func finish() {
    response?.resume()
  }
}

@Suite("Community directory and local shortcuts", .timeLimit(.minutes(1)))
@MainActor
struct CommunityDirectoryModelTests {
  private typealias Focus = CommunityDirectoryPosition
  private let local: LocalShortcuts

  init() throws {
    local = try LocalShortcuts()
  }

  @Test
  func sparsePagesAndRetryPreserveTheCursorAndTheFirstRow() async {
    let pages = Pages([
      page([], next: "one"), page([0], next: "two"), page([0], next: "three"),
      nil, page([0, 2])
    ])
    let model = CommunityDirectoryModel(viewerDID: viewer, pageSize: 3, store: local.store, fetch: pages.fetch)
    await model.load(query: "  日本語  ", category: "science_nature")
    #expect(model.phase == .empty)
    #expect(model.hasMore)
    #expect(await pages.cursors.count == 1)
    await model.loadMore()
    #expect(Focus.afterPage(in: model, visible: model.rows, previous: []) == .result(identity(0)))
    let previous = Set(model.rows.map(\.id))
    await model.loadMore()
    #expect(Focus.afterPage(in: model, visible: model.rows, previous: previous) == .more)
    #expect(model.rows.map(\.id) == [identity(0)])
    #expect(model.hasMore)
    await model.loadMore()
    #expect(model.pageFailed)
    #expect(Focus.afterPage(in: model, visible: model.rows, previous: previous) == .retryPage)
    #expect(!model.isLoadingMore)
    #expect(model.rows.map(\.id) == [identity(0)])
    await model.retry()
    #expect(Focus.afterPage(in: model, visible: model.rows, previous: previous) == .result(identity(2)))
    #expect(Focus.afterPage(in: model, visible: Array(model.rows.prefix(1)), previous: previous) == .end)
    #expect(model.rows.map(\.id) == [identity(0), identity(2)])
    #expect(model.rows.map(\.title) == ["Fungi", "Fungi"])
    #expect(model.rows.map(\.description) == ["Collection 0", "Collection 2"])
    #expect(!model.hasMore)
    #expect(!model.pageFailed)
    await model.loadMore()
    #expect(await pages.cursors == [nil, "one", "two", "three", "three"])
    #expect(await pages.queries.allSatisfy { $0 == "日本語" })
    #expect(await pages.categories.allSatisfy { $0 == "science_nature" })
    #expect(await pages.limits.allSatisfy { $0 == 3 })
  }

  @Test
  func cursorCycleStopsUntilRefreshAndCatalogChangesRestartFromFirstPage() async {
    let pages = Pages([
      page([1], next: "opaque:a"), page([1], next: "opaque:b"), page([2], next: "opaque:a"),
      page([1], next: "opaque:a"), page([7], next: "new", version: "B"), page([0], version: "B")
    ])
    let model = CommunityDirectoryModel(viewerDID: viewer, store: local.store, fetch: pages.fetch)
    await model.load()
    await model.loadMore()
    await model.loadMore()
    #expect(model.repeatedCursor)
    #expect(Focus.afterPage(in: model, visible: [], previous: []) == .refresh)
    #expect(!model.hasMore)
    #expect(model.rows.map(\.id) == [identity(1), identity(2)])
    await model.loadMore()
    await model.load()
    #expect(!model.repeatedCursor)
    await model.loadMore()
    #expect(model.rows.map(\.id) == [identity(0, version: "B")])
    let target = Focus.afterPage(in: model, visible: model.rows, previous: [identity(0)])
    #expect(target == .result(identity(0, version: "B")))
    #expect(await pages.cursors == [nil, "opaque:a", "opaque:b", nil, "opaque:a", nil])
  }

  @Test func emptyLastPageFocusOffersCategories() async {
    let pages = Pages([page([], next: "one"), page([])])
    let model = CommunityDirectoryModel(viewerDID: viewer, store: local.store, fetch: pages.fetch)
    await model.load()
    await model.loadMore()
    #expect(Focus.afterPage(in: model, visible: [], previous: []) == .category)
  }

  @Test
  func failedRefreshKeepsOnlyTheSameFilter() async {
    let pages = Pages([page([1], next: "x"), nil, nil, page([2], version: "")])
    let model = CommunityDirectoryModel(viewerDID: viewer, store: local.store, fetch: pages.fetch)
    await model.load(query: "é")
    let loadedAt = model.lastLoadedAt
    await model.load(query: "é")
    #expect(model.phase == .stale)
    #expect(model.rows.map(\.id) == [identity(1)])
    #expect(model.lastLoadedAt == loadedAt)
    await model.load(query: "é", category: "news_civics_history")
    #expect(model.phase == .failed)
    #expect(model.rows.isEmpty)
    #expect(!model.hasMore)
    await model.retry()
    #expect(model.phase == .failed)
    #expect(await pages.cursors == [nil, nil, nil, nil])
  }

  @Test
  func catalogReceivesOnlyPlainTextAndBrowseRequests() async {
    let pages = Pages([page([1]), page([2])])
    let model = CommunityDirectoryModel(viewerDID: viewer, store: local.store, fetch: pages.fetch)
    for text in [
      "@handle", "alice.example", "x from:me", "lang:de", "https://example.org", String(repeating: "x", count: 161)
    ] {
      await model.load(query: text)
    }
    await model.load(query: " ")
    await model.load(query: "X")
    #expect(await pages.queries == [nil, "X"])
    #expect(model.categories.count == 12)
  }

  @Test
  func supersedingQueryCancelsAndRejectsLateOutput() async {
    let pending = SuspendedResponse()
    let model = CommunityDirectoryModel(viewerDID: viewer, store: local.store) { query, _, _, _ in
      if query == "old" {
        await pending.pause()
        return page([1])
      }
      return page([2])
    }
    let old = Task { await model.load(query: "old") }
    await pending.waitUntilRequested()
    await model.load(query: "new")
    await pending.finish()
    await old.value
    #expect(await pending.wasCancelled)
    #expect(model.rows.map(\.id) == [identity(2)])
    #expect(model.query == "new")
  }

  @Test
  func revocationDuringContinuationClearsAllRowsAndPreventsFurtherRequests() async {
    let pending = SuspendedResponse()
    let access = Access()
    let model = CommunityDirectoryModel(
      viewerDID: viewer, store: local.store, isActive: access.isActive
    ) { _, _, _, cursor in
      if cursor != nil { await pending.pause() }
      return page([1], next: "cursor")
    }
    await model.load()
    let continuation = Task { await model.loadMore() }
    await pending.waitUntilRequested()
    await model.loadMore()
    access.allowed = false
    await pending.finish()
    await continuation.value
    #expect(model.rows.isEmpty)
    #expect(model.shortcuts.isEmpty)
    #expect(!model.hasMore)
    #expect(model.phase == .idle)
    #expect(Focus.afterPage(in: model, visible: [], previous: []) == nil)
  }

  @MainActor
  private final class Access {
    var allowed = true
    func isActive() -> Bool { allowed }
  }
}

extension CommunityDirectoryModelTests {
  @Test
  func onlyExplicitMissingIsPermanentAndOldSavesSurvive() async throws {
    let original = CommunityDetailModel(id: identity(0), store: local.store) { detail($0) }
    await original.load()
    #expect(original.neighbors.map(\.id) == [identity(8), identity(9)])
    original.toggleSaved()
    let saved = try #require(original.shortcut)
    let outcomes: [(CommunityLoadPhase, CommunityDetailModel.Fetch)] = [
      (.missing, { _ in throw CommunityResolutionError.notFound }),
      (.failed, { _ in throw URLError(.timedOut) }),
      (.failed, { _ in throw URLError(.badServerResponse) }),
      (.failed, { _ in detail(1) }),
      (.failed, { detail($0, version: " ") }),
      (.stale, { detail($0, version: "B", title: "A different group") })
    ]
    for (phase, fetch) in outcomes {
      let model = CommunityDetailModel(id: identity(0), store: local.store, fetch: fetch)
      await model.load()
      #expect(model.phase == phase)
      #expect(model.detail == nil)
      #expect(model.neighbors.isEmpty)
      #expect(model.shortcut == saved)
    }
    let newer = CommunityDetailModel(id: identity(0, version: "B"), store: local.store) {
      detail($0, version: "B")
    }
    await newer.load()
    #expect(!newer.isSaved)
    newer.toggleSaved()
    #expect(try local.store.list(viewerDID: viewer).map(\.id) == [newer.id, original.id])
    let missing = CommunityDetailModel(id: original.id, store: local.store) { _ in
      throw CommunityResolutionError.notFound
    }
    await missing.load()
    missing.toggleSaved()
    #expect(try local.store.list(viewerDID: viewer).map(\.id) == [newer.id])
  }

  @Test
  func savingIsLocalAndAccountRemovalRespectsTheViewer() async throws {
    let counter = Pages([page([])])
    let model = CommunityDetailModel(id: identity(1), store: local.store) { number in
      _ = try await counter.fetch(nil, nil, 1, nil)
      return detail(number)
    }
    model.toggleSaved()
    #expect(!model.isSaved)
    await model.load()
    model.toggleSaved()
    #expect(model.isSaved)
    let second = CommunityDetailModel(id: identity(1, account: other), store: local.store) { detail($0) }
    #expect(!second.isSaved)
    await second.load()
    second.toggleSaved()
    let directory = CommunityDirectoryModel(viewerDID: viewer, store: local.store, fetch: counter.fetch)
    #expect(directory.shortcuts.map(\.id) == [model.id])
    directory.removeShortcut(second.id)
    #expect(try local.store.list(viewerDID: other).map(\.id) == [second.id])
    directory.removeShortcut(model.id)
    model.refreshShortcuts()
    #expect(!model.isSaved)
    model.toggleSaved()
    directory.refreshShortcuts()
    #expect(directory.shortcuts.map(\.id) == [model.id])
    #expect(await counter.cursors.count == 1)
    CommunityShortcutStore.erase(viewerDID: viewer, in: local.defaults)
    #expect(try local.store.list(viewerDID: viewer).isEmpty)
    #expect(try local.store.list(viewerDID: other).map(\.id) == [second.id])
  }

  @Test
  func refreshUpdatesVerifiedFieldsWithoutResurrectingRemovedSaves() async throws {
    let model = CommunityDetailModel(id: identity(0), store: local.store) { detail($0) }
    await model.load()
    model.toggleSaved()
    let saved = try #require(model.shortcut)
    let renamed = CommunityDetailModel(id: model.id, store: local.store) { detail($0, title: "Mycology") }
    await renamed.load()
    #expect(renamed.shortcut?.title == "Mycology")
    #expect(renamed.shortcut?.savedAt == saved.savedAt)
    #expect(renamed.shortcut?.lastVerifiedAt == renamed.lastLoadedAt)
    let pending = SuspendedResponse()
    let loading = CommunityDetailModel(id: model.id, store: local.store) { number in
      await pending.pause()
      return detail(number)
    }
    let task = Task { await loading.load() }
    await pending.waitUntilRequested()
    renamed.toggleSaved()
    await pending.finish()
    await task.value
    #expect(!loading.isSaved)
    #expect(try local.store.list(viewerDID: viewer).isEmpty)
  }

  @Test
  func inaccessibleAccountsNeverReadShortcutsOrStartRequests() async throws {
    let saved = CommunityDetailModel(id: identity(0), store: local.store) { detail($0) }
    await saved.load()
    saved.toggleSaved()
    let pages = Pages([page([1])])
    let model = CommunityDirectoryModel(
      viewerDID: viewer, store: local.store, isActive: { false }, fetch: pages.fetch)
    await model.load()
    model.refreshShortcuts()
    model.removeShortcut(saved.id)
    #expect(model.shortcuts.isEmpty)
    #expect(await pages.cursors.isEmpty)
    #expect(try local.store.list(viewerDID: viewer).map(\.id) == [saved.id])
  }

  @Test
  func detailRevocationCannotWriteOrShowTheOldAccount() async throws {
    let access = Access()
    let pending = SuspendedResponse()
    let model = CommunityDetailModel(id: identity(0), store: local.store, isActive: access.isActive) { number in
      await pending.pause()
      return detail(number)
    }
    let task = Task { await model.load() }
    await pending.waitUntilRequested()
    access.allowed = false
    await pending.finish()
    await task.value
    model.toggleSaved()
    #expect(model.detail == nil)
    #expect(model.shortcut == nil)
    #expect(try local.store.list(viewerDID: viewer).isEmpty)
  }
}
