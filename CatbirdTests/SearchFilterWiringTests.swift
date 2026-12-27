import Foundation
import Testing
import SwiftUI
#if os(iOS)
import UIKit
#endif
@testable import Catbird

@Suite("Search filter wiring")
struct SearchFilterWiringTests {
  @Test("search content hides behind suggestions exactly while they are up and fill the page")
  func suggestionsOverlayHidesPageOnlyWhereSuggestionsFillIt() {
    func hides(fill: Bool, focused: Bool) -> Bool {
      SearchSuggestionsOverlayGate.hidesPageContent(suggestionsFillPage: fill, isSearchFieldFocused: focused)
    }

    // iOS shows the suggestions exactly while the field is focused, so the page hides
    // then (the hide-keyboard key on iPad keeps the field focused)...
    #expect(hides(fill: true, focused: true))
    // ...and shows once the field loses focus, typed text or not: scrolling the
    // keyboard away removes the suggestions from a search that stays presented, and a
    // hidden page there would leave the screen blank.
    #expect(!hides(fill: true, focused: false))

    // Suggestions that drop down from the toolbar field (macOS) never hide the page.
    #expect(!hides(fill: false, focused: true))
    #expect(!hides(fill: false, focused: false))

    // On iOS the suggestions fill the page on every size class, a full-size iPad included.
    #if os(iOS) && !targetEnvironment(macCatalyst)
    #expect(SearchSuggestionsOverlayGate.suggestionsFillPage)
    #else
    #expect(!SearchSuggestionsOverlayGate.suggestionsFillPage)
    #endif
  }

  @Test("the suggestions container is transparent only where the page is hidden behind it")
  func suggestionsBackgroundIsTransparentOnlyOverAHiddenPage() {
    #expect(SearchSuggestionsOverlayGate.suggestionsBackground(suggestionsFillPage: true) == .hidden)
    #expect(SearchSuggestionsOverlayGate.suggestionsBackground(suggestionsFillPage: false) == .automatic)

    // Wherever the container is transparent, the page hides whenever the suggestions
    // are up (a focused field) and shows whenever they are not, so the page never
    // shows through them and the screen is never left blank.
    for fill in [false, true]
    where SearchSuggestionsOverlayGate.suggestionsBackground(suggestionsFillPage: fill) == .hidden {
      for focused in [false, true] {
        #expect(SearchSuggestionsOverlayGate.hidesPageContent(
          suggestionsFillPage: fill, isSearchFieldFocused: focused
        ) == focused)
      }
    }
  }

  @Test("committed saved-query echo is ignored without blocking real edits")
  func savedQueryEchoDisposition() {
    #expect(!SearchQueryUpdateGate.shouldProcess(
      incoming: "saved", current: "saved", isCommitted: true
    ))
    #expect(SearchQueryUpdateGate.shouldProcess(
      incoming: "saved plus edit", current: "saved", isCommitted: true
    ))
    #expect(SearchQueryUpdateGate.shouldProcess(
      incoming: "typing", current: "typing", isCommitted: false
    ))
  }

  @Test("new request generations reject stale responses and retain snapshots")
  func generationRejectsStaleResponses() {
    var generation = SearchRequestGeneration()
    var oldFilters = SearchFilterState()
    oldFilters.sort = .top
    let old = generation.begin(query: "old", filters: oldFilters)
    var newFilters = SearchFilterState()
    newFilters.sort = .latest
    let current = generation.begin(query: "new", filters: newFilters)

    #expect(old.query == "old")
    #expect(old.filters.sort == .top)
    #expect(!generation.accepts(old))
    #expect(generation.accepts(current))
    #expect(current.filters.toSearchPostsV2Parameters(query: current.query).sort == "recent")
  }

  @Test("all post search paths use searchPostsV2 parameters")
  func allPostSearchPathsUseSearchPostsV2Parameters() throws {
    let source = try sourceFile("Catbird/Features/Search/ViewModels/RefinedSearchViewModel.swift")

    let initialSearch = try #require(functionBody("private func searchPosts", in: source))
    #expect(initialSearch.contains("toSearchPostsV2Parameters"))
    #expect(initialSearch.contains("client.app.bsky.feed.searchPostsV2"))

    let pagination = try #require(functionBody("private func loadMorePosts", in: source))
    #expect(pagination.contains("toSearchPostsV2Parameters"))
    #expect(pagination.contains("client.app.bsky.feed.searchPostsV2"))
    #expect(pagination.contains("cursor: cursor"))
  }

  @Test("Hashtag pages preserve the tag and language and map Latest to recent")
  func hashtagPages() {
    let filters = SearchFilterState(sort: .latest, hashtag: "#猫", language: "ja")
    let page = filters.toSearchPostsV2Parameters(query: "", cursor: "next", limit: 30)
    #expect(page.query == nil)
    #expect(page.hashtags == ["猫"])
    #expect(page.languages?.count == 1)
    #expect(page.sort == "recent")
    #expect(page.cursor == "next")
  }

  @Test("starter pack search uses generated graph endpoint and cursor")
  func starterPackSearchUsesGeneratedGraphEndpointAndCursor() throws {
    let source = try sourceFile("Catbird/Features/Search/ViewModels/RefinedSearchViewModel.swift")

    let page = try #require(functionBody("private func starterPackPage", in: source))
    #expect(page.contains("client.app.bsky.graph.searchStarterPacksV2("))
    #expect(page.contains("response.starterPacks.map(DiscoverySuggestions.summary)"))
    #expect(page.contains("guard cursor == nil, DiscoverySuggestions.unsupported(error)"))
    #expect(page.contains("client.app.bsky.graph.searchStarterPacks("))

    let initial = try #require(functionBody("private func searchStarterPacks", in: source))
    #expect(initial.contains("starterPackPage("))
    #expect(initial.contains("legacy: false"))
    #expect(initial.contains("usesLegacyPackSearch = page.legacy"))
    #expect(initial.contains("starterPackCursor = page.cursor"))

    let pagination = try #require(functionBody("private func loadMoreStarterPacks", in: source))
    #expect(pagination.contains("starterPackPage("))
    #expect(pagination.contains("cursor: cursor, legacy: usesLegacyPackSearch"))
    #expect(pagination.contains("Set(starterPackResults.map"))
    #expect(pagination.contains("starterPackCursor = page.cursor"))
  }

  @Test("filter changes and full searches reset pagination")
  func filterChangesResetPagination() throws {
    let source = try sourceFile("Catbird/Features/Search/ViewModels/RefinedSearchViewModel.swift")
    let begin = try #require(functionBody("private func beginSearchRequest", in: source))
    #expect(begin.contains("resetPaginationCursors()"))
    let schedule = try #require(functionBody("private func scheduleSearch", in: source))
    let snapshot = try #require(schedule.range(of: "let request = beginSearchRequest()"))
    let task = try #require(schedule.range(of: "Task"))
    #expect(snapshot.lowerBound < task.lowerBound)

    let applyFilters = try #require(functionBody("public func applyFilterState", in: source))
    #expect(applyFilters.contains("filterState = state"))
    #expect(applyFilters.contains("scheduleSearch(client: client)"))

    let setScope = try #require(functionBody("public func setScope", in: source))
    #expect(setScope.contains("selectedContentType = scope"))
    #expect(setScope.contains("scheduleSearch(client: client)"))
  }

  @Test("saved search state is loaded before the committed search")
  func savedSearchLoadsStateBeforeSearching() throws {
    let source = try sourceFile("Catbird/Features/Search/ViewModels/RefinedSearchViewModel.swift")
    let load = try #require(functionBody("public func loadAndApplySavedSearch", in: source))
    let query = try #require(load.range(of: "searchQuery = savedSearch.query"))
    let filters = try #require(load.range(of: "filterState = savedSearch.filters"))
    let visibleQuery = try #require(load.range(of: "onQueryLoaded(savedSearch.query)"))
    let search = try #require(load.range(of: "commitSearch(client: client)"))

    #expect(query.lowerBound < search.lowerBound)
    #expect(filters.lowerBound < search.lowerBound)
    #expect(visibleQuery.lowerBound < search.lowerBound)
  }

  @Test("refresh retains response cursors for pagination")
  func refreshRetainsCursors() throws {
    let source = try sourceFile("Catbird/Features/Search/ViewModels/RefinedSearchViewModel.swift")
    let refresh = try #require(functionBody("public func refreshSearch", in: source))
    #expect(refresh.contains("executeSearchForCurrentScope"))
  }

  @Test("both saved-search selection paths propagate the visible query")
  func savedSearchSelectionPropagatesVisibleQuery() throws {
    let refined = try sourceFile("Catbird/Features/Search/Views/RefinedSearchView.swift")
    let discovery = try sourceFile("Catbird/Features/Search/Views/MainViews/DiscoveryView.swift")
    #expect(refined.contains("onQueryLoaded: { searchText = $0 }"))
    #expect(discovery.contains("onQueryLoaded: onQueryLoaded"))

    let viewModel = try sourceFile("Catbird/Features/Search/ViewModels/RefinedSearchViewModel.swift")
    let update = try #require(functionBody("public func updateSearch", in: viewModel))
    let gate = try #require(update.range(of: "SearchQueryUpdateGate.shouldProcess"))
    let reset = try #require(update.range(of: "isCommittedSearch = false"))
    #expect(gate.lowerBound < reset.lowerBound)
  }

  @Test("search UI exposes only honest inline filters")
  func honestFilterUI() throws {
    let refined = try sourceFile("Catbird/Features/Search/Views/RefinedSearchView.swift")
    #expect(refined.contains("SearchFilterBar("))
    #expect(refined.contains("onUpdateFilters:"))
    #expect(refined.contains("SearchFiltersSheet("))

    let support = try sourceFile("Catbird/Features/Search/Views/UIKit/SearchSupportViews.swift")
    #expect(support.contains("SearchFilterBar("))
    #expect(support.contains("onUpdateFilters:"))

    let bar = try sourceFile("Catbird/Features/Search/Views/Components/SearchFilterBar.swift")
    #expect(bar.contains(".presentationCompactAdaptation(.popover)"))
    #expect(bar.contains("clearTypedFilter"))
  }

  @Test("trending topic artwork uses continuous card tokens and Reduce-Motion-aware press feedback")
  func trendingTopicArtworkInteractivityAndTokens() throws {
    let artwork = try sourceFile("Catbird/Features/Search/Views/Components/TrendingTopicArtwork.swift")
    #expect(artwork.contains(".catbirdClip(.sm)"))
    #expect(artwork.contains(".catbirdElevation(.raised)"))
    #expect(artwork.contains("accessibilityReduceMotion"))
    #expect(artwork.contains("TrendingTopicRowButtonStyle"))
    #expect(!artwork.contains(".allowsHitTesting(false)"))
    #expect(!artwork.contains(".transaction { $0.animation = nil }"))

    let section = try sourceFile("Catbird/Features/Search/Views/Sections/TrendingTopicsSection.swift")
    #expect(section.contains("TrendingTopicRowButtonStyle()"))
  }

}

// MARK: - Search field focus and reconciliation

extension SearchFilterWiringTests {
  @Test("recent search fill arrow restores focus after iPad deactivation while staying silent when focus holds (ctl #13)")
  func recentSearchFillFocusStateMachine() throws {
    // iPhone path: focus stays true across the fill tap, so no focus toggle is requested.
    var iphoneState = SearchHistoryRefillState()
    let iphoneToken = iphoneState.begin(query: "tmz", isCurrentlyFocused: true)
    #expect(!iphoneState.shouldRestoreFocus(token: iphoneToken, currentText: "tmz", isCurrentlyFocused: true))
    iphoneState.complete(token: iphoneToken)
    #expect(!iphoneState.isPending(token: iphoneToken))

    // iPad path A: UIKit deactivates search before onFill runs.
    var ipadBefore = SearchHistoryRefillState()
    let ipadTokenA = ipadBefore.begin(query: "tmz", isCurrentlyFocused: false)
    #expect(ipadBefore.shouldRestoreFocus(token: ipadTokenA, currentText: "tmz", isCurrentlyFocused: false))
    // An empty-string wipe pushed while unfocused mid-deactivation does not cancel the pending refill.
    let cancelledOnUnfocusedEmpty = ipadBefore.cancelIfTextDiverged("", isFocused: false)
    #expect(!cancelledOnUnfocusedEmpty)
    #expect(ipadBefore.shouldRestoreFocus(token: ipadTokenA, currentText: "", isCurrentlyFocused: false))

    // iPad path B: focus drops just after onFill runs.
    var ipadAfter = SearchHistoryRefillState()
    let ipadTokenB = ipadAfter.begin(query: "tmz", isCurrentlyFocused: true)
    ipadAfter.recordFocusChange(false)
    #expect(ipadAfter.shouldRestoreFocus(token: ipadTokenB, currentText: "tmz", isCurrentlyFocused: false))

    // User editing or clearing the query while focused cancels the refill cleanly.
    let cancelledOnUserEdit = ipadAfter.cancelIfTextDiverged("tmz news", isFocused: true)
    #expect(cancelledOnUserEdit)
    #expect(!ipadAfter.isPending(token: ipadTokenB))

    var clearWhileFocused = SearchHistoryRefillState()
    let clearToken = clearWhileFocused.begin(query: "tmz", isCurrentlyFocused: true)
    let cancelledOnFocusedClear = clearWhileFocused.cancelIfTextDiverged("", isFocused: true)
    #expect(cancelledOnFocusedClear)
    #expect(!clearWhileFocused.isPending(token: clearToken))

    // Verify RefinedSearchView wires RecentSearchesSection.onFill through fillRecentSearch
    // and scopes UIKit window inspection strictly to its own hostWindowRef (never all connectedScenes).
    let refined = try sourceFile("Catbird/Features/Search/Views/RefinedSearchView.swift")
    #expect(refined.contains("fillRecentSearch(entry)"))
    #expect(refined.contains("SearchHostWindowAnchor(windowRef: hostWindowRef)"))
    #expect(!refined.contains("UIApplication.shared.connectedScenes"))
  }

  #if os(iOS)
  @Test("reconcileFocusedSearchFieldText only modifies the originating window and never another window (ctl #13)")
  @MainActor
  func reconcileFocusedSearchFieldScopedToOriginatingWindow() {
    let activeScene = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }
    let makeWindow: () -> UIWindow = {
      if let activeScene {
        return UIWindow(windowScene: activeScene)
      }
      return UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
    }

    let windowA = makeWindow()
    let vcA = UIViewController()
    let searchBarA = UISearchBar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
    searchBarA.text = ""
    vcA.view.addSubview(searchBarA)
    windowA.rootViewController = vcA
    windowA.isHidden = false

    let windowB = makeWindow()
    let vcB = UIViewController()
    let searchBarB = UISearchBar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
    searchBarB.text = "other window query"
    vcB.view.addSubview(searchBarB)
    windowB.rootViewController = vcB
    windowB.isHidden = false

    defer {
      searchBarA.searchTextField.resignFirstResponder()
      searchBarB.searchTextField.resignFirstResponder()
      windowA.isHidden = true
      windowB.isHidden = true
    }

    windowB.makeKeyAndVisible()
    _ = searchBarB.searchTextField.becomeFirstResponder()

    // Reconciling for windowA (or nil / hidden window) must NOT touch windowB's focused search field.
    let touchedNil = RefinedSearchView.reconcileFocusedSearchFieldText(expected: "tmz", in: nil)
    #expect(!touchedNil)
    let touchedOther = RefinedSearchView.reconcileFocusedSearchFieldText(expected: "tmz", in: windowA)
    #expect(!touchedOther)
    #expect(searchBarB.searchTextField.text == "other window query")

    // Hidden originating window is also a no-op.
    windowB.isHidden = true
    let touchedHidden = RefinedSearchView.reconcileFocusedSearchFieldText(expected: "tmz", in: windowB)
    #expect(!touchedHidden)
    #expect(searchBarB.searchTextField.text == "other window query")

    // When windowA itself owns the focused search field, reconciliation updates windowA only.
    windowB.isHidden = false
    windowA.makeKeyAndVisible()
    let focusedA = searchBarA.searchTextField.becomeFirstResponder()
    #expect(focusedA)
    let touchedOriginating = RefinedSearchView.reconcileFocusedSearchFieldText(expected: "tmz", in: windowA)
    #expect(touchedOriginating)
    #expect(searchBarA.searchTextField.text == "tmz")
    #expect(searchBarB.searchTextField.text == "other window query")
  }
  #endif

  private func sourceFile(_ relativePath: String) throws -> String {
    let testsDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let repositoryRoot = testsDirectory.deletingLastPathComponent()
    return try String(contentsOf: repositoryRoot.appendingPathComponent(relativePath), encoding: .utf8)
  }

  private func functionBody(_ signature: String, in source: String) -> String? {
    guard let signatureRange = source.range(of: signature),
          let bodyStart = source[signatureRange.upperBound...].firstIndex(of: "{")
    else { return nil }

    var depth = 0
    var index = bodyStart
    while index < source.endIndex {
      switch source[index] {
      case "{": depth += 1
      case "}":
        depth -= 1
        if depth == 0 { return String(source[bodyStart...index]) }
      default: break
      }
      index = source.index(after: index)
    }
    return nil
  }
}
