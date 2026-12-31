import Petrel
import SwiftUI

/// View displaying segmented search results (G01).
struct ResultsView: View {
  var viewModel: RefinedSearchViewModel
  @Binding var path: CatbirdNavigationPath
  @Binding var selectedContentType: ContentType
  @State private var communitySearch: CommunitySearchSession
  private let showCommunities: Bool
  /// Clears the search field and returns to Discovery.
  let onReset: () -> Void
  @Environment(AppState.self) private var appState
  @Environment(\.communityServiceOverride) private var catalog
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.displayScale) private var displayScale
  @Environment(\.locale) private var locale

  init(
    viewModel: RefinedSearchViewModel,
    path: Binding<CatbirdNavigationPath>,
    selectedContentType: Binding<ContentType>,
    communitySearch: CommunitySearchSession? = nil,
    showCommunities: Bool = true,
    onReset: @escaping () -> Void
  ) {
    self.viewModel = viewModel
    self._path = path
    self._selectedContentType = selectedContentType
    self._communitySearch = State(initialValue: communitySearch ?? CommunitySearchSession())
    self.showCommunities = showCommunities
    self.onReset = onReset
  }

  public var body: some View {
    Group {
      if isPostScope && !viewModel.postResults.isEmpty && viewModel.searchError == nil {
        postResultsView
      } else {
        List {
          communityResults
          if let error = viewModel.searchError {
            Section {
              SearchErrorView(error: error, retryAction: { Task { await retrySearch() } })
                .modifier(SearchSuggestionRowModifier())
            }
          } else {
            switch selectedContentType {
            case .top, .latest:
              if viewModel.isSearchInFlight {
                loadingResultsSection
              } else {
                emptyResultsSection(for: selectedContentType)
              }
            case .people:
              profileResultsSection
            case .feeds:
              feedResultsSection
            case .starterPacks:
              starterPackResultsSection
            }
          }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
      }
    }
    .task(id: appState.userDID) {
      guard catalog == nil || catalog is LiveCatbirdIntelligenceService else { return }
      await appState.feedLibraryActions.refresh()
    }
    .onChange(of: CommunitySearchRequest(search: viewModel, appState: appState)) { _, request in
      communitySearch.discardUnlessCurrent(request)
    }
    .refreshable {
      if let client = appState.atProtoClient {
        await viewModel.refreshSearch(client: client, displayScale: displayScale)
      }
    }
  }

  private var isPostScope: Bool {
    selectedContentType == .top || selectedContentType == .latest
  }

  private var postResultsView: some View {
    PostListCollectionView(
      posts: viewModel.postResults,
      headerView: postResultsHeader,
      hasMore: viewModel.postCursor != nil,
      isLoadingMore: viewModel.isLoadingMoreResults,
      footerState: viewModel.loadMoreError != nil
        ? .failed : (viewModel.postCursor != nil && viewModel.isLoadingMoreResults ? .loading : .hidden),
      onLoadMore: {
        if let client = appState.atProtoClient {
          await viewModel.loadMoreResults(client: client)
        }
      },
      onRefresh: {
        if let client = appState.atProtoClient {
          await viewModel.refreshSearch(client: client, displayScale: displayScale)
        }
      },
      appState: appState,
      accessibilityIdentifier: "search.postResults",
      rowView: { post in
        SearchPostResultRowHostView(post: post, viewModel: viewModel, path: $path, appState: appState)
      }
    )
  }

  private var loadingResultsSection: some View {
    Section {
      LoadingRowsView(count: 5)
        .redacted(reason: .placeholder)
        .mainContentFrame()
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
        .accessibilityLabel("Loading results")
    }
  }

  private var shouldShowCommunities: Bool {
    showCommunities && CommunitySearchRequest(search: viewModel, appState: appState) != nil
  }

  @ViewBuilder
  private var communityResults: some View {
    if shouldShowCommunities {
      CommunitySearchMatches(search: viewModel, session: communitySearch, path: $path)
        .modifier(SearchSuggestionRowModifier())
    }
  }

  private var postResultsHeader: AnyView? {
    let languages = viewModel.languagesToOffer(
      contentLanguages: appState.appSettings.contentLanguages, locale: locale)
    guard !languages.isEmpty || shouldShowCommunities else { return nil }
    return AnyView(
      SearchPostSummary(
        viewModel: viewModel, appState: appState,
        communitySearch: showCommunities ? communitySearch : nil, path: $path
      )
    )
  }

  /// A result with a separator that starts where its text does.
  private func resultRow(isLast: Bool, @ViewBuilder content: () -> some View) -> some View {
    VStack(spacing: 0) {
      content()
      if !isLast {
        CatbirdHairline(extent: .leadingInset(Space.screenMargin + AvatarSize.lg + Space.md))
      }
    }
    .mainContentFrame()
    .listRowInsets(EdgeInsets())
    .listRowSeparator(.hidden)
    .listRowBackground(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
  }
}

// MARK: - People, feed and pack results

extension ResultsView {
  private var profileResultsSection: some View {
    Group {
      if viewModel.isSearchInFlight && viewModel.profileResults.isEmpty {
        loadingResultsSection
      } else if viewModel.profileResults.isEmpty {
        emptyResultsSection(for: .people)
      } else {
        profileSection
        loadMoreSectionIfNeeded(cursor: viewModel.profileCursor)
      }
    }
  }

  private var profileSection: some View {
    let profiles = viewModel.profileResults
    let lastDID = profiles.last?.did
    let prefetchDID = profiles.count >= 3 ? profiles[profiles.count - 3].did : lastDID
    return Section {
      ForEach(profiles, id: \.did) { profile in
        resultRow(isLast: profile.did == lastDID) {
          ProfileRowView(profile: profile, path: $path)
        }
        .onAppear {
          if profile.did == lastDID || profile.did == prefetchDID {
            triggerLoadMoreIfNeeded()
          }
        }
      }
    }
  }

  // MARK: - Feed Results Section

  private var feedResultsSection: some View {
    Group {
      if viewModel.isSearchInFlight && viewModel.feedResults.isEmpty {
        loadingResultsSection
      } else if viewModel.feedResults.isEmpty {
        emptyResultsSection(for: .feeds)
      } else {
        feedSection
        loadMoreSectionIfNeeded(cursor: viewModel.feedCursor)
      }
    }
  }

  private var feedSection: some View {
    let feeds = viewModel.feedResults
    let lastFeedURI = feeds.last?.uri
    return Section {
      ForEach(feeds, id: \.uri) { feed in
        resultRow(isLast: feed.uri == lastFeedURI) {
          FeedDiscoveryHeaderView(feed: feed) {
            appState.feedGeneratorInfoCache.store(feed)
            path.append(NavigationDestination.feed(feed.uri))
          }
          .padding(.horizontal, Space.screenMargin)
          .padding(.vertical, Space.md)
        }
        .onAppear {
          if feed.uri == lastFeedURI {
            triggerLoadMoreIfNeeded()
          }
        }
      }
    }
  }

  // MARK: - Starter Pack Results Section (G01)

  private var starterPackResultsSection: some View {
    Group {
      if viewModel.isSearchInFlight && viewModel.starterPackResults.isEmpty {
        loadingResultsSection
      } else if viewModel.starterPackResults.isEmpty {
        emptyResultsSection(for: .starterPacks)
      } else {
        starterPackSection
        loadMoreSectionIfNeeded(cursor: viewModel.starterPackCursor)
      }
    }
  }

  private var starterPackSection: some View {
    let packs = viewModel.starterPackResults
    let lastPackURI = packs.last?.uri
    let prefetchPackURI = packs.count >= 3 ? packs[packs.count - 3].uri : lastPackURI
    return Section {
      ForEach(packs, id: \.uri) { pack in
        resultRow(isLast: pack.uri == lastPackURI) {
          Button {
            path.append(NavigationDestination.starterPack(pack.uri))
          } label: {
            StarterPackRowView(pack: pack)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
        .onAppear {
          if pack.uri == lastPackURI || pack.uri == prefetchPackURI {
            triggerLoadMoreIfNeeded()
          }
        }
      }
    }
  }
}

extension ResultsView {
  // MARK: - Pagination Indicator

  @ViewBuilder
  private func loadMoreSectionIfNeeded(cursor: String?) -> some View {
    if viewModel.loadMoreError != nil {
      Section {
        VStack(spacing: Space.sm) {
          Text("Failed to load more results")
            .appFont(AppTextRole.subheadline.weight(.medium))
            .foregroundStyle(theme.text(.secondary))
          Button {
            triggerLoadMoreIfNeeded()
          } label: {
            HStack(spacing: Space.xs) {
              Image(systemName: "arrow.counterclockwise")
              Text("Retry")
            }
          }
          .buttonStyle(.catbird(.tonal, size: .sm))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.lg)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
      }
    } else if cursor != nil && !viewModel.isLoadingMoreResults {
      Section {
        VStack(spacing: Space.sm) {
          ProgressView()
          Text("Loading more results…")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.lg)
        .onAppear { triggerLoadMoreIfNeeded() }
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
      }
    } else if viewModel.isLoadingMoreResults {
      Section {
        VStack(spacing: Space.sm) {
          ProgressView()
          Text("Loading…")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.lg)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
      }
    }
  }

  private func triggerLoadMoreIfNeeded() {
    guard !viewModel.isLoadingMoreResults, let client = appState.atProtoClient else { return }
    Task { await viewModel.loadMoreResults(client: client) }
  }

  // MARK: - Empty State

  private func emptyResultsSection(for type: ContentType) -> some View {
    Section {
      CatbirdEmptyState(emptyResultsTitle(for: type), message: emptyResultsMessage, mood: .curious) {
        if hasActiveFilters {
          Button("Clear Filters") { clearFilters() }
            .buttonStyle(.catbird(.primary, size: .md))
        } else {
          Button("Explore Trending Content") { onReset() }
            .buttonStyle(.catbird(.primary, size: .md))
        }
      }
      .listRowInsets(EdgeInsets())
      .listRowSeparator(.hidden)
      .listRowBackground(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
    }
  }

  private var emptyResultsMessage: LocalizedStringResource {
    hasActiveFilters
      ? LocalizedStringResource(
        "Try removing some filters.",
        comment: "Empty search results subtitle when active filters may be excluding posts")
      : LocalizedStringResource(
        "Try a different search term or check your spelling.",
        comment: "Empty search results subtitle suggesting a different query")
  }

  private func emptyResultsTitle(for type: ContentType) -> LocalizedStringResource {
    switch type {
    case .top, .latest:
      return LocalizedStringResource("No Posts Found", comment: "Empty search results heading when no posts match")
    case .people:
      return LocalizedStringResource("No People Found", comment: "Empty search results heading when no profiles match")
    case .feeds:
      return LocalizedStringResource("No Feeds Found", comment: "Empty search results heading when no custom feeds match")
    case .starterPacks:
      return LocalizedStringResource("No Starter Packs Found", comment: "Empty search results heading when no starter packs match")
    }
  }

  /// Filters only apply to post results, so they only explain an empty Top or Latest list.
  private var hasActiveFilters: Bool {
    isPostScope && viewModel.filterState.activeFilterCount > 0
  }

  private func clearFilters() {
    guard let client = appState.atProtoClient else { return }
    viewModel.applyFilterState(SearchFilterState(sort: viewModel.filterState.sort), client: client)
  }

  // MARK: - Helper Methods

  private func retrySearch() async {
    guard let client = appState.atProtoClient else { return }
    viewModel.searchError = nil
    viewModel.loadMoreError = nil
    await viewModel.refreshSearch(client: client, displayScale: displayScale)
  }
}
