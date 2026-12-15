#if os(iOS)
  import Foundation
  import Observation
  import OSLog
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - SearchUIKitBridgeState

  @MainActor
  @Observable
  final class SearchUIKitBridgeState {
    var searchText: String = ""
    var isSearchFieldFocused = false
    var isShowingAllTrendingTopics = false
    var isShowingAllSavedSearches = false
    var isShowingSuggestedProfiles = false
    var isShowingAddFeedSheet = false
  }

  // MARK: - SearchViewController

  /// Direct UIKit Search controller mounted inside `UISearchTab`'s `CatbirdNavigationController`.
  ///
  /// Owns `UISearchController` with all 5 `ContentType` scope buttons, embeds
  /// `PostListCollectionController` directly for Top/Latest post results, and renders
  /// discovery/typeahead/non-post lists and suggestions cleanly without SwiftUI `.searchable`
  /// deactivation races (ctl #13).
  @MainActor
  final class SearchViewController: UIViewController,
    UISearchResultsUpdating,
    UISearchBarDelegate,
    CatbirdShellChildController
  {
    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    private let pathBinding: Binding<CatbirdNavigationPath>

    let viewModel: RefinedSearchViewModel
    let searchController: UISearchController
    private(set) var activePostListController: PostListCollectionController?
    private var hostedContentController: CatbirdHostingController<AnyView>?
    private var suggestionsController: CatbirdHostingController<AnyView>?
    private var activeContentMode: ContentMode?
    private var settingsAvatarBarItem: UIBarButtonItem?

    private let bridgeState = SearchUIKitBridgeState()
    private let searchLogger = Logger(subsystem: "blue.catbird", category: "SearchViewController")

    private var viewModelObserver: UIKitStateObserver<RefinedSearchViewModel>?
    private var shellEnvObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    private var sceneObserver: UIKitStateObserver<SceneNavigationContext>?
    private var bridgeObserver: UIKitStateObserver<SearchUIKitBridgeState>?

    private var isTabVisible = false
    private var isApplyingPendingSearchRequest = false
    private var isApplyingHistoryRefill = false
    private var isUpdatingSearchBarProgrammatically = false
    private var lastHandledSearchRequestID: UUID?
    private var lastReselectionCount: Int
    private var refillState = SearchHistoryRefillState()
    private var refillTask: Task<Void, Never>?

    private enum ContentMode: Equatable {
      case postResults
      case hosted(SearchState, ContentType)
    }

    init(
      appState: AppState,
      appStateManager: AppStateManager,
      sceneContext: SceneNavigationContext,
      shellEnvironment: CatbirdShellEnvironment,
      pathBinding: Binding<CatbirdNavigationPath>
    ) {
      self.appState = appState
      self.appStateManager = appStateManager
      self.sceneContext = sceneContext
      self.shellEnvironment = shellEnvironment
      self.pathBinding = pathBinding
      self.viewModel = RefinedSearchViewModel(appState: appState)
      self.searchController = UISearchController(searchResultsController: nil)
      self.lastReselectionCount = sceneContext.navigationManager.reselectionCount(for: 1)

      super.init(nibName: nil, bundle: nil)

      self.configureSearchController()
      self.configureShellNavigationItem(self.navigationItem)
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    isolated deinit {
      self.refillTask?.cancel()
      self.stopObservers()
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      self.applyThemeBackground()
      self.definesPresentationContext = true
      self.configureShellNavigationItem(self.shellNavigationItem)
      self.reconcileContent()
      self.startObservers()
    }

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      self.isTabVisible = true
      self.configureShellNavigationItem(self.shellNavigationItem)
      self.initializeSearchDataIfNeeded()
      self.applyPendingSearchRequestIfNeeded()
    }

    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      self.isTabVisible = false
      self.cancelPendingRefill()
      self.viewModel.unsubscribeFromEvents()
    }

    // MARK: - CatbirdShellChildController

    func configureShellNavigationItem(_ navigationItem: UINavigationItem) {
      navigationItem.title = String(localized: "Search", comment: "Navigation bar title for Search tab.")
      navigationItem.largeTitleDisplayMode = .always
      navigationItem.searchController = self.searchController
      navigationItem.hidesSearchBarWhenScrolling = false
      self.updateToolbarItems(on: navigationItem)
    }

    func handleTabReselection() {
      if !self.pathBinding.wrappedValue.isEmpty {
        self.setSearchFieldFocused(false)
        self.pathBinding.wrappedValue = CatbirdNavigationPath()
      } else {
        self.activateSearchField()
      }
    }

    func reconcileContentForTesting() {
      self.loadViewIfNeeded()
      self.reconcileContent()
    }

    // MARK: - Search Controller Configuration

    private func configureSearchController() {
      self.searchController.searchResultsUpdater = self
      self.searchController.obscuresBackgroundDuringPresentation = false
      self.searchController.hidesNavigationBarDuringPresentation = false
      self.searchController.automaticallyShowsScopeBar = true
      self.searchController.scopeBarActivation = .automatic

      let searchBar = self.searchController.searchBar
      searchBar.delegate = self
      searchBar.placeholder = String(
        localized: "Profiles, posts, or feeds",
        comment: "Placeholder text in the search field."
      )
      searchBar.scopeButtonTitles = ContentType.allCases.map(\.scopeTitle)
      searchBar.selectedScopeButtonIndex =
        ContentType.allCases.firstIndex(of: self.viewModel.selectedContentType) ?? 0
    }

    private func updateToolbarItems(on navigationItem: UINavigationItem) {
      #if !targetEnvironment(macCatalyst)
        var items: [UIBarButtonItem] = []

        if self.canSaveCurrentSearch {
          let isSaved = self.isCurrentSearchSaved
          let saveItem = UIBarButtonItem(
            image: UIImage(systemName: isSaved ? "bookmark.fill" : "bookmark"),
            primaryAction: UIAction { [weak self] _ in
              self?.presentSaveSearchSheet()
            }
          )
          saveItem.accessibilityIdentifier = "searchToolbarSaveButton"
          saveItem.accessibilityLabel =
            isSaved
            ? String(localized: "Saved Search", comment: "Toolbar button label when current search is saved")
            : String(localized: "Save Search", comment: "Toolbar button label to save current search")
          items.append(saveItem)
        }

        if self.canAccessFilters {
          let filterCount = self.viewModel.filterState.activeFilterCount
          let filterItem = UIBarButtonItem(
            image: UIImage(
              systemName: filterCount > 0
                ? "line.3.horizontal.decrease.circle.fill"
                : "line.3.horizontal.decrease.circle"
            ),
            primaryAction: UIAction { [weak self] _ in
              self?.presentFiltersSheet()
            }
          )
          filterItem.accessibilityIdentifier = "searchToolbarFiltersButton"
          filterItem.accessibilityLabel =
            filterCount > 0
            ? String(
              localized: "Filters, \(filterCount) active",
              comment: "Toolbar button accessibility label showing active search filter count"
            )
            : String(localized: "Filters", comment: "Toolbar button accessibility label for search filters")
          items.append(filterItem)
        }

        let menuItem = UIBarButtonItem(
          image: UIImage(systemName: "ellipsis"),
          menu: self.makeSearchOptionsMenu()
        )
        menuItem.accessibilityLabel = String(
          localized: "Search options",
          comment: "Accessibility label for search options menu."
        )
        items.append(menuItem)

        let avatarItem = self.makeSettingsAvatarBarItem()
        items.append(avatarItem)

        navigationItem.rightBarButtonItems = items.reversed()
      #endif
    }

    private func makeSettingsAvatarBarItem() -> UIBarButtonItem {
      if let existing = self.settingsAvatarBarItem {
        return existing
      }
      let host = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        usesTransparentBackground: true,
        rootView: SettingsAvatarToolbarButton { [weak self] in
          self?.sceneContext.presentSettings(.home)
        }
      )
      host.safeAreaRegions = []
      host.sizingOptions = .intrinsicContentSize
      host.view.backgroundColor = .clear
      let item = UIBarButtonItem(customView: host.view)
      self.settingsAvatarBarItem = item
      return item
    }

    private func makeSearchOptionsMenu() -> UIMenu {
      var children: [UIMenuElement] = []

      if self.canUseAskCatbird {
        children.append(
          UIAction(
            title: String(localized: "Ask Catbird", comment: "Search menu action to open Ask Catbird."),
            image: UIImage(systemName: "sparkles")
          ) { [weak self] _ in
            self?.presentAskCatbirdFromSearch()
          }
        )
      }

      if self.canAccessFilters {
        let count = self.viewModel.filterState.activeFilterCount
        let title =
          count > 0
          ? String(
            localized: "Filters (\(count))",
            comment: "Search menu item to open post filters showing active filter count"
          )
          : String(localized: "Filters", comment: "Search menu item to open post filters")
        let iconName = count > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
        children.append(
          UIAction(title: title, image: UIImage(systemName: iconName)) { [weak self] _ in
            self?.presentFiltersSheet()
          }
        )
      }

      if self.viewModel.isCommittedSearch && !self.viewModel.searchQuery.isEmpty {
        children.append(
          UIAction(
            title: String(localized: "Save Search", comment: "Search menu action to save search."),
            image: UIImage(systemName: "bookmark")
          ) { [weak self] _ in
            self?.presentSaveSearchSheet()
          }
        )
      }

      children.append(
        UIAction(
          title: String(localized: "Reset Search", comment: "Search menu action to reset search."),
          image: UIImage(systemName: "arrow.counterclockwise")
        ) { [weak self] _ in
          self?.reset()
        }
      )

      return UIMenu(children: children)
    }

    // MARK: - UISearchResultsUpdating

    func updateSearchResults(for searchController: UISearchController) {
      let newText = searchController.searchBar.text ?? ""
      if self.isUpdatingSearchBarProgrammatically {
        return
      }
      if self.isApplyingHistoryRefill, newText.isEmpty {
        return
      }
      if self.refillState.cancelIfTextDiverged(newText, isFocused: self.bridgeState.isSearchFieldFocused) {
        self.cancelPendingRefill()
      }
      self.applySearchTextChange(newText)
    }

    // MARK: - UISearchBarDelegate

    func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
      self.setSearchFieldFocused(true)
    }

    func searchBarTextDidEndEditing(_ searchBar: UISearchBar) {
      if self.isApplyingHistoryRefill {
        return
      }
      self.setSearchFieldFocused(false)
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
      self.commitSearch()
    }

    func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
      self.cancelPendingRefill()
      self.setSearchFieldFocused(false)
      self.applySearchTextChange("")
    }

    func searchBar(_ searchBar: UISearchBar, selectedScopeButtonIndexDidChange selectedScope: Int) {
      guard ContentType.allCases.indices.contains(selectedScope) else { return }
      let newScope = ContentType.allCases[selectedScope]
      self.handleScopeSelection(newScope)
    }

    // MARK: - History Refill (ctl #13)

    /// Fills the search bar from a history row's arrow button without dropping focus or
    /// letting UISearchController deactivation clear the field.
    func fillRecentSearch(_ entry: RecentSearchEntry) {
      let query = entry.query
      self.refillTask?.cancel()
      self.isApplyingHistoryRefill = true
      let token = self.refillState.begin(
        query: query,
        isCurrentlyFocused: self.bridgeState.isSearchFieldFocused
      )

      self.setSearchBarText(query)
      self.applySearchTextChange(query)
      self.setSearchFieldFocused(true)
      self.searchController.isActive = true
      self.searchController.searchBar.becomeFirstResponder()
      self.moveCaretToEndIfFocused()

      self.refillTask = Task { @MainActor [weak self] in
        defer {
          self?.isApplyingHistoryRefill = false
          self?.refillState.complete(token: token)
        }
        try? await Task.sleep(for: .milliseconds(50))
        guard !Task.isCancelled, let self else { return }
        if self.searchController.searchBar.text != query {
          self.setSearchBarText(query)
          self.applySearchTextChange(query)
        }
        if !self.searchController.searchBar.isFirstResponder {
          self.searchController.isActive = true
          self.searchController.searchBar.becomeFirstResponder()
        }
        self.moveCaretToEndIfFocused()
      }
    }

    private func cancelPendingRefill() {
      self.refillTask?.cancel()
      self.refillTask = nil
      self.isApplyingHistoryRefill = false
      self.refillState.cancel()
    }

    private func setSearchBarText(_ text: String) {
      self.isUpdatingSearchBarProgrammatically = true
      self.searchController.searchBar.text = text
      self.isUpdatingSearchBarProgrammatically = false
    }

    private func moveCaretToEndIfFocused() {
      let searchTextField = self.searchController.searchBar.searchTextField
      guard searchTextField.isFirstResponder else { return }
      let end = searchTextField.endOfDocument
      searchTextField.selectedTextRange = searchTextField.textRange(from: end, to: end)
    }

    // MARK: - Search State & Content Switching

    private func applySearchTextChange(_ newText: String) {
      if self.bridgeState.searchText != newText {
        self.bridgeState.searchText = newText
      }
      if let client = self.appState.atProtoClient {
        self.viewModel.updateSearch(query: newText, client: client)
      }
      self.updateToolbarItems(on: self.shellNavigationItem)
    }

    private func handleScopeSelection(_ newScope: ContentType) {
      self.searchLogger.debug("Search scope changed to \(newScope.title)")
      if self.isApplyingPendingSearchRequest {
        self.viewModel.selectedContentType = newScope
        return
      }
      guard let client = self.appState.atProtoClient else {
        self.viewModel.selectedContentType = newScope
        return
      }

      let trimmed = self.trimmedSearchText
      let currentQuery = self.viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)

      if self.viewModel.isCommittedSearch && !currentQuery.isEmpty && (trimmed.isEmpty || trimmed == currentQuery) {
        self.setSearchFieldFocused(false)
        self.viewModel.setScope(newScope, client: client)
      } else if !trimmed.isEmpty {
        self.setSearchFieldFocused(false)
        self.viewModel.selectedContentType = newScope
        self.viewModel.searchQuery = trimmed
        self.viewModel.commitSearch(client: client)
      } else {
        self.viewModel.setScope(newScope, client: client)
      }
      self.reconcileContent()
    }

    private func commitSearch() {
      self.cancelPendingRefill()
      let trimmed = self.trimmedSearchText
      guard !trimmed.isEmpty else { return }
      self.setSearchFieldFocused(false)
      self.searchController.searchBar.resignFirstResponder()
      self.viewModel.searchQuery = trimmed
      if let client = self.appState.atProtoClient {
        self.viewModel.commitSearch(client: client)
      }
      self.reconcileContent()
    }

    private func reset() {
      self.cancelPendingRefill()
      self.setSearchBarText("")
      self.bridgeState.searchText = ""
      self.setSearchFieldFocused(false)
      self.viewModel.resetSearch()
      if !self.pathBinding.wrappedValue.isEmpty {
        self.pathBinding.wrappedValue = CatbirdNavigationPath()
      }
      self.reconcileContent()
    }

    private func reconcileContent() {
      guard self.isViewLoaded else { return }

      let targetIndex = ContentType.allCases.firstIndex(of: self.viewModel.selectedContentType) ?? 0
      if self.searchController.searchBar.selectedScopeButtonIndex != targetIndex {
        self.searchController.searchBar.selectedScopeButtonIndex = targetIndex
      }

      let usesDirectPostList =
        self.viewModel.searchState == .results
        && self.viewModel.searchError == nil
        && (self.viewModel.selectedContentType == .top || self.viewModel.selectedContentType == .latest)
        && !self.viewModel.postResults.isEmpty

      if usesDirectPostList {
        self.mountDirectPostListIfNeeded()
        self.syncPostResultsToCollectionController()
      } else {
        self.mountHostedContent(for: self.viewModel.searchState, scope: self.viewModel.selectedContentType)
      }

      self.reconcileSuggestionsOverlay()
      self.updateToolbarItems(on: self.shellNavigationItem)
    }

    private func mountDirectPostListIfNeeded() {
      self.removeHostedContentController()
      if self.activePostListController == nil {
        let postList = PostListCollectionController()
        postList.appState = self.appState
        postList.sceneContext = self.sceneContext
        postList.appStateManager = self.appStateManager
        postList.shellEnvironment = self.shellEnvironment
        postList.isScrollsToTop = true
        postList.onLoadMore = { [weak self] in
          guard let self, let client = self.appState.atProtoClient else { return }
          await self.viewModel.loadMoreResults(client: client)
        }
        postList.onRefresh = { [weak self] in
          guard let self, let client = self.appState.atProtoClient else { return }
          await self.viewModel.refreshSearch(client: client, displayScale: self.shellEnvironment.displayScale)
        }
        let vm = self.viewModel
        let appState = self.appState
        let pathBinding = self.pathBinding
        postList.rowViewBuilder = { entry in
          guard case .post(let box) = entry else { return AnyView(EmptyView()) }
          return AnyView(
            SearchPostResultRowHostView(
              post: box.value,
              viewModel: vm,
              path: pathBinding,
              appState: appState
            )
          )
        }
        self.addChild(postList)
        postList.view.translatesAutoresizingMaskIntoConstraints = false
        self.view.addSubview(postList.view)
        NSLayoutConstraint.activate([
          postList.view.topAnchor.constraint(equalTo: self.view.topAnchor),
          postList.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
          postList.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
          postList.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor)
        ])
        postList.didMove(toParent: self)
        postList.view.accessibilityIdentifier = "search.postResults"
        self.activePostListController = postList
      }

      self.activeContentMode = .postResults
      if let collectionView = self.activePostListController?.collectionView {
        self.setShellContentScrollView(collectionView, for: .all)
      }
    }

    private func syncPostResultsToCollectionController() {
      guard let postList = self.activePostListController else { return }
      let entries = self.viewModel.postResults.map { PostListEntry.post(EquatableBox($0)) }
      let hasMore = self.viewModel.postCursor != nil
      let isLoadingMore = self.viewModel.isLoadingMoreResults
      let footerState: PostListFooterState
      if self.viewModel.loadMoreError != nil {
        footerState = .failed
      } else if hasMore && isLoadingMore {
        footerState = .loading
      } else {
        footerState = .hidden
      }

      let headerView = AnyView(
        SearchPostResultsHeaderView(
          viewModel: self.viewModel,
          appState: self.appState,
          onOpenFilters: { [weak self] in self?.presentFiltersSheet() }
        )
      )

      postList.apply(
        entries: entries,
        headerView: headerView,
        hasMore: hasMore,
        isLoadingMore: isLoadingMore,
        footerState: footerState
      )
    }

    private func mountHostedContent(for state: SearchState, scope: ContentType) {
      self.removeDirectPostListController()
      self.setShellContentScrollView(nil, for: .all)

      let targetMode = ContentMode.hosted(state, scope)
      if self.activeContentMode == targetMode, self.hostedContentController != nil {
        return
      }
      self.activeContentMode = targetMode

      let rootView = AnyView(
        SearchHostedContentView(
          viewModel: self.viewModel,
          bridgeState: self.bridgeState,
          path: self.pathBinding,
          onQueryLoaded: { [weak self] query in
            self?.setSearchBarText(query)
            self?.bridgeState.searchText = query
          },
          onSelectTopic: { [weak self] topic in
            self?.handleTopicSelection(topic)
          },
          onSelectScope: { [weak self] scope in
            self?.handleScopeSelection(scope)
          },
          onReset: { [weak self] in
            self?.reset()
          }
        )
      )

      if let existing = self.hostedContentController {
        existing.rootView = CatbirdLeafRootView(
          appState: self.appState,
          appStateManager: self.appStateManager,
          sceneContext: self.sceneContext,
          shellEnvironment: self.shellEnvironment,
          content: rootView
        )
        return
      }

      let hosting = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: rootView
      )
      self.addChild(hosting)
      hosting.view.translatesAutoresizingMaskIntoConstraints = false
      self.view.addSubview(hosting.view)
      NSLayoutConstraint.activate([
        hosting.view.topAnchor.constraint(equalTo: self.view.topAnchor),
        hosting.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
        hosting.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
        hosting.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor)
      ])
      hosting.didMove(toParent: self)
      self.hostedContentController = hosting
    }

    private func removeDirectPostListController() {
      guard let postList = self.activePostListController else { return }
      postList.cancelTasks()
      postList.stopThemeObserver()
      postList.willMove(toParent: nil)
      postList.view.removeFromSuperview()
      postList.removeFromParent()
      self.activePostListController = nil
    }

    private func removeHostedContentController() {
      guard let hosted = self.hostedContentController else { return }
      hosted.willMove(toParent: nil)
      hosted.view.removeFromSuperview()
      hosted.removeFromParent()
      self.hostedContentController = nil
    }

    private func reconcileSuggestionsOverlay() {
      guard self.bridgeState.isSearchFieldFocused else {
        if let overlay = self.suggestionsController {
          overlay.willMove(toParent: nil)
          overlay.view.removeFromSuperview()
          overlay.removeFromParent()
          self.suggestionsController = nil
        }
        return
      }

      if let existing = self.suggestionsController {
        self.view.bringSubviewToFront(existing.view)
        return
      }

      let overlayView = AnyView(
        SearchSuggestionsOverlayView(
          viewModel: self.viewModel,
          bridgeState: self.bridgeState,
          appState: self.appState,
          path: self.pathBinding,
          canUseAskCatbird: self.canUseAskCatbird,
          onCommitSearch: { [weak self] in self?.commitSearch() },
          onAskCatbird: { [weak self] query in
            self?.setSearchFieldFocused(false)
            self?.presentAskCatbirdFromSearch(prompt: query, searchQuery: query, autoSend: false)
          },
          onApplyRecentSearch: { [weak self] entry in self?.applyRecentSearch(entry) },
          onFillRecentSearch: { [weak self] entry in self?.fillRecentSearch(entry) },
          onSelectProfile: { [weak self] profile in self?.handleProfileSelection(profile) },
          onSelectRecentProfile: { [weak self] recentProfile in
            self?.handleRecentProfileSelection(recentProfile)
          },
          onSelectSavedSearch: { [weak self] saved in self?.applySavedSearch(saved) },
          onSeeAllSavedSearches: { [weak self] in
            self?.setSearchFieldFocused(false)
            self?.bridgeState.isShowingAllSavedSearches = true
            self?.presentAllSavedSearchesSheet()
          }
        )
      )

      let hosting = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: overlayView
      )
      self.addChild(hosting)
      hosting.view.translatesAutoresizingMaskIntoConstraints = false
      self.view.addSubview(hosting.view)
      NSLayoutConstraint.activate([
        hosting.view.topAnchor.constraint(equalTo: self.view.topAnchor),
        hosting.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
        hosting.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
        hosting.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor)
      ])
      hosting.didMove(toParent: self)
      self.suggestionsController = hosting
    }

    // MARK: - Observation

    private func startObservers() {
      self.viewModelObserver = UIKitStateObserver(
        observing: self.viewModel,
        tracking: { vm in
          _ = (
            vm.searchState,
            vm.selectedContentType,
            vm.postResults,
            vm.profileResults.count,
            vm.feedResults.count,
            vm.starterPackResults.count,
            vm.searchError != nil,
            vm.loadMoreError != nil,
            vm.isSearchInFlight,
            vm.isLoadingMoreResults,
            vm.filterState,
            vm.postCursor,
            vm.searchQuery,
            vm.isCommittedSearch,
            vm.savedSearches.count,
            vm.detectedQueryLanguages
          )
        },
        onChange: { [weak self] _ in
          self?.reconcileContent()
        }
      )

      self.shellEnvObserver = UIKitStateObserver(
        observing: self.shellEnvironment,
        tracking: { _ = ($0.catbirdTheme, $0.displayScale) },
        onChange: { [weak self] _ in
          self?.applyThemeBackground()
        }
      )

      self.sceneObserver = UIKitStateObserver(
        observing: self.sceneContext,
        tracking: { ctx in
          _ = ctx.pendingSearchRequest?.id
          _ = ctx.navigationManager.reselectionCount(for: 1)
        },
        onChange: { [weak self] ctx in
          guard let self else { return }
          let count = ctx.navigationManager.reselectionCount(for: 1)
          if count != self.lastReselectionCount {
            self.lastReselectionCount = count
            self.handleTabReselection()
          }
          self.applyPendingSearchRequestIfNeeded()
        }
      )

      self.bridgeObserver = UIKitStateObserver(
        observing: self.bridgeState,
        tracking: { state in
          _ = (
            state.isSearchFieldFocused,
            state.isShowingAllTrendingTopics,
            state.isShowingAllSavedSearches,
            state.isShowingSuggestedProfiles,
            state.isShowingAddFeedSheet
          )
        },
        onChange: { [weak self] state in
          guard let self else { return }
          self.reconcileSuggestionsOverlay()
          if state.isShowingAllTrendingTopics {
            state.isShowingAllTrendingTopics = false
            self.presentAllTrendingTopicsSheet()
          }
          if state.isShowingAllSavedSearches {
            state.isShowingAllSavedSearches = false
            self.presentAllSavedSearchesSheet()
          }
          if state.isShowingSuggestedProfiles {
            state.isShowingSuggestedProfiles = false
            self.presentSuggestedProfilesSheet()
          }
          if state.isShowingAddFeedSheet {
            state.isShowingAddFeedSheet = false
            self.presentAddFeedSheet()
          }
        }
      )
    }

    private func stopObservers() {
      self.viewModelObserver?.stopObserving()
      self.shellEnvObserver?.stopObserving()
      self.sceneObserver?.stopObserving()
      self.bridgeObserver?.stopObserving()
      self.viewModelObserver = nil
      self.shellEnvObserver = nil
      self.sceneObserver = nil
      self.bridgeObserver = nil
    }

    // MARK: - Helpers & Actions

    private var trimmedSearchText: String {
      self.bridgeState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var activeSearchQuery: String {
      let text = self.trimmedSearchText
      if !text.isEmpty { return text }
      return self.viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canUseAskCatbird: Bool {
      CopilotAvailability.isAvailable
        && !self.appState.userDID.isEmpty
        && self.appState.ageAccess.allows(.generalContent)
    }

    private var canAccessFilters: Bool {
      !self.activeSearchQuery.isEmpty
        || self.viewModel.searchState == .results
        || self.viewModel.filterState.activeFilterCount > 0
    }

    private var canSaveCurrentSearch: Bool {
      self.viewModel.searchState == .results
        && self.viewModel.isCommittedSearch
        && !self.viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isCurrentSearchSaved: Bool {
      let query = self.viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !query.isEmpty else { return false }
      return self.viewModel.savedSearches.contains { saved in
        saved.query.caseInsensitiveCompare(query) == .orderedSame
          && saved.filters == self.viewModel.filterState
          && saved.resolvedContentType == self.viewModel.selectedContentType
      }
    }

    private func initializeSearchDataIfNeeded() {
      if !self.viewModel.ensureLocalPreferencesAndStoredSearchesLoaded() {
        self.viewModel.loadSavedSearches()
      }
      self.viewModel.subscribeToEvents(displayScale: self.shellEnvironment.displayScale)
      if let client = self.appState.atProtoClient {
        self.viewModel.initialize(client: client, displayScale: self.shellEnvironment.displayScale)
      }
    }

    private func setSearchFieldFocused(_ focused: Bool) {
      if self.bridgeState.isSearchFieldFocused != focused {
        self.bridgeState.isSearchFieldFocused = focused
      }
      self.refillState.recordFocusChange(focused)
      self.reconcileSuggestionsOverlay()
    }

    private func activateSearchField() {
      self.setSearchFieldFocused(true)
      self.searchController.isActive = true
      self.searchController.searchBar.becomeFirstResponder()
    }

    private func applyPendingSearchRequestIfNeeded() {
      guard self.isTabVisible,
        let request = self.sceneContext.pendingSearchRequest,
        request.id != self.lastHandledSearchRequestID
      else { return }
      self.lastHandledSearchRequestID = request.id
      self.applySearchRequest(request)
    }

    private func applySearchRequest(_ request: AppState.SearchRequest) {
      self.isApplyingPendingSearchRequest = true
      let desiredScope: ContentType = {
        switch request.focus {
        case .all, .posts: return .top
        case .profiles: return .people
        case .feeds: return .feeds
        }
      }()
      if self.viewModel.selectedContentType != desiredScope {
        self.viewModel.selectedContentType = desiredScope
      }
      self.setSearchBarText(request.query)
      self.bridgeState.searchText = request.query
      self.viewModel.searchQuery = request.query
      self.sceneContext.pendingSearchRequest = nil
      Task { @MainActor [weak self] in
        self?.activateSearchField()
        self?.isApplyingPendingSearchRequest = false
      }
    }

    private func applyRecentSearch(_ entry: RecentSearchEntry) {
      self.cancelPendingRefill()
      guard let client = self.appState.atProtoClient else { return }
      self.setSearchFieldFocused(false)
      self.searchController.searchBar.resignFirstResponder()
      self.viewModel.applyRecentSearchEntry(
        entry,
        client: client,
        onQueryLoaded: { [weak self] query in
          self?.setSearchBarText(query)
          self?.bridgeState.searchText = query
        }
      )
    }

    private func applySavedSearch(_ savedSearch: SavedSearch) {
      guard let client = self.appState.atProtoClient else { return }
      self.setSearchFieldFocused(false)
      self.searchController.searchBar.resignFirstResponder()
      self.viewModel.loadAndApplySavedSearch(
        savedSearch,
        client: client,
        onQueryLoaded: { [weak self] query in
          self?.setSearchBarText(query)
          self?.bridgeState.searchText = query
        }
      )
    }

    private func handleProfileSelection(_ profile: AppBskyActorDefs.ProfileViewBasic) {
      self.setSearchFieldFocused(false)
      self.searchController.searchBar.resignFirstResponder()
      self.viewModel.addRecentProfileSearchBasic(profile: profile)
      self.pathBinding.wrappedValue.append(NavigationDestination.profile(profile.did.didString()))
    }

    private func handleRecentProfileSelection(_ profile: RecentProfileSearch) {
      self.setSearchFieldFocused(false)
      self.searchController.searchBar.resignFirstResponder()
      self.pathBinding.wrappedValue.append(NavigationDestination.profile(profile.did.didString()))
    }

    private func handleTopicSelection(_ topic: AppBskyUnspeccedDefs.TrendView) {
      if let uri = self.appState.seedTrendingFeedPlaceholder(for: topic) {
        self.sceneContext.navigationManager.navigate(to: .feed(uri), in: 1)
        return
      }
      if let url = URL(string: topic.link, relativeTo: URL(string: "https://bsky.app"))?.absoluteURL {
        _ = self.sceneContext.urlHandler.handle(url, tabIndex: 1)
        return
      }
      if let client = self.appState.atProtoClient {
        let term = topic.displayName.isEmpty ? topic.topic : topic.displayName
        self.setSearchBarText(term)
        self.bridgeState.searchText = term
        self.viewModel.searchQuery = term
        self.viewModel.commitSearch(client: client)
      }
    }

    private func presentAskCatbirdFromSearch(
      prompt: String? = nil,
      searchQuery overrideQuery: String? = nil,
      autoSend: Bool = false
    ) {
      guard self.canUseAskCatbird else { return }
      let launch = AskCatbirdSearchHandoff.makeLaunch(
        query: overrideQuery ?? self.activeSearchQuery,
        prefillPrompt: prompt,
        autoSend: autoSend
      )
      self.sceneContext.presentCopilot(
        context: launch.context,
        initialPrompt: launch.initialPrompt,
        autoSend: launch.autoSend,
        onDedicatedAction: { [weak self] proposal in
          if case .preparePostDraft(let text) = proposal {
            self?.sceneContext.presentPostComposer(initialText: text)
          }
        }
      )
    }

    private func presentSaveSearchSheet() {
      self.presentHostedSheet(
        SaveSearchSheet(
          query: self.viewModel.searchQuery,
          filters: self.viewModel.filterState,
          contentType: self.viewModel.selectedContentType,
          onSave: { [weak self] name in
            guard let self else { return }
            let saved = SavedSearch(
              name: name,
              query: self.viewModel.searchQuery,
              filters: self.viewModel.filterState,
              contentType: self.viewModel.selectedContentType
            )
            self.viewModel.saveSearch(saved)
          }
        )
      )
    }

    private func presentFiltersSheet() {
      self.presentHostedSheet(
        SearchFiltersSheet(
          initialState: self.viewModel.filterState,
          onApply: { [weak self] state in
            guard let self, let client = self.appState.atProtoClient else { return }
            self.viewModel.applyFilterState(state, client: client)
          }
        )
      )
    }

    private func presentAllTrendingTopicsSheet() {
      self.presentHostedSheet(
        AllTrendingTopicsView(
          topics: self.viewModel.trendingTopics,
          onSelect: { [weak self] topic in
            self?.presentedViewController?.dismiss(animated: !CatbirdUIMotion.isReduceMotionEnabled) {
              self?.handleTopicSelection(topic)
            }
          }
        )
      )
    }

    private func presentAllSavedSearchesSheet() {
      self.presentHostedSheet(
        AllSavedSearchesView(
          savedSearches: self.viewModel.savedSearches,
          onSelect: { [weak self] savedSearch in
            self?.presentedViewController?.dismiss(animated: !CatbirdUIMotion.isReduceMotionEnabled) {
              self?.applySavedSearch(savedSearch)
            }
          },
          onDelete: { [weak self] savedSearch in
            self?.viewModel.deleteSavedSearch(savedSearch.id)
          }
        )
      )
    }

    private func presentSuggestedProfilesSheet() {
      self.presentHostedSheet(
        SuggestedProfilesSheet(
          profiles: self.viewModel.suggestedProfiles,
          isLoading: self.viewModel.isSuggestedProfilesLoading,
          onSelect: { [weak self] profile in
            self?.presentedViewController?.dismiss(animated: !CatbirdUIMotion.isReduceMotionEnabled) {
              self?.pathBinding.wrappedValue.append(NavigationDestination.profile(profile.did.didString()))
            }
          },
          onRefresh: { [weak self] in
            guard let self, let client = self.appState.atProtoClient else { return }
            Task { @MainActor in
              await self.viewModel.refreshSuggestedProfiles(client: client)
            }
          }
        )
      )
    }

    private func presentAddFeedSheet() {
      self.presentHostedSheet(AddFeedSheet())
    }

    private func presentHostedSheet<Content: View>(_ rootView: Content) {
      let hosting = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: rootView
      )
      if let sheet = hosting.sheetPresentationController {
        sheet.detents = [.large()]
        sheet.prefersGrabberVisible = true
      }
      self.present(hosting, animated: !CatbirdUIMotion.isReduceMotionEnabled)
    }

    private func applyThemeBackground() {
      self.view.backgroundColor = UIColor(self.shellEnvironment.catbirdTheme.surface(.canvas))
    }
  }

  // MARK: - SwiftUI Support Views

  private struct SearchPostResultRowHostView: View {
    let post: AppBskyFeedDefs.PostView
    let viewModel: RefinedSearchViewModel
    @Binding var path: CatbirdNavigationPath
    let appState: AppState

    var body: some View {
      let parentDID = RefinedSearchViewModel.replyParentDID(for: post)
      let isToYou = parentDID != nil && parentDID == appState.userDID
      let replyParentAuthor = isToYou ? nil : viewModel.replyParentAuthor(for: post)

      Button {
        path.append(NavigationDestination.post(post.uri))
      } label: {
        VStack(spacing: 0) {
          PostView(
            post: post,
            grandparentAuthor: replyParentAuthor,
            isParentPost: false,
            isSelectable: false,
            path: $path,
            appState: appState,
            isToYou: isToYou
          )
          .mainContentFrame()
          .padding(.horizontal, Space.xs)
          .padding(.top, Space.md)

          CatbirdHairline(extent: .fullWidth)
            .platformIgnoresSafeArea(.container, edges: .horizontal)
        }
      }
      .buttonStyle(.plain)
    }
  }

  private struct SearchPostResultsHeaderView: View {
    let viewModel: RefinedSearchViewModel
    let appState: AppState
    let onOpenFilters: @MainActor () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        if viewModel.filterState.activeFilterCount > 0 {
          SearchFilterBar(
            filterState: viewModel.filterState,
            locale: locale,
            onFiltersTap: onOpenFilters,
            onResetFilters: {
              if let client = appState.atProtoClient {
                viewModel.applyFilterState(
                  SearchFilterState(sort: viewModel.filterState.sort),
                  client: client
                )
              }
            }
          )
        }

        let readerLanguages = Set(
          (appState.appSettings.contentLanguages + [locale.language.languageCode?.identifier ?? ""])
            .map(Self.baseLanguageCode)
            .filter { !$0.isEmpty }
        )
        let unselected = DetectedQueryLanguagesAdmonition.unselectedLanguages(
          from: viewModel.detectedQueryLanguages,
          selectedLanguage: viewModel.filterState.language
        )
        .filter { !readerLanguages.contains(Self.baseLanguageCode($0)) }
        if !unselected.isEmpty {
          DetectedQueryLanguagesAdmonition(
            detectedLanguages: unselected,
            onSelectLanguage: { langCode in
              if let client = appState.atProtoClient {
                viewModel.selectDetectedLanguage(langCode, client: client)
              }
            }
          )
          .padding(.horizontal, Space.xs)
          .padding(.vertical, Space.sm)
        }

        Text(
          viewModel.selectedContentType == .top
            ? LocalizedStringResource("Top Posts", comment: "Section header for top post search results")
            : LocalizedStringResource("Latest Posts", comment: "Section header for latest post search results")
        )
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
        .padding(.horizontal, Space.xs)
        .padding(.vertical, Space.sm)
      }
    }

    private static func baseLanguageCode(_ code: String) -> String {
      let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      return normalized.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? normalized
    }
  }

  private struct SearchHostedContentView: View {
    let viewModel: RefinedSearchViewModel
    @Bindable var bridgeState: SearchUIKitBridgeState
    @Binding var path: CatbirdNavigationPath
    let onQueryLoaded: @MainActor (String) -> Void
    let onSelectTopic: @MainActor (AppBskyUnspeccedDefs.TrendView) -> Void
    let onSelectScope: @MainActor (ContentType) -> Void
    let onReset: @MainActor () -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var theme
    @Environment(\.locale) private var locale

    private var shouldShowPostFiltersScopeNote: Bool {
      viewModel.searchState == .results
        && viewModel.filterState.activeFilterCount > 0
        && viewModel.selectedContentType != .top
        && viewModel.selectedContentType != .latest
    }

    var body: some View {
      VStack(spacing: 0) {
        if shouldShowPostFiltersScopeNote {
          HStack(spacing: Space.sm) {
            Image(systemName: "line.3.horizontal.decrease.circle")
              .foregroundStyle(theme.text(.secondary))
              .accessibilityHidden(true)
            Text("Post filters apply to Top and Latest results.")
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.secondary))
              .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.xs)
            Button("View Posts") {
              onSelectScope(.top)
            }
            .buttonStyle(.catbird(.quiet, size: .sm))
          }
          .padding(.horizontal, Space.screenMargin)
          .padding(.vertical, Space.xs)
          .background(theme.surface(.card))
          .overlay(alignment: .bottom) {
            CatbirdHairline()
          }
        }

        Group {
          switch viewModel.searchState {
          case .idle:
            DiscoveryView(
              viewModel: viewModel,
              path: $path,
              showAllTrendingTopics: $bridgeState.isShowingAllTrendingTopics,
              showAllSavedSearches: $bridgeState.isShowingAllSavedSearches,
              showSuggestedProfiles: $bridgeState.isShowingSuggestedProfiles,
              showAddFeedSheet: $bridgeState.isShowingAddFeedSheet,
              onQueryLoaded: onQueryLoaded,
              onSelectTopic: onSelectTopic
            )
          case .searching:
            TypeaheadView(
              viewModel: viewModel,
              path: $path,
              searchText: $bridgeState.searchText
            )
          case .loading:
            SearchLoadingSkeletonView()
          case .results:
            @Bindable var bindableVM = viewModel
            ResultsView(
              viewModel: viewModel,
              path: $path,
              selectedContentType: $bindableVM.selectedContentType,
              onReset: onReset
            )
          }
        }
      }
      .background(theme.surface(.canvas))
    }
  }

  private struct SearchSuggestionsOverlayView: View {
    let viewModel: RefinedSearchViewModel
    let bridgeState: SearchUIKitBridgeState
    let appState: AppState
    @Binding var path: CatbirdNavigationPath
    let canUseAskCatbird: Bool
    let onCommitSearch: @MainActor () -> Void
    let onAskCatbird: @MainActor (String) -> Void
    let onApplyRecentSearch: @MainActor (RecentSearchEntry) -> Void
    let onFillRecentSearch: @MainActor (RecentSearchEntry) -> Void
    let onSelectProfile: @MainActor (AppBskyActorDefs.ProfileViewBasic) -> Void
    let onSelectRecentProfile: @MainActor (RecentProfileSearch) -> Void
    let onSelectSavedSearch: @MainActor (SavedSearch) -> Void
    let onSeeAllSavedSearches: @MainActor () -> Void

    @Environment(\.catbirdTheme) private var theme

    private var trimmedText: String {
      bridgeState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasSearchHistory: Bool {
      !viewModel.recentProfileSearches.isEmpty
        || (!viewModel.recentSearchEntries.isEmpty && appState.atProtoClient != nil)
    }

    var body: some View {
      List {
        if !trimmedText.isEmpty {
          typeaheadContent(trimmed: trimmedText)
        } else if hasSearchHistory || !viewModel.savedSearches.isEmpty {
          if !viewModel.recentProfileSearches.isEmpty {
            RecentProfilesSection(
              profiles: viewModel.recentProfileSearches,
              onSelect: onSelectRecentProfile,
              onClear: { viewModel.clearRecentProfileSearches() }
            )
            .modifier(SearchSuggestionRowModifier())
          }

          if !viewModel.recentSearchEntries.isEmpty, appState.atProtoClient != nil {
            RecentSearchesSection(
              entries: viewModel.recentSearchEntries,
              onSelect: onApplyRecentSearch,
              onFill: onFillRecentSearch,
              onDelete: { viewModel.deleteRecentSearch($0) },
              onClear: { viewModel.clearRecentSearches() }
            )
          }

          if !viewModel.savedSearches.isEmpty, appState.atProtoClient != nil {
            savedSearchesSection
          }
        } else {
          SearchHistoryEmptyHint()
            .modifier(SearchSuggestionRowModifier())
        }
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .background(theme.surface(.canvas))
      .scrollDismissesKeyboard(.interactively)
      .accessibilityIdentifier("search.suggestionsOverlay")
    }

    @ViewBuilder
    private func typeaheadContent(trimmed: String) -> some View {
      let matchingRecent =
        appState.atProtoClient != nil ? viewModel.matchingRecentSearches(for: trimmed, limit: 3) : []
      let profiles = viewModel.typeaheadProfiles

      VStack(spacing: 0) {
        Button(action: onCommitSearch) {
          SearchSuggestionRow(systemImage: "magnifyingglass", tint: theme.accentChrome) {
            Text(
              "Search for “\(trimmed)”",
              comment: "Search suggestion row to submit the typed query"
            )
            .appFont(AppTextRole.body.weight(.medium))
            .foregroundStyle(theme.accentText)
          }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("search.suggestion.submit")

        if canUseAskCatbird {
          CatbirdHairline(extent: .leadingInset(Space.screenMargin))
          Button {
            onAskCatbird(trimmed)
          } label: {
            SearchSuggestionRow(systemImage: "sparkles", tint: theme.accentChrome) {
              Text(
                "Ask Catbird “\(trimmed)”",
                comment: "Search suggestion row to ask Catbird about the typed query"
              )
              .appFont(AppTextRole.body.weight(.medium))
              .foregroundStyle(theme.accentText)
            }
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("search.suggestion.askCatbird")
        }

        if !matchingRecent.isEmpty || !profiles.isEmpty {
          CatbirdHairline(extent: .leadingInset(Space.screenMargin))
        }
      }
      .modifier(SearchSuggestionRowModifier())

      ForEach(matchingRecent) { entry in
        VStack(spacing: 0) {
          Button {
            onApplyRecentSearch(entry)
          } label: {
            SearchSuggestionRow(systemImage: "clock.arrow.circlepath", tint: theme.text(.secondary)) {
              Text(entry.query)
                .foregroundStyle(theme.text(.primary))
            }
          }
          .buttonStyle(.plain)
          .accessibilityHint("Recent search")

          CatbirdHairline(extent: .leadingInset(Space.x5l))
        }
        .modifier(SearchSuggestionRowModifier())
      }

      if !profiles.isEmpty {
        let lastProfileDID = profiles.last?.did
        VStack(alignment: .leading, spacing: 0) {
          Text("Profiles")
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.secondary))
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, Space.screenMargin)
            .padding(.top, Space.md)
            .padding(.bottom, Space.xs)

          ForEach(profiles, id: \.did) { profile in
            VStack(spacing: 0) {
              Button {
                onSelectProfile(profile)
              } label: {
                profileRow(profile)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)

              if profile.did != lastProfileDID {
                CatbirdHairline(extent: .leadingInset(Space.x6l))
              }
            }
          }
        }
        .modifier(SearchSuggestionRowModifier())
      }
    }

    private var savedSearchesSection: some View {
      Section {
        ForEach(viewModel.savedSearches.prefix(5)) { savedSearch in
          Button {
            onSelectSavedSearch(savedSearch)
          } label: {
            HStack(spacing: Space.md) {
              Image(systemName: "bookmark.fill")
                .appFont(AppTextRole.body)
                .foregroundStyle(theme.accentChrome)
                .frame(width: Space.xxl)
                .accessibilityHidden(true)

              VStack(alignment: .leading, spacing: Space.hairline) {
                Text(savedSearch.name)
                  .appFont(AppTextRole.body)
                  .foregroundStyle(theme.text(.primary))
                  .lineLimit(1)
                Text(savedSearch.query)
                  .appFont(AppTextRole.caption)
                  .foregroundStyle(theme.text(.secondary))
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
            .foregroundStyle(theme.text(.secondary))
          Spacer()
          if viewModel.savedSearches.count > 5 {
            Button("See All", action: onSeeAllSavedSearches)
              .appFont(AppTextRole.footnote.weight(.semibold))
              .foregroundStyle(theme.accentText)
          }
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.top, Space.sm)
      }
    }

    private func profileRow(_ profile: AppBskyActorDefs.ProfileViewBasic) -> some View {
      HStack(spacing: Space.md) {
        AsyncProfileImage(
          url: URL(string: profile.avatar?.uriString() ?? ""),
          size: ControlHeight.minHitTarget,
          did: profile.did.didString(),
          labels: profile.labels
        )
        VStack(alignment: .leading, spacing: Space.hairline) {
          HStack(spacing: Space.xs) {
            Text(profile.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? "@\(profile.handle)")
              .appFont(AppTextRole.body.weight(.semibold))
              .foregroundStyle(theme.text(.primary))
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

          HStack(spacing: Space.xs) {
            Text(verbatim: "@\(profile.handle)")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(1)

            if profile.viewer?.followedBy != nil {
              FollowsBadgeView()
            }
          }
        }
        Spacer(minLength: Space.sm)
        Image(systemName: "chevron.forward")
          .appFont(AppTextRole.caption.weight(.semibold))
          .foregroundStyle(theme.text(.tertiary))
          .accessibilityHidden(true)
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
      .frame(minHeight: AvatarSize.xl)
      .accessibilityElement(children: .combine)
    }
  }
#endif
