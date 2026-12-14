//
//  BookmarksView.swift
//  Catbird
//
//  Created by Claude on 9/5/24.
//

import Foundation
import OSLog
import Petrel
import SwiftUI

struct BookmarksView: View {
  // MARK: - Properties

  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Binding var path: CatbirdNavigationPath

  @State private var viewModel = BookmarksViewModel()

  // MARK: - Body

  var body: some View {
    Group {
      if !viewModel.bookmarks.isEmpty {
        bookmarksListView
      } else if let loadError = viewModel.lastLoadError, !viewModel.isLoading {
        ErrorStateView(
          error: loadError,
          title: String(localized: "Couldn’t Load Bookmarks", comment: "Error state title when bookmarks fail to load"),
          action: String(
            localized: "load your bookmarks", comment: "Action phrase for error message when loading bookmarks fails"),
          retryAction: {
            Task { await viewModel.loadInitialBookmarks(appState: appState) }
          }
        )
      } else if let loadErrorMessage = viewModel.loadError, !viewModel.isLoading {
        ErrorStateView(
          message: loadErrorMessage,
          title: String(localized: "Couldn’t Load Bookmarks", comment: "Error state title when bookmarks fail to load"),
          style: .fullScreen,
          retryAction: {
            Task { await viewModel.loadInitialBookmarks(appState: appState) }
          }
        )
      } else if viewModel.hasLoaded && !viewModel.isLoading {
        emptyStateView
      } else {
        ProgressView()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .navigationTitle("Bookmarks")
    #if os(iOS)
    .navigationBarTitleDisplayMode(.large)
    #endif
    .searchable(
      text: $viewModel.searchText,
      prompt: Text("Search bookmarks", comment: "Search bar placeholder for saved bookmarks")
    )
    .toolbar {
      if !viewModel.bookmarks.isEmpty,
         CopilotAvailability.isAvailable,
         !appState.userDID.isEmpty,
         appState.ageAccess.allows(.generalContent)
      {
        ToolbarItem(placement: .primaryAction) {
          Button {
            sceneContext?.presentCopilot(
              context: .bookmarks,
              contextPreview: AskCatbirdContextPreview(
                countLabel: String(
                  localized: "\(viewModel.bookmarks.count) saved",
                  comment: "Bookmark count shown in Ask Catbird context header."
                )
              )
            )
          } label: {
            Image(systemName: "sparkles")
              .accessibilityLabel("Ask Catbird about bookmarks")
          }
          .accessibilityIdentifier("bookmarks.toolbar.askCatbird")
        }
      }
    }
    .onChange(of: appState.userDID) { _, newDID in
      viewModel.reset(for: newDID)
    }
    .task(id: appState.userDID) {
      // `.task(id:)` restarts when the account changes or the screen reappears
      // (e.g., returning from a bookmarked post). Reset immediately on DID change;
      // otherwise keep loaded pages, search query, and scroll position while pruning
      // posts unbookmarked elsewhere.
      if viewModel.activeAccountDID != appState.userDID {
        viewModel.reset(for: appState.userDID)
      }
      Motion.withAnimation(Motion.exit, reduceMotion: reduceMotion) {
        _ = viewModel.pruneRemovedBookmarks(using: appState.postShadowManager)
      }
      guard !viewModel.hasLoaded, viewModel.bookmarks.isEmpty, !appState.userDID.isEmpty else {
        return
      }
      await viewModel.loadInitialBookmarks(appState: appState)
    }
    .task(id: appState.userDID) {
      for await (uri, shadow) in await appState.postShadowManager.allShadowUpdates() {
        guard !Task.isCancelled else { break }
        if shadow?.bookmarked == false {
          Motion.withAnimation(Motion.exit, reduceMotion: reduceMotion) {
            _ = viewModel.removeUnbookmarkedItem(uri: uri)
          }
        }
      }
    }
    .refreshable {
      await viewModel.refreshBookmarks(appState: appState)
    }
    .background(Color.primaryBackground(themeManager: appState.themeManager, currentScheme: colorScheme))
  }

  // MARK: - Empty State

  private var emptyStateView: some View {
    CatbirdEmptyState(
      "Nothing Saved Yet",
      message: "Tap the bookmark on any post and it will be kept here for later."
    )
  }

  // MARK: - Filter Bar

  private var filterBarView: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.sm) {
        ForEach(BookmarksFilter.allCases) { filter in
          CatbirdChip(
            title: Text(filter.title),
            isSelected: viewModel.selectedFilter == filter
          ) {
            viewModel.selectedFilter = filter
          }
          .accessibilityIdentifier(filter.accessibilityIdentifier)
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.xs)
    }
    .catbirdMeasure(.feed)
    .accessibilityIdentifier("bookmarks.filterBar")
  }

  // MARK: - Search & Filter Empty State

  private var searchEmptyStateView: some View {
    VStack(spacing: Space.md) {
      if !viewModel.trimmedSearchText.isEmpty {
        ContentUnavailableView.search(text: viewModel.trimmedSearchText)
      } else {
        ContentUnavailableView(
          String(
            localized: "No Matching Bookmarks",
            comment: "Empty state title when no loaded bookmarks match the selected filter"
          ),
          systemImage: viewModel.selectedFilter.systemImage,
          description: Text(
            filterEmptyDescription(
              noun: viewModel.selectedFilter.emptyDescriptionNoun,
              loadedCount: viewModel.bookmarks.count
            )
          )
        )
      }

      if viewModel.hasMoreContent {
        Button {
          Task { await viewModel.loadMoreBookmarks(appState: appState) }
        } label: {
          if viewModel.isLoadingMore {
            ProgressView()
              .controlSize(.small)
          } else {
            Text(
              "Load Older Bookmarks",
              comment: "Button title to fetch older bookmark pages when search or filter has no matches"
            )
          }
        }
        .buttonStyle(.catbird(.tonal, size: .md))
        .disabled(viewModel.isLoadingMore)
        .accessibilityIdentifier("bookmarks.emptySearch.loadOlder")
      }
    }
    .padding(.vertical, Space.xxl)
    .padding(.horizontal, Space.screenMargin)
    .frame(maxWidth: .infinity)
  }

  // MARK: - Inline Filtered Footer

  private var filteredFooterView: some View {
    HStack(spacing: Space.md) {
      Text(
        filteredFooterSummaryText(
          matchCount: viewModel.filteredBookmarks.count,
          loadedCount: viewModel.bookmarks.count
        )
      )
      .appFont(AppTextRole.footnote)
      .foregroundStyle(theme.text(.secondary))

      Spacer(minLength: Space.sm)

      Button {
        Task { await viewModel.loadMoreBookmarks(appState: appState) }
      } label: {
        if viewModel.isLoadingMore {
          ProgressView()
            .controlSize(.small)
        } else {
          Text(
            "Load Older Bookmarks",
            comment: "Inline footer action to load older bookmark pages while searching or filtering"
          )
        }
      }
      .buttonStyle(.catbird(.quiet, size: .sm))
      .disabled(viewModel.isLoadingMore)
      .accessibilityIdentifier("bookmarks.filteredFooter.loadOlder")
    }
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.md)
    .catbirdCard(.panel, radius: .md)
    .padding(.horizontal, Space.screenMargin)
    .padding(.vertical, Space.md)
    .catbirdMeasure(.feed)
    .accessibilityIdentifier("bookmarks.filteredFooter")
  }

  private func filterEmptyDescription(noun: String, loadedCount: Int) -> String {
    String(
      localized: "No \(noun) found in \(loadedCount) loaded bookmarks.",
      comment: "Empty state description when a bookmark filter has no matches in loaded bookmarks"
    )
  }

  private func filteredFooterSummaryText(matchCount: Int, loadedCount: Int) -> String {
    if matchCount == 1 {
      return String(
        localized: "Showing 1 match in \(loadedCount) loaded",
        comment: "Inline footer count when 1 bookmark matches active search or filter"
      )
    }
    return String(
      localized: "Showing \(matchCount) matches in \(loadedCount) loaded",
      comment: "Inline footer count when multiple bookmarks match active search or filter"
    )
  }

  // MARK: - Bookmarks List

  private var bookmarksListView: some View {
    let isFiltering = viewModel.isFiltering
    let showInlineFooter = isFiltering
      && viewModel.hasMoreContent
      && !viewModel.filteredBookmarks.isEmpty

    return PostListCollectionView(
      bookmarks: viewModel.filteredBookmarks,
      pinnedHeaderView: AnyView(filterBarView),
      emptyView: viewModel.hasNoSearchResults ? AnyView(searchEmptyStateView) : nil,
      footerView: showInlineFooter ? AnyView(filteredFooterView) : nil,
      hasMore: isFiltering ? false : viewModel.hasMoreContent,
      isLoadingMore: viewModel.isLoadingMore,
      footerState: isFiltering
        ? .hidden
        : (viewModel.hasMoreContent ? (viewModel.isLoadingMore ? .loading : .hidden) : .hidden),
      onLoadMore: { await viewModel.loadMoreBookmarks(appState: appState) },
      onRefresh: { await viewModel.refreshBookmarks(appState: appState) },
      onRemoveBookmark: { bookmark in
        await viewModel.removeBookmark(bookmark, appState: appState)
      },
      appState: appState,
      accessibilityIdentifier: "bookmarks.posts"
    ) { bookmarkView in
      bookmarkRowView(bookmarkView)
    }
  }

  // MARK: - Bookmark Row

  /// Matches the main feed: the same post component, spacing, and full-width hairline divider.
  @ViewBuilder
  private func bookmarkRowView(_ bookmarkView: AppBskyBookmarkDefs.BookmarkView) -> some View {
    VStack(spacing: 0) {
      switch bookmarkView.item {
      case .appBskyFeedDefsPostView(let postView):
        EnhancedFeedPost(
          feedViewPost: AppBskyFeedDefs.FeedViewPost(post: postView),
          path: $path
        )

      case .appBskyFeedDefsBlockedPost(let blocked):
        BlockedContentCard(
          relationship: BlockRelationship(blockedPost: blocked),
          authorDid: blocked.author.did.didString(),
          postUri: blocked.uri,
          variant: .feed,
          path: $path
        )
        .padding(.vertical, Space.md)
        .padding(.horizontal, Space.lg)
        .catbirdMeasure(.feed)

      case .appBskyFeedDefsNotFoundPost:
        unavailablePostRow

      case .unexpected:
        unavailablePostRow
      }

      Rectangle()
        .fill(Color.separator)
        .frame(height: 0.5)
    }
  }

  private var unavailablePostRow: some View {
    HStack(spacing: Space.md) {
      Image(systemName: "exclamationmark.triangle")
        .foregroundStyle(.secondary)
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text("Post unavailable")
          .appFont(AppTextRole.subheadline.weight(.semibold))
        Text("It may have been deleted. Swipe to remove this bookmark.")
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }
    .padding(.vertical, Space.md)
    .padding(.horizontal, Space.lg)
    .catbirdMeasure(.feed)
    .accessibilityElement(children: .combine)
  }
}

#if DEBUG
#Preview("BookmarksView") {
    @Previewable @State var path = CatbirdNavigationPath()
  NavigationStack(path: $path) {
    BookmarksView(path: $path)
  }
  .previewWithAuthenticatedState()
}
#endif
