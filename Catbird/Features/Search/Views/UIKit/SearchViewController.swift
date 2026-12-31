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
    let communitySearch = CommunitySearchSession()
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
    CatbirdShellChildController,
    UIAdaptivePresentationControllerDelegate
  {
    let appState: AppState
    let appStateManager: AppStateManager
    let sceneContext: SceneNavigationContext
    let shellEnvironment: CatbirdShellEnvironment
    let pathBinding: Binding<CatbirdNavigationPath>

    let viewModel: RefinedSearchViewModel
    #if DEBUG
      var communityFixtureService: (any CatbirdIntelligenceServicing)?
    #endif
    let searchController: UISearchController
    var activePostListController: PostListCollectionController?
    var hostedContentController: CatbirdHostingController<AnyView>?
    var suggestionsController: CatbirdHostingController<AnyView>?
    var activeContentMode: ContentMode?
    var settingsAvatarToolbarHost: CatbirdHostingController<SettingsAvatarToolbarButton>?
    var settingsAvatarBarItem: UIBarButtonItem?
    var activeSheetController: UIViewController?

    let bridgeState = SearchUIKitBridgeState()
    let searchLogger = Logger(subsystem: "blue.catbird", category: "SearchViewController")

    var viewModelObserver: UIKitStateObserver<RefinedSearchViewModel>?
    var shellEnvObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    var sceneObserver: UIKitStateObserver<SceneNavigationContext>?
    var bridgeObserver: UIKitStateObserver<SearchUIKitBridgeState>?

    var isTabVisible = false
    var restoreFocusAfterBrowsing = false
    var isApplyingPendingSearchRequest = false
    var isApplyingHistoryRefill: Bool { self.refillState.activeToken != nil }
    var isUpdatingSearchBarProgrammatically = false
    var lastHandledSearchRequestID: UUID?
    var lastReselectionCount: Int
    var refillState = SearchHistoryRefillState()
    var refillTask: Task<Void, Never>?

    enum ContentMode: Equatable {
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
      #if DEBUG
        // The isolated fixture has already searched. Don't initialize Discovery,
        // subscribe to account events, or load stored searches on this host.
        if self.communityFixtureService != nil { return }
      #endif
      self.initializeSearchDataIfNeeded()
      self.applyPendingSearchRequestIfNeeded()
    }

    override func viewDidDisappear(_ animated: Bool) {
      super.viewDidDisappear(animated)
      self.isTabVisible = false
      self.cancelPendingRefill()
      self.viewModel.unsubscribeFromEvents()
    }

    override func viewDidAppear(_ animated: Bool) {
      super.viewDidAppear(animated)
      guard self.restoreFocusAfterBrowsing else { return }
      self.restoreFocusAfterBrowsing = false
      if self.pathBinding.wrappedValue.isEmpty, self.trimmedSearchText.isEmpty {
        self.activateSearchField()
      }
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

    // MARK: - UISearchResultsUpdating

    func updateSearchResults(for searchController: UISearchController) {
      let newText = searchController.searchBar.text ?? ""
      if self.isUpdatingSearchBarProgrammatically {
        return
      }
      if self.isApplyingHistoryRefill {
        // UIKit can clear the field during deactivation. A focused clear belongs to the user.
        let focused = searchController.searchBar.searchTextField.isFirstResponder
        if newText.isEmpty, !focused { return }
        if self.refillState.cancelIfTextDiverged(newText, isFocused: focused) {
          self.cancelPendingRefill()
        }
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

    func applyThemeBackground() {
      self.view.backgroundColor = UIColor(self.shellEnvironment.catbirdTheme.surface(.canvas))
    }
  }
#endif
