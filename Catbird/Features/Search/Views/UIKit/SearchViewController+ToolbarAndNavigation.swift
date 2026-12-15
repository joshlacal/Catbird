#if os(iOS)
  import SwiftUI
  import UIKit

  // MARK: - Search Controller Configuration & Toolbar

  extension SearchViewController {
    var trimmedSearchText: String {
      self.bridgeState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var activeSearchQuery: String {
      let text = self.trimmedSearchText
      if !text.isEmpty { return text }
      return self.viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var canUseAskCatbird: Bool {
      CopilotAvailability.isAvailable
        && !self.appState.userDID.isEmpty
        && self.appState.ageAccess.allows(.generalContent)
    }

    var canAccessFilters: Bool {
      !self.activeSearchQuery.isEmpty
        || self.viewModel.searchState == .results
        || self.viewModel.filterState.activeFilterCount > 0
    }

    var canSaveCurrentSearch: Bool {
      self.viewModel.searchState == .results
        && self.viewModel.isCommittedSearch
        && !self.viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isCurrentSearchSaved: Bool {
      let query = self.viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !query.isEmpty else { return false }
      return self.viewModel.savedSearches.contains { saved in
        saved.query.caseInsensitiveCompare(query) == .orderedSame
          && saved.filters == self.viewModel.filterState
          && saved.resolvedContentType == self.viewModel.selectedContentType
      }
    }

    func configureSearchController() {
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

    func updateToolbarItems(on navigationItem: UINavigationItem) {
      #if !targetEnvironment(macCatalyst)
        var items: [UIBarButtonItem] = []

        if self.canSaveCurrentSearch {
          items.append(self.makeSaveSearchBarItem())
        }
        if self.canAccessFilters {
          items.append(self.makeFiltersBarItem())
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
        items.append(self.makeSettingsAvatarBarItem())

        navigationItem.rightBarButtonItems = items.reversed()
      #endif
    }

    #if !targetEnvironment(macCatalyst)
      private func makeSaveSearchBarItem() -> UIBarButtonItem {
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
        return saveItem
      }

      private func makeFiltersBarItem() -> UIBarButtonItem {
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
        return filterItem
      }
    #endif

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
  }
#endif
