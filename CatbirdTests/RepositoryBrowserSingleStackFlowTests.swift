import Foundation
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
