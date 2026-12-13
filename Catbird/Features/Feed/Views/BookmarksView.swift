//
//  BookmarksView.swift
//  Catbird
//
//  Created by Claude on 9/5/24.
//

import Foundation
import SwiftUI
import Petrel
import OSLog

struct BookmarksView: View {
  // MARK: - Properties
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Binding var path: NavigationPath
  
  // State
  @State private var bookmarks: [AppBskyBookmarkDefs.BookmarkView] = []
  @State private var isLoading = false
  @State private var hasLoaded = false
  @State private var loadError: Error?
  @State private var cursor: String?
  @State private var hasMoreContent = true
  
  // Performance
  private let logger = Logger(subsystem: "blue.catbird", category: "BookmarksView")
  
  private static let baseUnit: CGFloat = 3

  // MARK: - Body
  var body: some View {
    Group {
      if !bookmarks.isEmpty {
        bookmarksListView
      } else if let loadError, !isLoading {
        ErrorStateView(
          error: loadError,
          title: String(localized: "Couldn’t Load Bookmarks", comment: "Error state title when bookmarks fail to load"),
          action: String(localized: "load your bookmarks", comment: "Action phrase for error message when loading bookmarks fails"),
          retryAction: {
            Task { await loadInitialBookmarks() }
          }
        )
      } else if hasLoaded && !isLoading {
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
    .toolbar {
      if !bookmarks.isEmpty,
         CopilotAvailability.isAvailable,
         !appState.userDID.isEmpty,
         appState.ageAccess.allows(.generalContent) {
        ToolbarItem(placement: .primaryAction) {
          Button {
            sceneContext?.presentCopilot(
              context: .bookmarks,
              contextPreview: AskCatbirdContextPreview(
                countLabel: String(
                  localized: "\(bookmarks.count) saved",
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
    .task {
      // `.task` restarts each time the screen reappears, such as on the way back
      // from a bookmarked post; keep the loaded pages and scroll position,
      // while pruning any posts unbookmarked elsewhere. Pull to refresh reloads.
      pruneRemovedBookmarks()
      guard !hasLoaded, bookmarks.isEmpty else { return }
      await loadInitialBookmarks()
    }
    .task(id: appState.userDID) {
      for await (uri, shadow) in await appState.postShadowManager.allShadowUpdates() {
        guard !Task.isCancelled else { break }
        if shadow?.bookmarked == false {
          removeUnbookmarkedItem(uri: uri)
        }
      }
    }
    .refreshable {
      await refreshBookmarks()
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
  
  // MARK: - Bookmarks List
  private var bookmarksListView: some View {
    PostListCollectionView(
      bookmarks: bookmarks,
      hasMore: hasMoreContent,
      isLoadingMore: isLoading,
      footerState: hasMoreContent ? (isLoading ? .loading : .hidden) : .hidden,
      onLoadMore: { await loadMoreBookmarks() },
      onRefresh: { await refreshBookmarks() },
      onRemoveBookmark: removeBookmark,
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
        .padding(.vertical, BookmarksView.baseUnit * 3)
        .padding(.horizontal, BookmarksView.baseUnit * 4)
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
    HStack(spacing: BookmarksView.baseUnit * 3) {
      Image(systemName: "exclamationmark.triangle")
        .foregroundStyle(.secondary)
      VStack(alignment: .leading, spacing: 2) {
        Text("Post unavailable")
          .appFont(AppTextRole.subheadline.weight(.semibold))
        Text("It may have been deleted. Swipe to remove this bookmark.")
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }
    .padding(.vertical, BookmarksView.baseUnit * 4)
    .padding(.horizontal, BookmarksView.baseUnit * 5)
    .catbirdMeasure(.feed)
    .accessibilityElement(children: .combine)
  }
  
  // MARK: - Data Loading
  
  /// Loads initial bookmarks
  private func loadInitialBookmarks() async {
    guard !isLoading else { return }
    guard let client = appState.atProtoClient else {
      loadError = String(
        localized: "Couldn’t load your bookmarks. Sign in again and try again.",
        comment: "Error message when bookmarks cannot be loaded due to missing session"
      )
      return
    }
    
    isLoading = true
    loadError = nil
    
    do {
      let (fetchedBookmarks, nextCursor) = try await appState.bookmarksManager.fetchBookmarks(
        client: client,
        limit: 50,
        cursor: nil
      )
      
      await MainActor.run {
        self.bookmarks = fetchedBookmarks
        self.cursor = nextCursor
        // If we got no bookmarks OR no cursor, there's no more content
        self.hasMoreContent = nextCursor != nil && !fetchedBookmarks.isEmpty
        self.hasLoaded = true
        self.isLoading = false
      }
      
      logger.info("Loaded \(fetchedBookmarks.count) initial bookmarks")
      
    } catch {
      await MainActor.run {
        // A load cancelled by leaving the screen isn't an error; it reruns on return.
        if !Task.isCancelled && UserFacingError.kind(of: error) != .cancelled {
          self.loadError = error
        }
        self.isLoading = false
      }
      logger.error("Failed to load initial bookmarks: \(error)")
    }
  }
  
  /// Refreshes bookmarks from the beginning
  private func refreshBookmarks() async {
    guard let client = appState.atProtoClient else { return }
    
    do {
      let (fetchedBookmarks, nextCursor) = try await appState.bookmarksManager.fetchBookmarks(
        client: client,
        limit: 50,
        cursor: nil
      )
      
      await MainActor.run {
        self.bookmarks = fetchedBookmarks
        self.cursor = nextCursor
        // If we got no bookmarks OR no cursor, there's no more content
        self.hasMoreContent = nextCursor != nil && !fetchedBookmarks.isEmpty
        self.hasLoaded = true
        self.loadError = nil
      }
      
      logger.info("Refreshed bookmarks: \(fetchedBookmarks.count) items")
      
    } catch {
      showFailureToast(for: error, action: "refresh your bookmarks")
      logger.error("Failed to refresh bookmarks: \(error)")
    }
  }
  
  /// Loads more bookmarks for pagination
  private func loadMoreBookmarks() async {
    guard hasMoreContent, !isLoading else { return }
    guard let client = appState.atProtoClient else { return }
    isLoading = true
    defer { isLoading = false }
    
    do {
      let (moreBookmarks, nextCursor) = try await appState.bookmarksManager.fetchBookmarks(
        client: client,
        limit: 50,
        cursor: cursor
      )
      
      await MainActor.run {
        self.bookmarks.append(contentsOf: moreBookmarks)
        self.cursor = nextCursor
        // If we got no bookmarks OR no cursor, there's no more content
        self.hasMoreContent = nextCursor != nil && !moreBookmarks.isEmpty
      }
      
      logger.info("Loaded \(moreBookmarks.count) more bookmarks")
      
    } catch {
      await MainActor.run {
        // Stop the footer from retrying in a loop; pull to refresh starts over.
        self.hasMoreContent = false
      }
      showFailureToast(for: error, action: "load more bookmarks")
      logger.error("Failed to load more bookmarks: \(error)")
    }
  }

  /// Removes a bookmark optimistically, restoring the row if the request fails.
  private func removeBookmark(_ bookmarkView: AppBskyBookmarkDefs.BookmarkView) async -> Bool {
    guard let client = appState.atProtoClient,
          let index = bookmarks.firstIndex(where: { $0.subject.uri == bookmarkView.subject.uri })
    else { return false }

    let postUri = bookmarkView.subject.uri
    let postUriString = postUri.uriString()
    withAnimation { _ = bookmarks.remove(at: index) }
    await appState.postShadowManager.setBookmarked(postUri: postUriString, isBookmarked: false)

    do {
      try await appState.bookmarksManager.deleteBookmark(postUri: postUri, client: client)
      appState.toastManager.show(
        ToastItem(
          message: String(localized: "Bookmark removed", comment: "Toast shown when a post is removed from bookmarks"),
          icon: "bookmark"
        )
      )
      return true
    } catch {
      withAnimation { bookmarks.insert(bookmarkView, at: min(index, bookmarks.count)) }
      await appState.postShadowManager.setBookmarked(postUri: postUriString, isBookmarked: true)
      showFailureToast(for: error, action: "remove this bookmark")
      logger.error("Failed to remove bookmark: \(error)")
      return false
    }
  }

  private func pruneRemovedBookmarks() {
    guard !bookmarks.isEmpty else { return }
    let removedURIs = Set(
      bookmarks.compactMap { bookmark -> String? in
        let uri = bookmark.subject.uri.uriString()
        return appState.postShadowManager.getShadow(forUri: uri)?.bookmarked == false ? uri : nil
      }
    )
    guard !removedURIs.isEmpty else { return }
    Motion.withAnimation(Motion.exit, reduceMotion: reduceMotion) {
      bookmarks.removeAll { removedURIs.contains($0.subject.uri.uriString()) }
    }
  }

  private func removeUnbookmarkedItem(uri: String) {
    guard bookmarks.contains(where: { $0.subject.uri.uriString() == uri }) else { return }
    Motion.withAnimation(Motion.exit, reduceMotion: reduceMotion) {
      bookmarks.removeAll { $0.subject.uri.uriString() == uri }
    }
  }

  private func showFailureToast(for error: Error, action: String) {
    guard let message = UserFacingError.message(for: error, action: action) else { return }
    appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
  }
}

#if DEBUG
#Preview("BookmarksView") {
  @Previewable @State var path = NavigationPath()
  NavigationStack(path: $path) {
    BookmarksView(path: $path)
  }
  .previewWithAuthenticatedState()
}
#endif
