//
//  ResultsView.swift
//  Catbird
//
//  Created on 3/9/25.
//  Updated for WS-A G01 Segmentation (Top, Latest, People, Feeds, Starter Packs).
//

import NukeUI
import Petrel
import SwiftUI

/// View displaying segmented search results (G01).
struct ResultsView: View {
  var viewModel: RefinedSearchViewModel
  @Binding var path: CatbirdNavigationPath
  @Binding var selectedContentType: ContentType
  /// Clears the search field and returns to Discovery.
  let onReset: () -> Void
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.displayScale) private var displayScale
  @Environment(\.locale) private var locale

  init(
    viewModel: RefinedSearchViewModel,
    path: Binding<CatbirdNavigationPath>,
    selectedContentType: Binding<ContentType>,
    onReset: @escaping () -> Void
  ) {
    self.viewModel = viewModel
    self._path = path
    self._selectedContentType = selectedContentType
    self.onReset = onReset
  }

  public var body: some View {
    Group {
      if let error = viewModel.searchError {
        List {
          Section {
            SearchErrorView(
              error: error,
              retryAction: {
                Task { await retrySearch() }
              }
            )
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
          }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
      } else {
        switch selectedContentType {
        case .top, .latest:
          postResultsView
        case .people, .feeds, .starterPacks:
          nonPostResultsList
        }
      }
    }
    .task(id: appState.userDID) { await appState.feedLibraryActions.refresh() }
    .refreshable {
      if let client = appState.atProtoClient {
        await viewModel.refreshSearch(client: client, displayScale: displayScale)
      }
    }
  }

  private var nonPostResultsList: some View {
    List {
      switch selectedContentType {
      case .people:
        profileResultsSection
      case .feeds:
        feedResultsSection
      case .starterPacks:
        starterPackResultsSection
      case .top, .latest:
        EmptyView()
      }
    }
    .listStyle(.plain)
    .scrollContentBackground(.hidden)
    .background(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
  }

  // MARK: - Post Results Section (Top / Latest)

  @ViewBuilder
  private var postResultsView: some View {
    if viewModel.isSearchInFlight && viewModel.postResults.isEmpty {
      List {
        loadingResultsSection
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .background(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
    } else if viewModel.postResults.isEmpty {
      List {
        emptyResultsSection(for: selectedContentType)
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .background(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
    } else {
      PostListCollectionView(
        posts: viewModel.postResults,
        headerView: detectedLanguagesHeader,
        hasMore: viewModel.postCursor != nil,
        isLoadingMore: viewModel.isLoadingMoreResults,
        footerState: viewModel.loadMoreError != nil ? .failed : (viewModel.postCursor != nil ? (viewModel.isLoadingMoreResults ? .loading : .hidden) : .hidden),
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
        accessibilityIdentifier: "search.postResults"
      ) { post in
        SearchPostResultRow(
          post: post,
          viewModel: viewModel,
          path: $path,
          appState: appState
        )
      }
    }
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

  private var detectedLanguagesHeader: AnyView? {
    let languages = viewModel.languagesToOffer(
      contentLanguages: appState.appSettings.contentLanguages, locale: locale)
    guard !languages.isEmpty else { return nil }
    return AnyView(
      DetectedQueryLanguagesAdmonition(
        detectedLanguages: languages,
        onSelectLanguage: { langCode in
          if let client = appState.atProtoClient {
            viewModel.selectDetectedLanguage(langCode, client: client)
          }
        }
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

  // MARK: - Profile Results Section (People)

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
    (selectedContentType == .top || selectedContentType == .latest)
      && viewModel.filterState.activeFilterCount > 0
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

/// Renders a single post search result and observes `viewModel.replyParentAuthors`
/// so reply posts display "In reply to @handle" or "In reply to you".
private struct SearchPostResultRow: View {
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
