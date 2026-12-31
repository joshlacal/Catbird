#if os(iOS)
  import SwiftUI
  import UIKit

  // MARK: - Content Mounting & Observation

  extension SearchViewController {
    func reconcileContent() {
      guard self.isViewLoaded else { return }
      self.bridgeState.communitySearch.discardUnlessCurrent(
        CommunitySearchRequest(search: self.viewModel, appState: self.appState)
      )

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
        let postList = self.makeDirectPostListController()
        self.attachFullScreenChild(postList)
        postList.view.accessibilityIdentifier = "search.postResults"
        self.activePostListController = postList
      }

      self.activeContentMode = .postResults
      if let collectionView = self.activePostListController?.collectionView {
        self.setShellContentScrollView(collectionView, for: .all)
      }
    }

    private func makeDirectPostListController() -> PostListCollectionController {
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
      let searchViewModel = self.viewModel
      let appState = self.appState
      let pathBinding = self.pathBinding
      postList.rowViewBuilder = { entry in
        guard case .post(let box) = entry else { return AnyView(EmptyView()) }
        return AnyView(
          SearchPostResultRowHostView(
            post: box.value,
            viewModel: searchViewModel,
            path: pathBinding,
            appState: appState
          )
        )
      }
      return postList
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

      var headerView: AnyView?
      if SearchPostResultsHeaderView.hasContent(viewModel: self.viewModel, appState: self.appState, locale: .current) {
        headerView = AnyView(
          SearchPostResultsHeaderView(
            viewModel: self.viewModel,
            appState: self.appState,
            communitySearch: self.bridgeState.communitySearch,
            path: self.pathBinding,
            onOpenFilters: { [weak self] in self?.presentFiltersSheet() }
          )
        )
      }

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

      let rootView = self.makeHostedContentRootView()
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
      self.attachFullScreenChild(hosting)
      self.hostedContentController = hosting
    }

    private func makeHostedContentRootView() -> AnyView {
      let root = AnyView(
        SearchHostedContentView(
          viewModel: self.viewModel,
          bridgeState: self.bridgeState,
          path: self.pathBinding,
          onOpenFilters: { [weak self] in
            self?.presentFiltersSheet()
          },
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
      #if DEBUG
        if let service = self.communityFixtureService {
          return AnyView(root.environment(\.communityServiceOverride, service))
        }
      #endif
      return root
    }

    private func removeDirectPostListController() {
      guard let postList = self.activePostListController else { return }
      self.bridgeState.communitySearch.preserveFocus()
      postList.cancelTasks()
      postList.stopThemeObserver()
      postList.willMove(toParent: nil)
      postList.view.removeFromSuperview()
      postList.removeFromParent()
      self.activePostListController = nil
    }

    private func removeHostedContentController() {
      guard let hosted = self.hostedContentController else { return }
      self.bridgeState.communitySearch.preserveFocus()
      hosted.willMove(toParent: nil)
      hosted.view.removeFromSuperview()
      hosted.removeFromParent()
      self.hostedContentController = nil
    }

    func reconcileSuggestionsOverlay() {
      // The suggestions cover the result controller. Keep the search field accessible
      // and update the underlying child even if it was replaced while the field had focus.
      let focused = self.bridgeState.isSearchFieldFocused
      let hidesResults = SearchSuggestionsOverlayGate.hidesPageContent(
        suggestionsFillPage: SearchSuggestionsOverlayGate.suggestionsFillPage,
        isSearchFieldFocused: focused
      )
      self.bridgeState.communitySearch.setSuggestionsCoverResults(hidesResults)
      self.hostedContentController?.view.accessibilityElementsHidden = hidesResults
      self.activePostListController?.view.accessibilityElementsHidden = hidesResults
      guard focused else {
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

      let hosting = CatbirdHostingController(
        appState: self.appState,
        appStateManager: self.appStateManager,
        sceneContext: self.sceneContext,
        shellEnvironment: self.shellEnvironment,
        rootView: self.makeSuggestionsOverlayView()
      )
      self.attachFullScreenChild(hosting)
      self.suggestionsController = hosting
    }

    private func makeSuggestionsOverlayView() -> AnyView {
      AnyView(
        SearchSuggestionsOverlayView(
          viewModel: self.viewModel,
          bridgeState: self.bridgeState,
          appState: self.appState,
          path: self.pathBinding,
          canUseAskCatbird: self.canUseAskCatbird,
          onBrowseCommunities: { [weak self] in
            guard let self, self.trimmedSearchText.isEmpty else { return }
            self.restoreFocusAfterBrowsing = self.bridgeState.isSearchFieldFocused
            self.deactivateSearchController(preservingQuery: self.bridgeState.searchText)
            self.setSearchFieldFocused(false)
            self.pathBinding.wrappedValue.append(NavigationDestination.communities())
          },
          onCommitSearch: { [weak self] in self?.commitSearch(allowATProtoRedirect: false) },
          onOpenATProtoURI: { [weak self] in self?.commitSearch(allowATProtoRedirect: true) },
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
            self?.presentAllSavedSearchesSheet()
          },
          onUpdateSearchText: { [weak self] query in self?.applyOperatorQueryUpdate(query) }
        )
      )
    }

    private func attachFullScreenChild(_ child: UIViewController) {
      self.addChild(child)
      child.view.translatesAutoresizingMaskIntoConstraints = false
      self.view.addSubview(child.view)
      NSLayoutConstraint.activate([
        child.view.topAnchor.constraint(equalTo: self.view.topAnchor),
        child.view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
        child.view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
        child.view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor)
      ])
      child.didMove(toParent: self)
    }

    // MARK: - Observation

    func startObservers() {
      self.viewModelObserver = self.makeViewModelObserver()
      self.shellEnvObserver = UIKitStateObserver(
        observing: self.shellEnvironment,
        tracking: { _ = ($0.catbirdTheme, $0.displayScale) },
        onChange: { [weak self] _ in
          self?.applyThemeBackground()
        }
      )
      self.sceneObserver = self.makeSceneObserver()
      self.bridgeObserver = self.makeBridgeObserver()
    }

    private func makeViewModelObserver() -> UIKitStateObserver<RefinedSearchViewModel> {
      UIKitStateObserver(
        observing: self.viewModel,
        tracking: { viewModel in
          _ = (
            viewModel.searchState,
            viewModel.selectedContentType,
            viewModel.postResults,
            viewModel.profileResults.count,
            viewModel.feedResults.count,
            viewModel.starterPackResults.count,
            viewModel.searchError != nil,
            viewModel.loadMoreError != nil,
            viewModel.isSearchInFlight,
            viewModel.isLoadingMoreResults,
            viewModel.filterState,
            viewModel.postCursor,
            viewModel.searchQuery,
            viewModel.isCommittedSearch,
            viewModel.savedSearches.count,
            viewModel.detectedQueryLanguages
          )
        },
        onChange: { [weak self] _ in
          self?.reconcileContent()
        }
      )
    }

    private func makeSceneObserver() -> UIKitStateObserver<SceneNavigationContext> {
      UIKitStateObserver(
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
    }

    private func makeBridgeObserver() -> UIKitStateObserver<SearchUIKitBridgeState> {
      UIKitStateObserver(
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

    func stopObservers() {
      self.viewModelObserver?.stopObserving()
      self.shellEnvObserver?.stopObserving()
      self.sceneObserver?.stopObserving()
      self.bridgeObserver?.stopObserving()
      self.viewModelObserver = nil
      self.shellEnvObserver = nil
      self.sceneObserver = nil
      self.bridgeObserver = nil
    }
  }
#endif
