import Foundation
import SwiftData
import Testing
@testable import Catbird

@Suite("Repository browser single-stack flow")
struct RepositoryBrowserSingleStackFlowTests {
  // MARK: - Navigation & Search Routing

  @Test("Initial flow state starts on overview with empty search and no month target")
  func initialFlowState() {
    let flow = RepositoryDetailSingleStackFlow()
    #expect(flow.selectedTab == .overview)
    #expect(flow.searchQuery.isEmpty)
    #expect(flow.targetTimelineMonthKey == nil)
    #expect(
      RepositoryDetailTab.allCases == [
        .overview,
        .timeline,
        .connections,
        .media,
        .search,
        .diagnostics
      ]
    )
  }

  @Test("Submitting search from overview or diagnostics routes to universal search while preserving query")
  func searchSubmitFromNonSearchableTabsRoutesToUniversalSearch() {
    for startingTab: RepositoryDetailTab in [.overview, .diagnostics] {
      var flow = RepositoryDetailSingleStackFlow(selectedTab: startingTab, searchQuery: "atproto")
      #expect(startingTab.routesSearchSubmitToUniversalSearch)

      flow.handleSearchSubmit()

      #expect(flow.selectedTab == .search)
      #expect(flow.searchQuery == "atproto")
    }
  }

  @Test("Submitting search from searchable child tabs preserves the active tab and query")
  func searchSubmitFromSearchableTabsStaysInPlace() {
    for activeTab: RepositoryDetailTab in [.timeline, .connections, .media, .search] {
      var flow = RepositoryDetailSingleStackFlow(selectedTab: activeTab, searchQuery: "car archive")
      #expect(!activeTab.routesSearchSubmitToUniversalSearch)

      flow.handleSearchSubmit()

      #expect(flow.selectedTab == activeTab)
      #expect(flow.searchQuery == "car archive")
    }
  }

  @Test("Jumping to a timeline month sets the target key and activates timeline while preserving search query")
  func jumpToTimelineMonthActivatesTimeline() {
    var flow = RepositoryDetailSingleStackFlow(selectedTab: .overview, searchQuery: "release")

    flow.jumpToTimelineMonth("2026-03")

    #expect(flow.selectedTab == .timeline)
    #expect(flow.targetTimelineMonthKey == "2026-03")
    #expect(flow.searchQuery == "release")

    flow.selectTab(.connections)
    #expect(flow.selectedTab == .connections)
    #expect(flow.searchQuery == "release")
  }

  // MARK: - Archival Identifier Formatting

  @Test("Archival identifier formatter normalizes handles and truncates long identifiers")
  func archivalIdentifierFormatting() {
    #expect(ArchivalIdentifierFormatter.displayHandle("alice.bsky.social") == "@alice.bsky.social")
    #expect(ArchivalIdentifierFormatter.displayHandle("@alice.bsky.social") == "@alice.bsky.social")

    #expect(ArchivalIdentifierFormatter.truncatedDID("did:plc:short") == "did:plc:short")
    #expect(
      ArchivalIdentifierFormatter.truncatedDID("did:plc:z72i7hdynmk6r22z27h6tvur4k9m")
        == "did:plc:z72i…4k9m"
    )

    #expect(ArchivalIdentifierFormatter.truncatedHash("bafy1234567890") == "bafy1234567890")
    #expect(
      ArchivalIdentifierFormatter.truncatedHash("bafyreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku")
        == "bafyreihdwdc…vyku"
    )

    #expect(ArchivalIdentifierFormatter.truncatedRecordURI(recordKey: "abc123") == "at://…abc123")
    #expect(ArchivalIdentifierFormatter.truncatedRecordURI(recordKey: "3k7abcdef9z21") == "at://…9z21")
  }

  // MARK: - Single-Stack Structural Invariants

  @Test("RepositoryDetailView hosts the single NavigationStack and unified search bar")
  func detailViewHostsSingleNavigationStackAndUnifiedSearch() throws {
    let source = try readRepositoryBrowserViewSource("RepositoryDetailView.swift")
    let navStackCount = source.matches(of: /\bNavigationStack\b/).count
    let searchableCount = source.matches(of: /\.searchable\(/).count

    #expect(navStackCount == 1, "RepositoryDetailView should host exactly one NavigationStack")
    #expect(searchableCount == 1, "RepositoryDetailView should host exactly one unified .searchable modifier")
    #expect(source.contains(".searchable(text: $flow.searchQuery"))
  }

  @Test("Child section views do not nest NavigationStack or duplicate searchable bars")
  func childSectionViewsAvoidNestedNavigationStackAndSearchable() throws {
    let childFiles = [
      "TimelineView.swift",
      "ConnectionsView.swift",
      "RepositoryMediaGalleryView.swift",
      "UniversalSearchView.swift",
      "RepositoryDiagnosticsView.swift"
    ]

    for fileName in childFiles {
      let source = try readRepositoryBrowserViewSource(fileName)
      #expect(!source.contains(".searchable("), "\(fileName) must not declare its own .searchable modifier")

      // Allow modal detail/analytics sheets (after the primary section view) to present their own NavigationStack,
      // while ensuring the primary section view body itself never nests a NavigationStack.
      let primarySectionPrefix = source.components(separatedBy: "// MARK: -").prefix(2).joined(separator: "// MARK: -")
      #expect(
        !primarySectionPrefix.contains("NavigationStack"),
        "\(fileName) primary section view must not nest a NavigationStack"
      )
    }
  }

  @Test("Searchable child views accept unified searchQuery bindings from RepositoryDetailView")
  func searchableChildViewsAcceptSearchQueryBinding() throws {
    let searchableChildFiles = [
      "TimelineView.swift",
      "ConnectionsView.swift",
      "RepositoryMediaGalleryView.swift",
      "UniversalSearchView.swift"
    ]

    for fileName in searchableChildFiles {
      let source = try readRepositoryBrowserViewSource(fileName)
      #expect(
        source.contains("@Binding var searchQuery: String"),
        "\(fileName) must bind searchQuery from RepositoryDetailView"
      )
    }
  }

  // MARK: - Helpers

  private func readRepositoryBrowserViewSource(_ fileName: String) throws -> String {
    let viewsDirectory = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appending(path: "Catbird/Features/RepositoryBrowser/Views")
    return try String(contentsOf: viewsDirectory.appending(path: fileName), encoding: .utf8)
  }
}

@MainActor
@Suite("Repository universal search")
struct RepositoryUniversalSearchTests {
  @Test("Search returns matches across all record types, isolates repositoryID, and ranks exact title matches first")
  func searchMatchesAllTypesAndRanksByRelevance() async throws {
    let repositoryID = UUID()
    let otherRepositoryID = UUID()
    let container = try makeInMemoryContainer()
    let context = ModelContext(container)
    try seedMultiTypeRecords(in: context, repositoryID: repositoryID, otherRepositoryID: otherRepositoryID)

    let viewModel = UniversalSearchViewModel(repositoryID: repositoryID)
    let results = try await viewModel.performUniversalSearch(query: "atproto", context: context)

    #expect(results.count == 5)
    #expect(results.first?.recordKey == "post-exact")
    #expect(!results.contains { $0.recordKey == "post-other-repo" })
    #expect(Set(results.map(\.type)) == [.post, .connection, .media, .profile])
  }

  @Test("Filtering by result type, parse status, confidence, and sort order preserves expected grouping")
  func filteringAndSortingGroupedResults() async throws {
    let repositoryID = UUID()
    let container = try makeInMemoryContainer()
    let context = ModelContext(container)
    try seedFilterableRecords(in: context, repositoryID: repositoryID)

    let viewModel = UniversalSearchViewModel(repositoryID: repositoryID)
    viewModel.searchResults = try await viewModel.performUniversalSearch(query: "folio", context: context)

    // Default excludes parse errors.
    #expect(viewModel.groupedResults.flatMap(\.results).map(\.recordKey).count == 2)
    #expect(!viewModel.groupedResults.flatMap(\.results).contains { $0.recordKey == "post-newer-error" })

    // Type filter narrows to media only.
    viewModel.resultTypeFilter = .media
    #expect(viewModel.groupedResults.count == 1)
    #expect(viewModel.groupedResults.first?.type == .media)

    // Including parse errors and sorting by dateAscending surfaces both posts in chronological order.
    viewModel.resultTypeFilter = .post
    viewModel.includeParseErrors = true
    viewModel.sortOrder = .dateAscending
    let postKeys = viewModel.groupedResults.flatMap(\.results).map(\.recordKey)
    #expect(postKeys == ["post-older", "post-newer-error"])

    // Confidence threshold filters out low-confidence matches.
    viewModel.confidenceThreshold = 0.8
    #expect(viewModel.groupedResults.flatMap(\.results).map(\.recordKey) == ["post-older"])
  }

  @Test("Unmatched or empty queries yield empty search results and empty grouped results")
  func emptyResultsBehavior() async throws {
    let repositoryID = UUID()
    let container = try makeInMemoryContainer()
    let context = ModelContext(container)

    context.insert(
      ParsedPost(
        repositoryRecordID: repositoryID,
        recordKey: "post-1",
        text: "hello archival world",
        createdAt: Date(),
        rawCBORData: Data(),
        recordCID: "cid-1"
      )
    )
    try context.save()

    let viewModel = UniversalSearchViewModel(repositoryID: repositoryID)
    viewModel.setModelContext(context)

    let unmatched = try await viewModel.performUniversalSearch(query: "nonexistent-token", context: context)
    #expect(unmatched.isEmpty)

    viewModel.searchResults = unmatched
    #expect(viewModel.groupedResults.isEmpty)

    viewModel.searchResults = try await viewModel.performUniversalSearch(query: "archival", context: context)
    #expect(!viewModel.searchResults.isEmpty)

    viewModel.searchQuery = ""
    viewModel.performSearch()
    #expect(viewModel.searchResults.isEmpty)
    #expect(viewModel.groupedResults.isEmpty)
  }

  private func seedMultiTypeRecords(
    in context: ModelContext,
    repositoryID: UUID,
    otherRepositoryID: UUID
  ) throws {
    let now = Date()
    context.insert(
      ParsedPost(
        repositoryRecordID: repositoryID,
        recordKey: "post-exact",
        text: "atproto",
        createdAt: now,
        rawCBORData: Data(),
        recordCID: "cid-post-exact"
      )
    )
    context.insert(
      ParsedPost(
        repositoryRecordID: repositoryID,
        recordKey: "post-mentions",
        text: "Exploring decentralized storage built on atproto archives",
        createdAt: now.addingTimeInterval(-3600 * 24 * 45),
        rawCBORData: Data(),
        recordCID: "cid-post-mentions"
      )
    )
    context.insert(
      ParsedPost(
        repositoryRecordID: otherRepositoryID,
        recordKey: "post-other-repo",
        text: "atproto from another repository",
        createdAt: now,
        rawCBORData: Data(),
        recordCID: "cid-post-other"
      )
    )
    try seedSecondaryMultiTypeRecords(in: context, repositoryID: repositoryID, now: now)
  }

  private func seedSecondaryMultiTypeRecords(
    in context: ModelContext,
    repositoryID: UUID,
    now: Date
  ) throws {
    context.insert(
      ParsedConnection(
        repositoryRecordID: repositoryID,
        recordKey: "conn-atproto",
        targetUserDID: "did:plc:atprotofriend",
        connectionType: "follow",
        createdAt: now,
        rawCBORData: Data(),
        recordCID: "cid-conn"
      )
    )
    context.insert(
      ParsedMedia(
        repositoryRecordID: repositoryID,
        recordKey: "media-1",
        mediaType: "image",
        mimeType: "image/png",
        blobCID: "bafy-atproto-blob",
        altText: "Diagram of atproto archive",
        rawCBORData: Data(),
        discoveredAt: now
      )
    )
    context.insert(
      ParsedProfile(
        repositoryRecordID: repositoryID,
        recordKey: "self",
        displayName: "Archivist",
        description: "Cataloging atproto CAR exports",
        rawCBORData: Data(),
        recordCID: "cid-profile",
        updatedAt: now
      )
    )
    try context.save()
  }

  private func seedFilterableRecords(in context: ModelContext, repositoryID: UUID) throws {
    let older = Date(timeIntervalSince1970: 1_700_000_000)
    let newer = Date(timeIntervalSince1970: 1_710_000_000)

    context.insert(
      ParsedPost(
        repositoryRecordID: repositoryID,
        recordKey: "post-older",
        text: "folio snapshot one",
        createdAt: older,
        rawCBORData: Data(),
        recordCID: "cid-1",
        parseSuccessful: true,
        parseConfidence: 0.95
      )
    )
    context.insert(
      ParsedPost(
        repositoryRecordID: repositoryID,
        recordKey: "post-newer-error",
        text: "folio snapshot two",
        createdAt: newer,
        rawCBORData: Data(),
        recordCID: "cid-2",
        parseSuccessful: false,
        parseConfidence: 0.40
      )
    )
    context.insert(
      ParsedMedia(
        repositoryRecordID: repositoryID,
        recordKey: "media-folio",
        mediaType: "image",
        mimeType: "image/jpeg",
        blobCID: "bafy-folio",
        altText: "folio cover",
        rawCBORData: Data(),
        parseSuccessful: true,
        parseConfidence: 0.85,
        discoveredAt: newer
      )
    )
    try context.save()
  }

  private func makeInMemoryContainer() throws -> ModelContainer {
    let schema = Schema([
      RepositoryRecord.self,
      ParsedPost.self,
      ParsedConnection.self,
      ParsedMedia.self,
      ParsedProfile.self
    ])
    let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
    return try ModelContainer(for: schema, configurations: [configuration])
  }
}
