import Foundation
import SwiftData
import Testing

@testable import Catbird

@Suite("Repository browser single-stack flow")
struct RepositoryBrowserSingleStackFlowTests {
  // MARK: - Navigation & Search Routing

  @Test("Detail tabs preserve archival section order and route search from non-searchable tabs")
  func detailTabsAndSearchRouting() {
    #expect(DetailTab.allCases == [.overview, .timeline, .connections, .media, .search, .diagnostics])

    for tab: DetailTab in [.overview, .diagnostics] {
      #expect(tab.routesSearchToUniversalSearch)
    }
    for tab: DetailTab in [.timeline, .connections, .media, .search] {
      #expect(!tab.routesSearchToUniversalSearch)
    }
  }

  // MARK: - Archival Identifier Formatting

  @Test("Repository identifier formatter normalizes handles and truncates long identifiers")
  func repositoryIdentifierFormatting() {
    #expect(RepositoryIdentifierFormat.displayHandle("alice.bsky.social") == "@alice.bsky.social")
    #expect(RepositoryIdentifierFormat.displayHandle("@alice.bsky.social") == "@alice.bsky.social")

    #expect(RepositoryIdentifierFormat.truncatedDID("did:plc:short") == "did:plc:short")
    #expect(
      RepositoryIdentifierFormat.truncatedDID("did:plc:z72i7hdynmk6r22z27h6tvur4k9m")
        == "did:plc:z72i…4k9m"
    )

    #expect(RepositoryIdentifierFormat.truncatedHash("bafy1234567890") == "bafy1234567890")
    #expect(
      RepositoryIdentifierFormat.truncatedHash("bafyreihdwdcefgh4dqkjv67uzcmw7ojee6xedzdetojuzjevtenxquvyku")
        == "bafyreihdwdc…vyku"
    )

    #expect(RepositoryIdentifierFormat.truncatedRecordURI(recordKey: "abc123") == "at://…abc123")
    #expect(RepositoryIdentifierFormat.truncatedRecordURI(recordKey: "3k70000009z21") == "at://…009z21")
  }

  // MARK: - Timeline Scrubber Rail Hit Testing

  @Test("Timeline scrubber rail maps pointer position to 44pt rows including scroll offset")
  func scrubberRailStopIndexUsesRowHeightAndScrollOffset() {
    #expect(TimelineScrubberRail.stopIndex(forViewportY: 22, scrollOffset: 0, rowHeight: 44, stopCount: 3) == 0)
    #expect(TimelineScrubberRail.stopIndex(forViewportY: 66, scrollOffset: 0, rowHeight: 44, stopCount: 3) == 1)
    #expect(TimelineScrubberRail.stopIndex(forViewportY: 66, scrollOffset: 88, rowHeight: 44, stopCount: 10) == 3)
    #expect(TimelineScrubberRail.stopIndex(forViewportY: 300, scrollOffset: 0, rowHeight: 44, stopCount: 3) == nil)
  }

  // MARK: - Single-Stack Structural Invariants

  @Test("RepositoryDetailView hosts the single NavigationStack and unified search bar")
  func detailViewHostsSingleNavigationStackAndUnifiedSearch() throws {
    let source = try readRepositoryBrowserViewSource("RepositoryDetailView.swift")
    let navStackCount = source.matches(of: /\bNavigationStack\b/).count
    let searchableCount = source.matches(of: /\.searchable\(/).count

    #expect(navStackCount == 1, "RepositoryDetailView should host exactly one NavigationStack")
    #expect(searchableCount == 1, "RepositoryDetailView should host exactly one unified .searchable modifier")
    #expect(source.contains(".searchable(text: $searchQuery"))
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

      let primarySectionPrefix = source.components(separatedBy: "// MARK: -").prefix(2).joined(
        separator: "// MARK: -"
      )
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
@Suite("Repository timeline scroll target")
struct RepositoryTimelineScrollTargetTests {
  @Test("Resolving an overview scroll target loads additional pages until the target date is reached")
  func resolveScrollTargetLoadsPagesPastFirstPage() throws {
    let repositoryID = UUID()
    let container = try makeRepositoryBrowserTestContainer()
    let context = ModelContext(container)
    let januaryTarget = Date(timeIntervalSince1970: 1_768_478_400) // 2026-01-15 12:00 UTC
    try seedPagedTimelinePosts(in: context, repositoryID: repositoryID, januaryTarget: januaryTarget)

    let viewModel = TimelineViewModel(repositoryID: repositoryID)
    viewModel.setModelContext(context)
    viewModel.loadPosts()

    let expectedJanuaryDay = Calendar.current.startOfDay(for: januaryTarget)
    #expect(viewModel.posts.count == 100)
    #expect(!viewModel.groupedPosts.contains { $0.date == expectedJanuaryDay })

    let matchedGroup = viewModel.resolveScrollTargetGroup(for: januaryTarget)
    #expect(matchedGroup?.date == expectedJanuaryDay)
    #expect(viewModel.posts.count == 130)

    let olderThanAll = januaryTarget.addingTimeInterval(-3600 * 24 * 365)
    let fallbackGroup = viewModel.resolveScrollTargetGroup(for: olderThanAll)
    #expect(fallbackGroup?.date == expectedJanuaryDay)
  }

  private func seedPagedTimelinePosts(
    in context: ModelContext,
    repositoryID: UUID,
    januaryTarget: Date
  ) throws {
    context.insert(
      RepositoryRecord(
        id: repositoryID,
        backupRecordID: UUID(),
        userDID: "did:plc:timeline",
        userHandle: "alice.bsky.social",
        originalCarSize: 4_096
      )
    )

    let marchBase = Date(timeIntervalSince1970: 1_773_532_800) // 2026-03-15 UTC
    for offset in 0..<110 {
      context.insert(
        makeTestPost(
          repositoryID: repositoryID,
          key: "march-\(offset)",
          text: "March archive entry \(offset)",
          date: marchBase.addingTimeInterval(Double(-offset * 60))
        )
      )
    }
    for offset in 0..<20 {
      context.insert(
        makeTestPost(
          repositoryID: repositoryID,
          key: "january-\(offset)",
          text: "January archive entry \(offset)",
          date: januaryTarget.addingTimeInterval(Double(-offset * 60))
        )
      )
    }
    try context.save()
  }
}

@MainActor
@Suite("Repository universal search")
struct RepositoryUniversalSearchTests {
  @Test("Search returns matches across all record types, isolates repositoryID, and ranks exact title matches first")
  func searchMatchesAllTypesAndRanksByRelevance() async throws {
    let repositoryID = UUID()
    let otherRepositoryID = UUID()
    let container = try makeRepositoryBrowserTestContainer()
    let context = ModelContext(container)
    try seedMultiTypeRecords(in: context, repositoryID: repositoryID, otherRepositoryID: otherRepositoryID)

    let viewModel = UniversalSearchViewModel(
      repositoryID: repositoryID,
      accountDID: "did:plc:repository-search-tests"
    )
    let results = try await viewModel.performUniversalSearch(query: "atproto", context: context)

    #expect(results.count == 5)
    #expect(results.first?.recordKey == "post-exact")
    #expect(!results.contains { $0.recordKey == "post-other-repo" })
    #expect(Set(results.map(\.type)) == [.post, .connection, .media, .profile])
  }

  @Test("Filtering by result type, parse status, confidence, and sort order preserves expected grouping")
  func filteringAndSortingGroupedResults() async throws {
    let repositoryID = UUID()
    let container = try makeRepositoryBrowserTestContainer()
    let context = ModelContext(container)
    try seedFilterableRecords(in: context, repositoryID: repositoryID)

    let viewModel = UniversalSearchViewModel(
      repositoryID: repositoryID,
      accountDID: "did:plc:repository-search-tests"
    )
    viewModel.searchResults = try await viewModel.performUniversalSearch(query: "folio", context: context)

    #expect(viewModel.groupedResults.flatMap(\.results).map(\.recordKey).count == 2)
    #expect(!viewModel.groupedResults.flatMap(\.results).contains { $0.recordKey == "post-newer-error" })

    viewModel.resultTypeFilter = .media
    #expect(viewModel.groupedResults.count == 1)
    #expect(viewModel.groupedResults.first?.type == .media)

    viewModel.resultTypeFilter = .post
    viewModel.includeParseErrors = true
    viewModel.sortOrder = .dateAscending
    let postKeys = viewModel.groupedResults.flatMap(\.results).map(\.recordKey)
    #expect(postKeys == ["post-older", "post-newer-error"])

    viewModel.confidenceThreshold = 0.8
    #expect(viewModel.groupedResults.flatMap(\.results).map(\.recordKey) == ["post-older"])
  }

  @Test("Unmatched or empty queries yield empty search results and empty grouped results")
  func emptyResultsBehavior() async throws {
    let repositoryID = UUID()
    let container = try makeRepositoryBrowserTestContainer()
    let context = ModelContext(container)

    context.insert(makeTestPost(repositoryID: repositoryID, key: "post-1", text: "hello archival world", date: Date()))
    try context.save()

    let viewModel = UniversalSearchViewModel(
      repositoryID: repositoryID,
      accountDID: "did:plc:repository-search-tests"
    )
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
    context.insert(makeTestPost(repositoryID: repositoryID, key: "post-exact", text: "atproto", date: now))
    context.insert(
      makeTestPost(
        repositoryID: repositoryID,
        key: "post-mentions",
        text: "Exploring decentralized storage built on atproto archives",
        date: now.addingTimeInterval(-3600 * 24 * 45)
      )
    )
    context.insert(
      makeTestPost(
        repositoryID: otherRepositoryID,
        key: "post-other-repo",
        text: "atproto from another repository",
        date: now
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
      makeTestPost(
        repositoryID: repositoryID,
        key: "post-older",
        text: "folio snapshot one",
        date: older,
        parseSuccessful: true,
        parseConfidence: 0.95
      )
    )
    context.insert(
      makeTestPost(
        repositoryID: repositoryID,
        key: "post-newer-error",
        text: "folio snapshot two",
        date: newer,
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
}

private func makeTestPost(
  repositoryID: UUID,
  key: String,
  text: String,
  date: Date,
  parseSuccessful: Bool = true,
  parseConfidence: Double = 1.0
) -> ParsedPost {
  ParsedPost(
    repositoryRecordID: repositoryID,
    recordKey: key,
    text: text,
    createdAt: date,
    rawCBORData: Data(),
    recordCID: "cid-\(key)",
    parseSuccessful: parseSuccessful,
    parseConfidence: parseConfidence
  )
}

private func makeRepositoryBrowserTestContainer() throws -> ModelContainer {
  let schema = Schema([
    RepositoryRecord.self, ParsedPost.self, ParsedConnection.self, ParsedMedia.self, ParsedProfile.self
  ])
  let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
  return try ModelContainer(for: schema, configurations: [configuration])
}
