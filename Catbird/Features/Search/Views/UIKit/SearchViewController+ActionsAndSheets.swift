#if os(iOS)
  import Foundation
  import Petrel
  import SwiftUI
  import UIKit

  // MARK: - Search Actions, History Refill & Sheets

  extension SearchViewController {
    // MARK: - History Refill (ctl #13)

    /// Fills the search bar from a history row's arrow button without dropping focus or
    /// letting UISearchController deactivation clear the field.
    func fillRecentSearch(_ entry: RecentSearchEntry) {
      let query = entry.query
      self.refillTask?.cancel()
      let token = self.refillState.begin(query: query, isCurrentlyFocused: self.bridgeState.isSearchFieldFocused)

      self.setSearchBarText(query)
      self.applySearchTextChange(query)
      self.setSearchFieldFocused(true)
      self.searchController.isActive = true
      self.searchController.searchBar.becomeFirstResponder()
      self.moveCaretToEndIfFocused()

      self.refillTask = Task { @MainActor [weak self] in
        defer {
          if let self, self.refillState.isPending(token: token) {
            self.refillState.complete(token: token)
            self.refillTask = nil
          }
        }
        try? await Task.sleep(for: .milliseconds(50))
        guard !Task.isCancelled, let self else { return }
        let searchBar = self.searchController.searchBar
        let focused = searchBar.searchTextField.isFirstResponder
        guard
          self.refillState.shouldRestoreFocus(
            token: token, currentText: searchBar.text ?? "", isCurrentlyFocused: focused
          )
        else { return }
        if searchBar.text != query {
          self.setSearchBarText(query)
          self.applySearchTextChange(query)
        }
        if !focused {
          self.searchController.isActive = true
          searchBar.becomeFirstResponder()
        }
        self.moveCaretToEndIfFocused()
      }
    }

    func cancelPendingRefill() {
      self.refillTask?.cancel()
      self.refillTask = nil
      self.refillState.cancel()
    }

    func setSearchBarText(_ text: String) {
      self.isUpdatingSearchBarProgrammatically = true
      self.searchController.searchBar.text = text
      self.isUpdatingSearchBarProgrammatically = false
    }

    func deactivateSearchController(preservingQuery query: String? = nil) {
      let queryToPreserve = query ?? self.searchController.searchBar.text ?? ""
      self.isUpdatingSearchBarProgrammatically = true
      defer { self.isUpdatingSearchBarProgrammatically = false }
      if self.searchController.isActive {
        self.searchController.isActive = false
      }
      self.searchController.searchBar.resignFirstResponder()
      if self.searchController.searchBar.text != queryToPreserve {
        self.searchController.searchBar.text = queryToPreserve
      }
    }

    private func moveCaretToEndIfFocused() {
      let searchTextField = self.searchController.searchBar.searchTextField
      guard searchTextField.isFirstResponder else { return }
      let end = searchTextField.endOfDocument
      searchTextField.selectedTextRange = searchTextField.textRange(from: end, to: end)
    }

    // MARK: - Search Execution

    func applySearchTextChange(_ newText: String) {
      if self.bridgeState.searchText != newText {
        self.bridgeState.searchText = newText
      }
      if let client = self.appState.atProtoClient {
        self.viewModel.updateSearch(query: newText, client: client)
      }
      self.updateToolbarItems(on: self.shellNavigationItem)
    }

    func handleScopeSelection(_ newScope: ContentType) {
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
        self.searchController.searchBar.resignFirstResponder()
        self.viewModel.setScope(newScope, client: client)
      } else if !trimmed.isEmpty {
        self.setSearchFieldFocused(false)
        self.searchController.searchBar.resignFirstResponder()
        self.viewModel.selectedContentType = newScope
        self.viewModel.searchQuery = trimmed
        self.viewModel.commitSearch(client: client)
      } else {
        self.viewModel.setScope(newScope, client: client)
      }
      self.reconcileContent()
    }

    func commitSearch(allowATProtoRedirect: Bool = true) {
      self.cancelPendingRefill()
      let trimmed = self.trimmedSearchText
      guard !trimmed.isEmpty else { return }
      self.setSearchFieldFocused(false)
      self.searchController.searchBar.resignFirstResponder()
      if allowATProtoRedirect, self.tryOpenATProtoInput(trimmed) { return }
      self.viewModel.searchQuery = trimmed
      if let client = self.appState.atProtoClient { self.viewModel.commitSearch(client: client) }
      self.reconcileContent()
    }

    func reset() {
      self.cancelPendingRefill()
      self.deactivateSearchController(preservingQuery: "")
      self.bridgeState.searchText = ""
      self.setSearchFieldFocused(false)
      self.viewModel.resetSearch()
      if !self.pathBinding.wrappedValue.isEmpty {
        self.pathBinding.wrappedValue = CatbirdNavigationPath()
      }
      self.reconcileContent()
    }

    // MARK: - Initialization & Selection Handlers

    func initializeSearchDataIfNeeded() {
      if !self.viewModel.ensureLocalPreferencesAndStoredSearchesLoaded() {
        self.viewModel.loadSavedSearches()
      }
      self.viewModel.subscribeToEvents(displayScale: self.shellEnvironment.displayScale)
      if let client = self.appState.atProtoClient {
        self.viewModel.initialize(client: client, displayScale: self.shellEnvironment.displayScale)
      }
    }

    func setSearchFieldFocused(_ focused: Bool) {
      if self.bridgeState.isSearchFieldFocused != focused {
        self.bridgeState.isSearchFieldFocused = focused
      }
      self.refillState.recordFocusChange(focused)
      self.reconcileSuggestionsOverlay()
    }

    func activateSearchField() {
      self.setSearchFieldFocused(true)
      self.searchController.isActive = true
      self.searchController.searchBar.becomeFirstResponder()
    }

    func applyPendingSearchRequestIfNeeded() {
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

    func applyRecentSearch(_ entry: RecentSearchEntry) {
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

    func applySavedSearch(_ savedSearch: SavedSearch) {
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

    func handleProfileSelection(_ profile: AppBskyActorDefs.ProfileViewBasic) {
      self.setSearchFieldFocused(false)
      self.searchController.searchBar.resignFirstResponder()
      self.viewModel.addRecentProfileSearchBasic(profile: profile)
      self.pathBinding.wrappedValue.append(NavigationDestination.profile(profile.did.didString()))
    }

    func handleRecentProfileSelection(_ profile: RecentProfileSearch) {
      self.setSearchFieldFocused(false)
      self.searchController.searchBar.resignFirstResponder()
      self.pathBinding.wrappedValue.append(NavigationDestination.profile(profile.did.didString()))
    }

    func handleTopicSelection(_ topic: AppBskyUnspeccedDefs.TrendView) {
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

    // MARK: - Sheet Presentations

    func presentAskCatbirdFromSearch(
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

    func presentSaveSearchSheet() {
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

    func presentFiltersSheet() {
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

    func makeAllTrendingTopicsView() -> AllTrendingTopicsView {
      let viewerRevision = self.appStateManager.settingsAccountContextRevision
      return AllTrendingTopicsView(
        liveModel: self.viewModel,
        onSelect: { [weak self] topic in
          self?.dismissActiveSheet {
            self?.handleTopicSelection(topic)
          }
        },
        onSelectClusterTrend: { [weak self] trend in
          guard let self, self.appStateManager.settingsAccountContextRevision == viewerRevision,
            !self.sceneContext.isInvalidated, !self.appState.isAccountSwitchSuspended
          else { return }
          self.dismissActiveSheet { [weak self] in
            guard let self, self.appStateManager.settingsAccountContextRevision == viewerRevision,
              case .authenticated(let active) = self.appStateManager.lifecycle, active === self.appState,
              self.viewModel.selectedTrendSource == .communities
            else { return }
            CommunityTrendNavigation.open(
              trend, displayed: self.viewModel.clusterTrends, appState: self.appState, scene: self.sceneContext)
          }
        },
        onSelectSource: { [weak self] source in
          guard let self, !self.appState.isAccountSwitchSuspended else { return }
          self.viewModel.selectedTrendSource = source
        }
      )
    }

    func presentAllTrendingTopicsSheet() {
      self.presentHostedSheet(self.makeAllTrendingTopicsView())
    }

    func presentAllSavedSearchesSheet() {
      self.presentHostedSheet(
        AllSavedSearchesView(
          savedSearches: self.viewModel.savedSearches,
          onSelect: { [weak self] savedSearch in
            self?.dismissActiveSheet {
              self?.applySavedSearch(savedSearch)
            }
          },
          onDelete: { [weak self] savedSearch in
            self?.viewModel.deleteSavedSearch(savedSearch.id)
          }
        )
      )
    }

    func presentSuggestedProfilesSheet() {
      self.presentHostedSheet(
        SuggestedProfilesSheet(
          profiles: self.viewModel.suggestedProfiles,
          category: self.viewModel.selectedSuggestedCategory,
          onSelect: { [weak self] profile in
            self?.dismissActiveSheet {
              self?.pathBinding.wrappedValue.append(NavigationDestination.profile(profile.did.didString()))
            }
          }
        )
      )
    }

    func presentAddFeedSheet() {
      self.presentHostedSheet(AddFeedSheet())
    }
  }
#endif
