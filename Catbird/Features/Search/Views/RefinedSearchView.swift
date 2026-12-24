//
//  RefinedSearchView.swift
//  Catbird
//
//  Created on 3/9/25.
//

import SwiftUI
import Petrel
import OSLog
import TipKit
import Observation
#if os(iOS)
import UIKit
#endif

/// Whether the search page hides its own content behind `.searchSuggestions`, and
/// whether the native suggestions container is transparent.
///
/// On iOS the search field sits in the navigation bar drawer, and the native
/// suggestions are a full-page UIKit list on every size class: an iPhone in either
/// orientation and a full-size iPad alike. Its container is made transparent so the
/// themed (Dim, Black) background shows below the last suggestion row, which would
/// also let `DiscoveryView`, `TypeaheadView` or `ResultsView` show through, so the
/// page is hidden while the suggestions are up.
///
/// iOS shows the suggestions exactly while the search field is focused: they come up
/// with focus (the suggestion content is never empty: typeahead, recent searches or
/// the empty-history hint) and stay up when the iPad keyboard's hide key leaves the
/// field focused. Once the field loses focus they are gone, even in a search that
/// stays presented with typed text, as after the keyboard is dragged away by
/// scrolling the suggestions; the page must then show, or the screen would be blank.
/// So the field's focus, not the query or search state, decides. On macOS the
/// suggestions drop down from the toolbar field, so the page stays visible behind
/// them and they keep their default background. The container is transparent only
/// where the page is hidden behind it.
enum SearchSuggestionsOverlayGate {
  /// True on iOS, where the native suggestions cover the whole page on every size
  /// class. False on macOS, where they drop down from the toolbar field; Mac Catalyst
  /// is treated the same way, keeping the suggestions' default background.
  static var suggestionsFillPage: Bool {
    #if os(iOS) && !targetEnvironment(macCatalyst)
    return true
    #else
    return false
    #endif
  }

  /// True while the native suggestions cover the page: where they fill it, they are
  /// up exactly while the search field is focused.
  static func hidesPageContent(suggestionsFillPage: Bool, isSearchFieldFocused: Bool) -> Bool {
    suggestionsFillPage && isSearchFieldFocused
  }

  /// The native suggestions container's background: hidden (transparent) only where
  /// the suggestions fill the page and so hide it, never over a visible page.
  static func suggestionsBackground(suggestionsFillPage: Bool) -> Visibility {
    suggestionsFillPage ? .hidden : .automatic
  }
}

/// Coordinates recent-search fill-arrow taps so iPadOS search-controller deactivation
/// during the tap cannot leave the search field unfocused or cleared.
struct SearchHistoryRefillState: Equatable, Sendable {
  private(set) var activeToken: UUID?
  private(set) var targetQuery: String?
  private(set) var observedFocusLoss = false

  @discardableResult
  mutating func begin(query: String, isCurrentlyFocused: Bool, token: UUID = UUID()) -> UUID {
    activeToken = token
    targetQuery = query
    observedFocusLoss = !isCurrentlyFocused
    return token
  }

  mutating func recordFocusChange(_ isFocused: Bool) {
    guard activeToken != nil else { return }
    if !isFocused {
      observedFocusLoss = true
    }
  }

  func isPending(token: UUID) -> Bool {
    activeToken == token && targetQuery != nil
  }

  func shouldRestoreFocus(token: UUID, currentText: String, isCurrentlyFocused: Bool) -> Bool {
    guard activeToken == token, let targetQuery else { return false }
    let textMatchesOrWasClearedDuringDeactivation =
      currentText == targetQuery || (currentText.isEmpty && !isCurrentlyFocused)
    guard textMatchesOrWasClearedDuringDeactivation else { return false }
    return observedFocusLoss || !isCurrentlyFocused
  }

  /// Cancels an active refill if the text diverges due to user input, while ignoring
  /// an empty-string wipe pushed by UIKit while the search bar is unfocused mid-deactivation.
  @discardableResult
  mutating func cancelIfTextDiverged(_ newText: String, isFocused: Bool) -> Bool {
    guard let targetQuery else { return false }
    if newText == targetQuery { return false }
    if newText.isEmpty && !isFocused { return false }
    cancel()
    return true
  }

  mutating func complete(token: UUID) {
    guard activeToken == token else { return }
    cancel()
  }

  mutating func cancel() {
    activeToken = nil
    targetQuery = nil
    observedFocusLoss = false
  }
}

#if os(iOS)
@MainActor
final class SearchHostWindowRef {
  weak var window: UIWindow?
}

private struct SearchHostWindowAnchor: UIViewRepresentable {
  let windowRef: SearchHostWindowRef

  func makeUIView(context: Context) -> ProbeView {
    let view = ProbeView()
    view.backgroundColor = .clear
    view.isUserInteractionEnabled = false
    view.windowRef = windowRef
    return view
  }

  func updateUIView(_ uiView: ProbeView, context: Context) {
    uiView.windowRef = windowRef
    if let window = uiView.window {
      windowRef.window = window
    }
  }

  final class ProbeView: UIView {
    weak var windowRef: SearchHostWindowRef?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      windowRef?.window = window
    }
  }
}
#else
@MainActor
final class SearchHostWindowRef {}

private struct SearchHostWindowAnchor: View {
  let windowRef: SearchHostWindowRef
  var body: some View { EmptyView() }
}
#endif

/// Pure launch payload builder for opening Ask Catbird from Search, ensuring typed
/// queries preserve `.search(query:)` context and default to prefilling the composer.
enum AskCatbirdSearchHandoff {
    struct Launch: Equatable, Sendable {
        let context: CopilotContext
        let initialPrompt: String?
        let autoSend: Bool
    }

    static func makeLaunch(
        query: String,
        prefillPrompt: String? = nil,
        autoSend: Bool = false
    ) -> Launch {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPrompt = prefillPrompt?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedPrompt = trimmedPrompt.flatMap { $0.isEmpty ? nil : $0 }
        let contextQuery = trimmedQuery.isEmpty ? (resolvedPrompt ?? "") : trimmedQuery
        let targetContext: CopilotContext = contextQuery.isEmpty ? .general : .search(query: contextQuery)
        return Launch(
            context: targetContext,
            initialPrompt: resolvedPrompt,
            autoSend: autoSend
        )
    }
}

/// A modernized search view that leverages iOS 18 features for a better search experience
struct RefinedSearchView: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
    // MARK: - Properties
    
    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var catbirdTheme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.locale) private var locale
    @State private var viewModel: RefinedSearchViewModel
    @State private var isTabVisible = false
    
    // UI state
    @State private var searchText = ""
    @State private var isShowingAllTrendingTopics = false
    @State private var isShowingAllSavedSearches = false  // SRCH-015: All saved searches sheet
    @State private var isShowingSaveSearchSheet = false  // SRCH-015: Save search UI
    @State private var isShowingSuggestedProfiles = false
    @State private var isShowingAddFeedSheet = false
    @State private var isShowingFiltersSheet = false
    @FocusState private var isSearchFieldFocused: Bool
    @State private var refillState = SearchHistoryRefillState()
    @State private var refillFocusTask: Task<Void, Never>?
    @State private var hostWindowRef = SearchHostWindowRef()
    @State private var lastHandledSearchRequestID: UUID?
    @State private var isApplyingPendingSearchRequest = false

  private let hostsNavigationStack: Bool
    private let logger = Logger(subsystem: "blue.catbird", category: "RefinedSearchView")
    
    // MARK: - Initialization
    
  init(appState: AppState, hostsNavigationStack: Bool = true) {
    self.hostsNavigationStack = hostsNavigationStack
        self._viewModel = State(initialValue: RefinedSearchViewModel(appState: appState))
    }
    
    // MARK: - Main Body
    
    var body: some View {
        navigationStack
        .background(
            SearchHostWindowAnchor(windowRef: hostWindowRef)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        )
        .onChange(of: sceneContext.navigationManager.reselectionCount(for: 1)) { _, _ in
            handleTabReselection()
        }
        .onChange(of: searchText) { _, newText in
            if refillState.cancelIfTextDiverged(newText, isFocused: isSearchFieldFocused) {
                refillFocusTask?.cancel()
                refillFocusTask = nil
            }
            updateSearchWithText(newText)
        }
        .onChange(of: isSearchFieldFocused) { _, isFocused in
            refillState.recordFocusChange(isFocused)
        }
        .onChange(of: sceneContext.pendingSearchRequest?.id) { _, _ in
            applyPendingSearchRequestIfNeeded()
        }
        // selectedContentType handler moved next to the scope binding
        .onAppear {
            initializeOnAppear()
            applyPendingSearchRequestIfNeeded()
        }
        .onDisappear {
            handleViewDisappear()
        }
        .sheet(isPresented: $isShowingAllTrendingTopics) {
            AllTrendingTopicsView(
                topics: viewModel.trendingTopics,
                clusterTrends: viewModel.clusterTrends,
                selectedSource: viewModel.effectiveTrendingSource,
                onSelect: handleTopicSelection,
                onSelectClusterTrend: handleClusterTrendSelection,
                onSelectSource: { viewModel.selectedTrendSource = $0 }
            )
        }
        .sheet(isPresented: $isShowingAllSavedSearches) {
            AllSavedSearchesView(
                savedSearches: viewModel.savedSearches,
                onSelect: { savedSearch in
                    isShowingAllSavedSearches = false
                    if let client = appState.atProtoClient {
                        viewModel.loadAndApplySavedSearch(
                            savedSearch,
                            client: client,
                            onQueryLoaded: { searchText = $0 }
                        )
                    }
                },
                onDelete: { savedSearch in
                    viewModel.deleteSavedSearch(savedSearch.id)
                }
            )
        }
        .sheet(isPresented: $isShowingSaveSearchSheet) {
            // SRCH-015: Save search sheet
            SaveSearchSheet(
                query: viewModel.searchQuery,
                filters: viewModel.filterState,
                contentType: viewModel.selectedContentType,
                onSave: { name in
                    let savedSearch = SavedSearch(
                        name: name,
                        query: viewModel.searchQuery,
                        filters: viewModel.filterState,
                        contentType: viewModel.selectedContentType
                    )
                    viewModel.saveSearch(savedSearch)
                }
            )
        }
        .sheet(isPresented: $isShowingFiltersSheet) {
            SearchFiltersSheet(
                initialState: viewModel.filterState,
                onApply: { state in
                    if let client = appState.atProtoClient {
                        viewModel.applyFilterState(state, client: client)
                    }
                }
            )
        }
        .sheet(isPresented: $isShowingAddFeedSheet) {
            AddFeedSheet()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
          .catbirdPresentationBackground()
        }
    }
    
    // MARK: - Computed Properties
    
  private var navigationPath: Binding<CatbirdNavigationPath> {
        sceneContext.navigationManager.pathBinding(for: 1)
    }

    /// The active-filter chip bar applies to post results (Top + Latest scopes).
    private var shouldShowFilterBar: Bool {
        viewModel.searchState == .results
            && (viewModel.selectedContentType == .top || viewModel.selectedContentType == .latest)
    }

    /// Post filters remain accessible whenever a query or results are active.
    private var canAccessFilters: Bool {
        !activeSearchQuery.isEmpty
            || viewModel.searchState == .results
            || viewModel.filterState.activeFilterCount > 0
    }

    /// Subtle reminder shown when post-only filters are active while browsing People, Feeds, or Packs.
    private var shouldShowPostFiltersScopeNote: Bool {
        viewModel.searchState == .results
            && viewModel.filterState.activeFilterCount > 0
            && viewModel.selectedContentType != .top
            && viewModel.selectedContentType != .latest
    }

    private var canSaveCurrentSearch: Bool {
        viewModel.searchState == .results
            && viewModel.isCommittedSearch
            && !viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isCurrentSearchSaved: Bool {
        let query = viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return false }
        return viewModel.savedSearches.contains { saved in
            saved.query.caseInsensitiveCompare(query) == .orderedSame
                && saved.filters == viewModel.filterState
                && saved.resolvedContentType == viewModel.selectedContentType
        }
    }

    /// Always keep all 5 scopes visible so post filters never silently delete People/Feeds/Packs.
    private var availableScopes: [ContentType] {
        ContentType.allCases
    }

    /// On iPadOS, render search suggestions/history in a SwiftUI overlay instead of UIKit's
    /// `.searchSuggestions` table so tapping `arrow.up.left` ("Edit <query>") never triggers
    /// UISearchController deactivation and clears the field (ctl #13).
    private var usesSwiftUISearchOverlay: Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        return UIDevice.current.userInterfaceIdiom == .pad
        #else
        return false
        #endif
    }

    private var scopeSelectionBinding: Binding<ContentType> {
        Binding(
            get: { viewModel.selectedContentType },
            set: { newScope in
                handleScopeSelection(newScope)
            }
        )
    }
    
    /// True while the page is hidden behind the suggestions list (native on iPhone,
    /// SwiftUI overlay on iPadOS); see `SearchSuggestionsOverlayGate`.
    private var hidesPageBehindSearchSuggestions: Bool {
        SearchSuggestionsOverlayGate.hidesPageContent(
            suggestionsFillPage: SearchSuggestionsOverlayGate.suggestionsFillPage,
            isSearchFieldFocused: isSearchFieldFocused
        )
    }

    @ViewBuilder
    private var navigationStack: some View {
        #if os(iOS)
      if hostsNavigationStack {
        AdaptiveDetailNavigationStack(path: navigationPath) { listPath in
          mainContentContainer(navigationPath: listPath)
        } destination: { destination, detailPath in
          destinationView(for: destination, path: detailPath)
        }
      } else {
        mainContentContainer(navigationPath: navigationPath)
        }
        #else
        NavigationStack(path: navigationPath) {
            mainContentContainer(navigationPath: navigationPath)
          .modifier(CatbirdRouteDestinationModifier(appState: appState, path: navigationPath))
        }
        #endif
    }

    @ViewBuilder
  private func mainContentContainer(navigationPath: Binding<CatbirdNavigationPath>) -> some View {
        ZStack {
            // Full-width semantic background layer (respects Dim and Black themes)
            Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme)
                .ignoresSafeArea()

            // Edge-to-edge content; individual rows constrain via .mainContentFrame()
            VStack(spacing: 0) {
                if shouldShowFilterBar && viewModel.filterState.activeFilterCount > 0 {
                    SearchFilterBar(
                        filterState: viewModel.filterState,
                        locale: locale,
                        onFiltersTap: { isShowingFiltersSheet = true },
                        onResetFilters: {
                            if let client = appState.atProtoClient {
                                viewModel.applyFilterState(
                                    SearchFilterState(sort: viewModel.filterState.sort),
                                    client: client
                                )
                            }
                        }
                    )
                    .transition(.move(edge: .top).combined(with: .opacity))
                } else if shouldShowPostFiltersScopeNote {
                    postFiltersScopeNoteBanner
                }
                mainContentArea(navigationPath: navigationPath)
            }
            .opacity(hidesPageBehindSearchSuggestions ? 0 : 1)
            .allowsHitTesting(!hidesPageBehindSearchSuggestions)
            .accessibilityHidden(hidesPageBehindSearchSuggestions)

            if usesSwiftUISearchOverlay && isSearchFieldFocused {
                ipadSearchOverlay(navigationPath: navigationPath)
            }
        }
        .navigationTitle("Search")
        .modifier(
            SearchBarScopePlatformModifier(
                searchText: $searchText,
                isSearchFieldFocused: $isSearchFieldFocused,
                selectedScope: scopeSelectionBinding,
                availableScopes: availableScopes
            )
        )
        .modifier(
            ConditionalSearchSuggestionsModifier(usesSwiftUISearchOverlay: usesSwiftUISearchOverlay) {
                searchSuggestionsContent(navigationPath: navigationPath)
            }
        )
        // Targets the native suggestions list (the page's own lists set their own
        // background): on iOS it is transparent so the ZStack's themed background
        // shows below the last row; see SearchSuggestionsOverlayGate.
        .scrollContentBackground(
            SearchSuggestionsOverlayGate.suggestionsBackground(
                suggestionsFillPage: SearchSuggestionsOverlayGate.suggestionsFillPage
            )
        )
        // Configure the native suggestions list, not just the discovery scroll view.
        // Short history must still accept a vertical pan to dismiss the keyboard.
        .scrollDismissesKeyboard(.interactively)
        .scrollBounceBehavior(.always, axes: .vertical)
        .onSubmit(of: .search) {
            commitSearch()
        }
        #if !targetEnvironment(macCatalyst)
        .toolbar {
            if canSaveCurrentSearch {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isShowingSaveSearchSheet = true
                    } label: {
                        Image(systemName: isCurrentSearchSaved ? "bookmark.fill" : "bookmark")
                    }
                    .accessibilityIdentifier("searchToolbarSaveButton")
                    .accessibilityLabel(
                        isCurrentSearchSaved
                            ? Text("Saved Search", comment: "Toolbar button label when current search is saved")
                            : Text("Save Search", comment: "Toolbar button label to save current search")
                    )
                }
            }
            if canAccessFilters {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isShowingFiltersSheet = true
                    } label: {
                        Image(
                            systemName: viewModel.filterState.activeFilterCount > 0
                                ? "line.3.horizontal.decrease.circle.fill"
                                : "line.3.horizontal.decrease.circle"
                        )
                    }
                    .accessibilityIdentifier("searchToolbarFiltersButton")
                    .accessibilityLabel(
                        viewModel.filterState.activeFilterCount > 0
                            ? Text("Filters, \(viewModel.filterState.activeFilterCount) active", comment: "Toolbar button accessibility label showing active search filter count")
                            : Text("Filters", comment: "Toolbar button accessibility label for search filters")
                    )
                }
            }
            ToolbarItem(placement: .primaryAction) {
                searchMenuButton
            }
            ToolbarItem(placement: .primaryAction) {
                SettingsAvatarToolbarButton {
                    sceneContext.presentSettings(.home)
                }
            }
        }
        #endif
        .sheet(isPresented: $isShowingSuggestedProfiles) {
            SuggestedProfilesSheet(
                profiles: viewModel.suggestedProfiles,
        category: viewModel.selectedSuggestedCategory,
                onSelect: { profile in
                    isShowingSuggestedProfiles = false
                    navigationPath.wrappedValue.append(NavigationDestination.profile(profile.did.didString()))
                }
            )
        }
    }
    
    // Custom contentTypeSegment removed in favor of native .searchScopes
    
  private func mainContentArea(navigationPath: Binding<CatbirdNavigationPath>) -> some View {
        Group {
            switch viewModel.searchState {
            case .idle:
                discoveryView(navigationPath: navigationPath)
                    .transition(.opacity)
                    .onAppear { logger.debug("Showing discoveryView") }
                
            case .searching:
                // The suggestions repeat this typeahead while they cover the page, so it
                // is left out then: the page's accessibilityHidden does not reach the
                // rows of its List, which would stay in the accessibility tree beside
                // the suggestions' own rows.
                if hidesPageBehindSearchSuggestions {
                    Color.clear
                } else {
                    typeaheadView(navigationPath: navigationPath)
                        .transition(.opacity)
                        .onAppear { logger.debug("Showing typeaheadView") }
                }
                
            case .results:
                resultsView(navigationPath: navigationPath)
                    .transition(.opacity)
                    .onAppear { logger.debug("Showing resultsView") }
                
            case .loading:
                loadingView
                    .transition(.opacity)
                    .onAppear { logger.debug("Showing loadingView") }
            }
        }
        .animation(.smooth(duration: 0.25), value: viewModel.searchState)
        .onChange(of: viewModel.searchState) { oldState, newState in
            logger.debug("Search state changed from \(String(describing: oldState)) to \(String(describing: newState))")
        }
    }
    
  private func discoveryView(navigationPath: Binding<CatbirdNavigationPath>) -> some View {
        DiscoveryView(
            viewModel: viewModel,
            path: navigationPath,
            showAllTrendingTopics: $isShowingAllTrendingTopics,
            showAllSavedSearches: $isShowingAllSavedSearches,
            showSuggestedProfiles: $isShowingSuggestedProfiles,
            showAddFeedSheet: $isShowingAddFeedSheet,
            onQueryLoaded: { searchText = $0 },
            onSelectTopic: handleTopicSelection
        )
    }

    private var postFiltersScopeNoteBanner: some View {
        HStack(spacing: Space.sm) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .foregroundStyle(catbirdTheme.text(.secondary))
                .accessibilityHidden(true)
            Text("Post filters apply to Top and Latest results.")
                .appFont(AppTextRole.caption)
                .foregroundStyle(catbirdTheme.text(.secondary))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.xs)
            Button("View Posts") {
                handleScopeSelection(.top)
            }
            .buttonStyle(.catbird(.quiet, size: .sm))
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.vertical, Space.xs)
        .background(catbirdTheme.surface(.card))
        .overlay(alignment: .bottom) {
            CatbirdHairline()
        }
    }

    /// SwiftUI-managed search suggestions and history overlay used on iPadOS so
    /// interactive rows (especially the `arrow.up.left` refill button) never race
    /// UIKit's UISearchController suggestion table dismissal (ctl #13).
    @ViewBuilder
  private func ipadSearchOverlay(navigationPath: Binding<CatbirdNavigationPath>) -> some View {
        List {
            if !trimmedSearchText.isEmpty {
                typeaheadSuggestions(navigationPath: navigationPath)
            } else if hasSearchHistory || !viewModel.savedSearches.isEmpty {
                searchHistorySuggestions(navigationPath: navigationPath)
                if !viewModel.savedSearches.isEmpty, appState.atProtoClient != nil {
                    ipadSavedSearchesOverlaySection
                }
            } else {
                SearchHistoryEmptyHint()
                    .modifier(SearchSuggestionRowModifier())
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(catbirdTheme.surface(.canvas))
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("search.ipadHistoryOverlay")
    }

    @ViewBuilder
    private var ipadSavedSearchesOverlaySection: some View {
        Section {
            ForEach(viewModel.savedSearches.prefix(5)) { savedSearch in
                Button {
                    guard let client = appState.atProtoClient else { return }
                    isSearchFieldFocused = false
                    viewModel.loadAndApplySavedSearch(
                        savedSearch,
                        client: client,
                        onQueryLoaded: { searchText = $0 }
                    )
                } label: {
                    HStack(spacing: Space.md) {
                        Image(systemName: "bookmark.fill")
                            .appFont(AppTextRole.body)
                            .foregroundStyle(catbirdTheme.accentChrome)
                            .frame(width: Space.xxl)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: Space.hairline) {
                            Text(savedSearch.name)
                                .appFont(AppTextRole.body)
                                .foregroundStyle(catbirdTheme.text(.primary))
                                .lineLimit(1)
                            Text(savedSearch.query)
                                .appFont(AppTextRole.caption)
                                .foregroundStyle(catbirdTheme.text(.secondary))
                                .lineLimit(1)
                        }

                        Spacer(minLength: Space.xs)

                        if let scope = savedSearch.contentType, scope != .top {
                            CatbirdBadge(Text(scope.localizedScopeTitle), tone: .neutral)
                        }
                    }
                    .padding(.horizontal, Space.screenMargin)
                    .frame(minHeight: ControlHeight.minHitTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(SearchSuggestionRowModifier())
            }
        } header: {
            HStack {
                Text("Saved Searches")
                    .appFont(AppTextRole.footnote.weight(.semibold))
                    .foregroundStyle(catbirdTheme.text(.secondary))
                Spacer()
                if viewModel.savedSearches.count > 5 {
                    Button("See All") {
                        isSearchFieldFocused = false
                        isShowingAllSavedSearches = true
                    }
                    .appFont(AppTextRole.footnote.weight(.semibold))
                    .foregroundStyle(catbirdTheme.accentText)
                }
            }
            .padding(.horizontal, Space.screenMargin)
            .padding(.top, Space.sm)
        }
    }

    private func handleScopeSelection(_ newScope: ContentType) {
        logger.debug("Search scope changed to \(newScope.title)")

        if isApplyingPendingSearchRequest {
            viewModel.selectedContentType = newScope
            return
        }

        guard let client = appState.atProtoClient else {
            viewModel.selectedContentType = newScope
            return
        }

        let trimmed = trimmedSearchText
        let currentQuery = viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        if viewModel.isCommittedSearch && !currentQuery.isEmpty && (trimmed.isEmpty || trimmed == currentQuery) {
            isSearchFieldFocused = false
            viewModel.setScope(newScope, client: client)
        } else if !trimmed.isEmpty {
            isSearchFieldFocused = false
            viewModel.selectedContentType = newScope
            viewModel.searchQuery = trimmed
            viewModel.commitSearch(client: client)
        } else {
            viewModel.setScope(newScope, client: client)
        }
    }
    
  private func typeaheadView(navigationPath: Binding<CatbirdNavigationPath>) -> some View {
        TypeaheadView(
            viewModel: viewModel,
            path: navigationPath,
            searchText: $searchText
        )
    }
    
  private func resultsView(navigationPath: Binding<CatbirdNavigationPath>) -> some View {
        @Bindable var bindableViewModel = viewModel
        return ResultsView(
            viewModel: viewModel,
            path: navigationPath,
            selectedContentType: $bindableViewModel.selectedContentType,
            onReset: { reset() }
        )
    }
    
    private var loadingView: some View {
        SearchLoadingSkeletonView()
    }
    
    // MARK: - Search Menu
    
    private var activeSearchQuery: String {
        let text = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return text }
        return viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canUseAskCatbird: Bool {
        CopilotAvailability.isAvailable
            && !appState.userDID.isEmpty
            && appState.ageAccess.allows(.generalContent)
    }

    private func presentAskCatbirdFromSearch(
        prompt: String? = nil,
        searchQuery overrideQuery: String? = nil,
        autoSend: Bool = false
    ) {
        guard canUseAskCatbird else { return }
        let launch = AskCatbirdSearchHandoff.makeLaunch(
            query: overrideQuery ?? activeSearchQuery,
            prefillPrompt: prompt,
            autoSend: autoSend
        )
        sceneContext.presentCopilot(
            context: launch.context,
            initialPrompt: launch.initialPrompt,
            autoSend: launch.autoSend,
            onDedicatedAction: { proposal in
                if case .preparePostDraft(let text) = proposal {
                    sceneContext.presentPostComposer(initialText: text)
                }
            }
        )
    }

    private var searchMenuButton: some View {
        Menu {
            if canUseAskCatbird {
                Button {
                    presentAskCatbirdFromSearch()
                } label: {
                    Label("Ask Catbird", systemImage: "sparkles")
                }

                Divider()
            }

            if canAccessFilters {
                Button {
                    isShowingFiltersSheet = true
                } label: {
                    if viewModel.filterState.activeFilterCount > 0 {
                        Label {
                            Text(
                                "Filters (\(viewModel.filterState.activeFilterCount))",
                                comment: "Search menu item to open post filters showing active filter count"
                            )
                        } icon: {
                            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                        }
                    } else {
                        Label {
                            Text("Filters", comment: "Search menu item to open post filters")
                        } icon: {
                            Image(systemName: "line.3.horizontal.decrease.circle")
                        }
                    }
                }

                Divider()
            }

            // SRCH-015: Save Search option
            if viewModel.isCommittedSearch && !viewModel.searchQuery.isEmpty {
                Button {
                    isShowingSaveSearchSheet = true
                } label: {
                    Label("Save Search", systemImage: "bookmark")
                }
                
                Divider()
            }
            
            Button {
                reset()
            } label: {
                Label("Reset Search", systemImage: "arrow.counterclockwise")
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("Search options")
    }
    
    // MARK: - Search Suggestions
    
    /// Native search suggestions shown while the field is focused: on iOS they replace
    /// the page, on macOS they drop down from the toolbar field. Three distinct
    /// states: typing (query + typeahead), history, and no history yet.
    @ViewBuilder
  private func searchSuggestionsContent(navigationPath: Binding<CatbirdNavigationPath>) -> some View {
        if !trimmedSearchText.isEmpty {
            typeaheadSuggestions(navigationPath: navigationPath)
        } else if hasSearchHistory {
            searchHistorySuggestions(navigationPath: navigationPath)
        } else {
            SearchHistoryEmptyHint()
                .modifier(SearchSuggestionRowModifier())
        }
    }

    private var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasSearchHistory: Bool {
        !viewModel.recentProfileSearches.isEmpty
            || (!viewModel.recentSearchEntries.isEmpty && appState.atProtoClient != nil)
    }

    /// Recent searches that contain the typed text, excluding an exact repeat of it.
    private var matchingRecentSearches: [RecentSearchEntry] {
        guard appState.atProtoClient != nil else { return [] }
        return viewModel.matchingRecentSearches(for: trimmedSearchText, limit: 3)
    }

    @ViewBuilder
  private func typeaheadSuggestions(navigationPath: Binding<CatbirdNavigationPath>) -> some View {
        let trimmed = trimmedSearchText
        let matchingRecent = matchingRecentSearches
        let profiles = viewModel.typeaheadProfiles

        VStack(spacing: 0) {
            Button {
                commitSearch()
            } label: {
                SearchSuggestionRow(systemImage: "magnifyingglass", tint: catbirdTheme.accentChrome) {
                    Text(
                        "Search for “\(trimmed)”",
                        comment: "Search suggestion row to submit the typed query — variable is the user's typed text"
                    )
                    .appFont(AppTextRole.body.weight(.medium))
                    .foregroundStyle(catbirdTheme.accentText)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("search.suggestion.submit")

            if canUseAskCatbird {
                CatbirdHairline(extent: .leadingInset(Space.screenMargin))

                Button {
                    let query = trimmed
                    isSearchFieldFocused = false
                    presentAskCatbirdFromSearch(prompt: query, searchQuery: query, autoSend: false)
                } label: {
                    SearchSuggestionRow(systemImage: "sparkles", tint: catbirdTheme.accentChrome) {
                        Text(
                            "Ask Catbird “\(trimmed)”",
                            comment: "Search suggestion row to ask Catbird directly about the typed query"
                        )
                        .appFont(AppTextRole.body.weight(.medium))
                        .foregroundStyle(catbirdTheme.accentText)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("search.suggestion.askCatbird")
            }

            if !matchingRecent.isEmpty || !profiles.isEmpty {
                Rectangle()
                    .fill(Color.dynamicBorder(appState.themeManager, currentScheme: colorScheme))
                    .frame(height: 0.5)
                    .padding(.leading, 16)
            }
        }
        .modifier(SearchSuggestionRowModifier())

        ForEach(matchingRecent) { entry in
            VStack(spacing: 0) {
                Button {
                    applyRecentSearch(entry)
                } label: {
                    SearchSuggestionRow(systemImage: "clock.arrow.circlepath", tint: .secondary) {
                        Text(entry.query)
                            .foregroundStyle(Color.dynamicText(appState.themeManager, style: .primary, currentScheme: colorScheme))
                    }
                }
                .buttonStyle(.plain)
                .accessibilityHint("Recent search")

                Rectangle()
                    .fill(Color.dynamicBorder(appState.themeManager, currentScheme: colorScheme))
                    .frame(height: 0.5)
                    .padding(.leading, 58)
            }
            .modifier(SearchSuggestionRowModifier())
        }

        if !profiles.isEmpty {
            // Keep header and profile rows in one suggestion block so XCUITest and VoiceOver
            // expose individual profile staticTexts while giving each row generous height.
            let lastProfileDID = profiles.last?.did
            VStack(alignment: .leading, spacing: 0) {
                Text("Profiles")
                    .appFont(AppTextRole.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 6)

                ForEach(profiles, id: \.did) { profile in
                    VStack(spacing: 0) {
                        Button {
                            handleProfileSelection(profile, navigationPath: navigationPath)
                        } label: {
                            profileSuggestionRow(profile)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if profile.did != lastProfileDID {
                            Rectangle()
                                .fill(Color.dynamicBorder(appState.themeManager, currentScheme: colorScheme))
                                .frame(height: 0.5)
                                .padding(.leading, 72)
                        }
                    }
                }
            }
            .modifier(SearchSuggestionRowModifier())
        }
    }

    @ViewBuilder
  private func searchHistorySuggestions(navigationPath: Binding<CatbirdNavigationPath>) -> some View {
        if !viewModel.recentProfileSearches.isEmpty {
            RecentProfilesSection(
                profiles: viewModel.recentProfileSearches,
                onSelect: { profile in
                    isSearchFieldFocused = false
                    navigationPath.wrappedValue.append(NavigationDestination.profile(profile.did.didString()))
                },
                onClear: {
                    viewModel.clearRecentProfileSearches()
                }
            )
            .modifier(SearchSuggestionRowModifier())
        }

        // Recent searches (G05)
        if !viewModel.recentSearchEntries.isEmpty, appState.atProtoClient != nil {
            RecentSearchesSection(
                entries: viewModel.recentSearchEntries,
                onSelect: { entry in
                    applyRecentSearch(entry)
                },
                onFill: { entry in
                    fillRecentSearch(entry)
                },
                onDelete: { entry in
                    viewModel.deleteRecentSearch(entry)
                },
                onClear: {
                    viewModel.clearRecentSearches()
                }
            )
        }
    }

    private func applyRecentSearch(_ entry: RecentSearchEntry) {
        cancelPendingRefill()
        guard let client = appState.atProtoClient else { return }
        isSearchFieldFocused = false
        viewModel.applyRecentSearchEntry(
            entry,
            client: client,
            onQueryLoaded: { searchText = $0 }
        )
    }

    private func fillRecentSearch(_ entry: RecentSearchEntry) {
        let query = entry.query
        refillFocusTask?.cancel()
        let token = refillState.begin(query: query, isCurrentlyFocused: isSearchFieldFocused)
        searchText = query

        refillFocusTask = Task { @MainActor in
            await ensureFilledSearchRemainsFocused(query: query, token: token)
        }
    }

    private func cancelPendingRefill() {
        refillFocusTask?.cancel()
        refillFocusTask = nil
        refillState.cancel()
    }

    @MainActor
    private func ensureFilledSearchRemainsFocused(query: String, token: UUID) async {
        defer {
            if refillState.isPending(token: token) {
                refillState.complete(token: token)
                refillFocusTask = nil
            }
        }

        // Brief observation window: on iPhone focus stays active, so no refocus is needed.
        try? await Task.sleep(for: .milliseconds(60))
        guard !Task.isCancelled else { return }
        guard refillState.shouldRestoreFocus(
            token: token,
            currentText: searchText,
            isCurrentlyFocused: isSearchFieldFocused
        ) else {
            return
        }

        // On iPadOS, tapping a button inside `.searchSuggestions` while the query is empty
        // can deactivate UISearchController before or as `onFill` runs. Wait for the
        // deactivation transition to settle before re-activating focus so UIKit does not
        // race the refill and wipe the native search field.
        await waitForSearchDeactivationToSettle()
        guard !Task.isCancelled, refillState.isPending(token: token) else { return }

        if searchText != query {
            searchText = query
            await Task.yield()
        }

        await focusSearchField()
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled, refillState.isPending(token: token) else { return }

        if !isSearchFieldFocused {
            await focusSearchField()
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, refillState.isPending(token: token) else { return }
        }

        if searchText != query {
            searchText = query
            await Task.yield()
        }
        reconcileFocusedSearchFieldText(expected: query)
    }

    @MainActor
    private func waitForSearchDeactivationToSettle() async {
        #if os(iOS)
        // Allow UIKit's search-controller dismissal transition (if any) to complete.
        for _ in 0..<8 {
            guard !Task.isCancelled else { return }
            if !hasActiveSearchTransitionCoordinator() {
                break
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        try? await Task.sleep(for: .milliseconds(180))
        #else
        await Task.yield()
        #endif
    }

    #if os(iOS)
    @MainActor
    private func hasActiveSearchTransitionCoordinator() -> Bool {
        Self.hasActiveSearchTransitionCoordinator(in: hostWindowRef.window)
    }

    @MainActor
    static func hasActiveSearchTransitionCoordinator(in window: UIWindow?) -> Bool {
        guard let window, !window.isHidden else { return false }
        if let scene = window.windowScene, scene.activationState != .foregroundActive {
            return false
        }
        var cursor: UIViewController? = window.rootViewController
        while let vc = cursor {
            if vc.transitionCoordinator != nil {
                return true
            }
            if let nav = vc as? UINavigationController, nav.transitionCoordinator != nil {
                return true
            }
            cursor = vc.presentedViewController
        }
        return false
    }

    @MainActor
    private func reconcileFocusedSearchFieldText(expected: String) {
        Self.reconcileFocusedSearchFieldText(expected: expected, in: hostWindowRef.window)
    }

    @MainActor
    @discardableResult
    static func reconcileFocusedSearchFieldText(expected: String, in window: UIWindow?) -> Bool {
        guard let window, !window.isHidden else { return false }
        if let scene = window.windowScene, scene.activationState != .foregroundActive {
            return false
        }
        guard let rootView = window.rootViewController?.view,
              let field = Self.findFocusedSearchTextField(in: rootView) else {
            return false
        }
        if field.text != expected {
            field.text = expected
            field.sendActions(for: .editingChanged)
        }
        let end = field.endOfDocument
        field.selectedTextRange = field.textRange(from: end, to: end)
        return true
    }

    @MainActor
    private static func findFocusedSearchTextField(in view: UIView) -> UISearchTextField? {
        if let field = view as? UISearchTextField, field.isFirstResponder {
            return field
        }
        for subview in view.subviews {
            if let match = findFocusedSearchTextField(in: subview) {
                return match
            }
        }
        return nil
    }
    #else
    @MainActor
    private func reconcileFocusedSearchFieldText(expected _: String) {}
    #endif

    private func profileSuggestionRow(_ profile: AppBskyActorDefs.ProfileViewBasic) -> some View {
        HStack(spacing: 12) {
            AsyncProfileImage(
        url: URL(string: profile.avatar?.uriString() ?? ""),
        displayName: profile.displayName,
        handle: profile.handle.description,
        size: 44,
        did: profile.did.didString(),
        labels: profile.labels
            )
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(profile.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? "@\(profile.handle)")
                        .appFont(AppTextRole.body)
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.dynamicText(appState.themeManager, style: .primary, currentScheme: colorScheme))
                        .lineLimit(1)

                    if let badgeKind = VerificationBadge.kind(for: profile.verification, did: profile.did) {
                        VerificationBadgeView(kind: badgeKind)
                            .appFont(AppTextRole.subheadline)
                    }
                    if AutomationBadge.isSelfDeclared(labels: profile.labels, authorDID: profile.did) {
                        AutomationBadgeView()
                            .layoutPriority(1)
                    }
                }

                HStack(spacing: 6) {
                    Text(verbatim: "@\(profile.handle)")
                        .appFont(AppTextRole.subheadline)
                        .foregroundStyle(Color.dynamicText(appState.themeManager, style: .secondary, currentScheme: colorScheme))
                        .lineLimit(1)

                    if profile.viewer?.followedBy != nil {
                        FollowsBadgeView()
                    }
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.forward")
                .appFont(AppTextRole.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 64)
        .accessibilityElement(children: .combine)
    }
    
    // Feeds typeahead row removed
    
    // MARK: - Navigation Handling
    
    @ViewBuilder
  private func destinationView(
    for destination: NavigationDestination,
    path: Binding<CatbirdNavigationPath>
  ) -> some View {
        NavigationHandler.viewForDestination(
            destination,
            path: path,
            appState: appState
        )
    }
    
    // MARK: - Helper Methods
    
    private func handleTabReselection() {
        guard isTabVisible else { return }

        if !navigationPath.wrappedValue.isEmpty {
            // Reselecting a deeper destination returns to Search first.
            // Keep the query and results available when the root reappears.
            isSearchFieldFocused = false
      navigationPath.wrappedValue = CatbirdNavigationPath()
        } else {
            // Ordinary tab reselection focuses search; no timed double tap is needed.
            isSearchFieldFocused = true
        }
    }

    private func applyPendingSearchRequestIfNeeded() {
        guard isTabVisible else { return }
        guard let request = sceneContext.pendingSearchRequest else { return }
        guard request.id != lastHandledSearchRequestID else { return }

        lastHandledSearchRequestID = request.id
        applySearchRequest(request)
    }

    private func applySearchRequest(_ request: AppState.SearchRequest) {
        isApplyingPendingSearchRequest = true

        if let desiredScope = contentType(for: request.focus),
           viewModel.selectedContentType != desiredScope {
            viewModel.selectedContentType = desiredScope
        }

        searchText = request.query
        viewModel.searchQuery = request.query

        Task { @MainActor in
            await focusSearchField()
            isApplyingPendingSearchRequest = false
        }

        sceneContext.pendingSearchRequest = nil
    }

    @MainActor
    private func focusSearchField() async {
        // Toggle focus to guarantee SwiftUI registers the change
        isSearchFieldFocused = false
        await Task.yield()
        isSearchFieldFocused = true
    }

    private func contentType(for focus: AppState.SearchRequest.Focus) -> ContentType? {
        switch focus {
        case .all:
            return .top
        case .profiles:
            return .people
        case .posts:
            return .top
        case .feeds:
            return .feeds
        }
    }

    private func updateSearchWithText(_ newText: String) {
        if let client = appState.atProtoClient {
            viewModel.updateSearch(query: newText, client: client)
        }
    }
    
    private func initializeOnAppear() {
        isTabVisible = true
        if !viewModel.ensureLocalPreferencesAndStoredSearchesLoaded() {
            viewModel.loadSavedSearches()
        }
        viewModel.subscribeToEvents(displayScale: displayScale)
        
        if let client = appState.atProtoClient {
            viewModel.initialize(client: client, displayScale: displayScale)
        }
    }
    
    private func handleViewDisappear() {
        isTabVisible = false
        cancelPendingRefill()
        // Always unsubscribe when view disappears to prevent memory leaks
        viewModel.unsubscribeFromEvents()
    }
    
    private func commitSearch() {
        logger.debug("commitSearch() called")
        cancelPendingRefill()

        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearchFieldFocused = false
        // The field can hold text the view model no longer has (for example after
        // "Explore Trending Content"), so always commit what the user sees.
        viewModel.searchQuery = trimmed

        if let client = appState.atProtoClient {
            viewModel.commitSearch(client: client)
        }
    }
    
  private func handleProfileSelection(
    _ profile: AppBskyActorDefs.ProfileViewBasic,
    navigationPath: Binding<CatbirdNavigationPath>
  ) {
        isSearchFieldFocused = false
        viewModel.addRecentProfileSearchBasic(profile: profile)
        navigationPath.wrappedValue.append(NavigationDestination.profile(profile.did.didString()))
    }
    
    // Feeds typeahead selection removed
    
    private func handleSuggestionSelection(_ suggestion: String) {
        if let client = appState.atProtoClient {
            viewModel.searchQuery = suggestion
            viewModel.commitSearch(client: client)
        }
    }
    
    private func handleRecentSearchSelection(_ search: String) {
        if let client = appState.atProtoClient {
            searchText = search
            viewModel.searchQuery = search
            viewModel.commitSearch(client: client)
        }
    }
    
    private func handleTopicSelection(_ topic: AppBskyUnspeccedDefs.TrendView) {
        if let uri = appState.seedTrendingFeedPlaceholder(for: topic) {
            sceneContext.navigationManager.navigate(to: .feed(uri), in: 1)
            return
        }
        if let url = URL(string: topic.link, relativeTo: URL(string: "https://bsky.app"))?.absoluteURL {
            _ = sceneContext.urlHandler.handle(url, tabIndex: 1)
            return
        }
        if let client = appState.atProtoClient {
            let term = topic.displayName.isEmpty ? topic.topic : topic.displayName
            searchText = term
            viewModel.searchQuery = term
            viewModel.commitSearch(client: client)
        }
    }

    private func handleClusterTrendSelection(_ trend: ClusterTrendItem) {
        if let uri = appState.seedClusterTrendFeedPlaceholder(for: trend) {
            sceneContext.navigationManager.navigate(to: .feed(uri), in: 1)
            return
        }
        if let client = appState.atProtoClient {
            let term = trend.resolvedDisplayName
            searchText = term
            viewModel.searchQuery = term
            viewModel.commitSearch(client: client)
        }
    }
    
    private func reset() {
        cancelPendingRefill()
        searchText = ""
        viewModel.resetSearch()
        navigationPath.wrappedValue.removeLast(navigationPath.wrappedValue.count)
    }
}

private struct ConditionalSearchSuggestionsModifier<Suggestions: View>: ViewModifier {
    let usesSwiftUISearchOverlay: Bool
    @ViewBuilder let suggestions: () -> Suggestions

    func body(content: Content) -> some View {
        if usesSwiftUISearchOverlay {
            content
        } else {
            content.searchSuggestions {
                suggestions()
            }
        }
    }
}

private struct SearchBarScopePlatformModifier: ViewModifier {
    @Binding var searchText: String
    var isSearchFieldFocused: FocusState<Bool>.Binding
    @Binding var selectedScope: ContentType
    let availableScopes: [ContentType]

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .toolbarTitleDisplayMode(.large)
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Profiles, posts, or feeds"
            )
            .searchFocused(isSearchFieldFocused)
            .searchPresentationToolbarBehavior(.avoidHidingContent)
            .searchScopes($selectedScope) {
                ForEach(availableScopes, id: \.self) { scope in
                    Text(scope.localizedScopeTitle).tag(scope)
                }
            }
        #else
        content
            .searchable(
                text: $searchText,
                prompt: "Profiles, posts, or feeds"
            )
            .searchFocused(isSearchFieldFocused)
            .searchScopes($selectedScope) {
                ForEach(availableScopes, id: \.self) { scope in
                    Text(scope.localizedScopeTitle).tag(scope)
                }
            }
        #endif
    }
}

// MARK: - Preview
#if DEBUG
#Preview {
  AsyncPreviewContent { appState in
    RefinedSearchView(appState: appState)
  }
}
#endif
