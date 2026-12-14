//
//  BookmarksViewModel.swift
//  Catbird
//

import Foundation
import OSLog
import Observation
import Petrel

/// Content-type filter chips for saved bookmarks.
enum BookmarksFilter: String, CaseIterable, Identifiable, Sendable {
  case all
  case media
  case links
  case quotes

  var id: String { rawValue }

  var title: String {
    switch self {
    case .all:
      return String(localized: "All", comment: "Filter chip showing all saved bookmarks")
    case .media:
      return String(localized: "Media", comment: "Filter chip showing saved bookmarks with images or video")
    case .links:
      return String(localized: "Links", comment: "Filter chip showing saved bookmarks with external links")
    case .quotes:
      return String(localized: "Quotes", comment: "Filter chip showing saved bookmarks that quote another post")
    }
  }

  var systemImage: String {
    switch self {
    case .all:
      return "bookmark"
    case .media:
      return "photo.on.rectangle"
    case .links:
      return "link"
    case .quotes:
      return "quote.bubble"
    }
  }

  var emptyDescriptionNoun: String {
    switch self {
    case .all:
      return String(localized: "bookmarks", comment: "Plural noun for bookmarks in empty filter state")
    case .media:
      return String(localized: "media bookmarks", comment: "Plural noun for media bookmarks in empty filter state")
    case .links:
      return String(localized: "link bookmarks", comment: "Plural noun for link bookmarks in empty filter state")
    case .quotes:
      return String(localized: "quote bookmarks", comment: "Plural noun for quote bookmarks in empty filter state")
    }
  }

  var accessibilityIdentifier: String {
    "bookmarks.filter.\(rawValue)"
  }
}

/// Account-scoped view model owning loaded bookmarks, pagination state, live search, and content filters.
@MainActor
@Observable
final class BookmarksViewModel {
  typealias FetchPage = @Sendable (
    _ limit: Int,
    _ cursor: String?
  ) async throws -> (bookmarks: [AppBskyBookmarkDefs.BookmarkView], cursor: String?)

  // MARK: - Properties

  private let logger = Logger(subsystem: "blue.catbird", category: "BookmarksViewModel")
  private let pageLimit: Int

  private(set) var activeAccountDID: String = ""
  private var accountGeneration: UInt64 = 0
  private var activeFetchTask: Task<(bookmarks: [AppBskyBookmarkDefs.BookmarkView], cursor: String?), Error>?

  // Data
  var bookmarks: [AppBskyBookmarkDefs.BookmarkView] = [] {
    didSet { updateFilteredBookmarks() }
  }

  // Loading & pagination state
  var isLoading = false
  var isLoadingMore = false
  var hasLoaded = false
  var loadError: String?
  private(set) var lastLoadError: Error?
  var cursor: String?
  var hasMoreContent = true

  // Search & filtering
  var searchText = "" {
    didSet { updateFilteredBookmarks() }
  }

  var selectedFilter: BookmarksFilter = .all {
    didSet { updateFilteredBookmarks() }
  }

  // MARK: - Precomputed Projections

  private(set) var filteredBookmarks: [AppBskyBookmarkDefs.BookmarkView] = []

  var trimmedSearchText: String {
    searchText.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  var isFiltering: Bool {
    !trimmedSearchText.isEmpty || selectedFilter != .all
  }

  var hasNoSearchResults: Bool {
    isFiltering && !bookmarks.isEmpty && filteredBookmarks.isEmpty
  }

  // MARK: - Initialization

  init(pageLimit: Int = 50) {
    self.pageLimit = pageLimit
    updateFilteredBookmarks()
  }

  // MARK: - Account Isolation

  /// Cancels any in-flight bookmark fetch and clears all state for the newly active account DID.
  func reset(for accountDID: String) {
    activeFetchTask?.cancel()
    activeFetchTask = nil
    accountGeneration &+= 1
    activeAccountDID = accountDID

    bookmarks = []
    searchText = ""
    selectedFilter = .all
    cursor = nil
    hasMoreContent = true
    hasLoaded = false
    isLoading = false
    isLoadingMore = false
    loadError = nil
    lastLoadError = nil
  }

  // MARK: - Data Loading

  /// Loads the first page of bookmarks for `appState`'s active account.
  func loadInitialBookmarks(appState: AppState) async {
    let requestedDID = appState.userDID
    guard !requestedDID.isEmpty else {
      reset(for: "")
      return
    }
    if activeAccountDID != requestedDID {
      reset(for: requestedDID)
    }
    guard let client = appState.atProtoClient else {
      lastLoadError = nil
      loadError = String(
        localized: "Couldn’t load your bookmarks. Sign in again and try again.",
        comment: "Error message when bookmarks cannot be loaded due to missing session"
      )
      return
    }

    let bookmarksManager = appState.bookmarksManager
    await loadInitialBookmarks(
      for: requestedDID,
      currentAccountDID: { appState.userDID },
      fetch: { limit, cursor in
        try await bookmarksManager.fetchBookmarks(client: client, limit: limit, cursor: cursor)
      }
    )
  }

  /// Testable initial bookmark load that discards responses whose captured DID is stale.
  func loadInitialBookmarks(
    for requestedDID: String,
    currentAccountDID: @escaping @MainActor () -> String,
    fetch: @escaping FetchPage
  ) async {
    guard !requestedDID.isEmpty, currentAccountDID() == requestedDID, !isLoading else { return }
    if activeAccountDID != requestedDID {
      reset(for: requestedDID)
    }

    let generation = accountGeneration
    isLoading = true
    loadError = nil
    lastLoadError = nil

    do {
      let (fetchedBookmarks, nextCursor) = try await runTrackedFetch(limit: pageLimit, cursor: nil, fetch: fetch)
      guard isCurrentRequest(did: requestedDID, generation: generation, currentAccountDID: currentAccountDID) else {
        if generation == accountGeneration {
          isLoading = false
        }
        return
      }

      bookmarks = fetchedBookmarks
      cursor = nextCursor
      hasMoreContent = nextCursor != nil && !fetchedBookmarks.isEmpty
      hasLoaded = true
      isLoading = false

      logger.info("Loaded \(fetchedBookmarks.count) initial bookmarks")
    } catch {
      guard isCurrentRequest(did: requestedDID, generation: generation, currentAccountDID: currentAccountDID) else {
        if generation == accountGeneration {
          isLoading = false
        }
        return
      }
      if !Task.isCancelled {
        if UserFacingError.kind(of: error) != .cancelled {
          lastLoadError = error
        }
        loadError = UserFacingError.message(for: error, action: "load your bookmarks")
      }
      isLoading = false
      logger.error("Failed to load initial bookmarks: \(error)")
    }
  }

  /// Refreshes bookmarks from the beginning for `appState`'s active account.
  func refreshBookmarks(appState: AppState) async {
    let requestedDID = appState.userDID
    guard !requestedDID.isEmpty, let client = appState.atProtoClient else { return }
    if activeAccountDID != requestedDID {
      reset(for: requestedDID)
    }

    let bookmarksManager = appState.bookmarksManager
    do {
      try await refreshBookmarks(
        for: requestedDID,
        currentAccountDID: { appState.userDID },
        fetch: { limit, cursor in
          try await bookmarksManager.fetchBookmarks(client: client, limit: limit, cursor: cursor)
        }
      )
    } catch {
      showFailureToast(for: error, action: "refresh your bookmarks", appState: appState)
    }
  }

  /// Testable refresh that discards responses whose captured DID is stale.
  func refreshBookmarks(
    for requestedDID: String,
    currentAccountDID: @escaping @MainActor () -> String,
    fetch: @escaping FetchPage
  ) async throws {
    guard !requestedDID.isEmpty, currentAccountDID() == requestedDID else { return }
    if activeAccountDID != requestedDID {
      reset(for: requestedDID)
    }

    let generation = accountGeneration

    do {
      let (fetchedBookmarks, nextCursor) = try await runTrackedFetch(limit: pageLimit, cursor: nil, fetch: fetch)
      guard isCurrentRequest(did: requestedDID, generation: generation, currentAccountDID: currentAccountDID) else {
        return
      }

      bookmarks = fetchedBookmarks
      cursor = nextCursor
      hasMoreContent = nextCursor != nil && !fetchedBookmarks.isEmpty
      hasLoaded = true
      loadError = nil
      lastLoadError = nil

      logger.info("Refreshed bookmarks: \(fetchedBookmarks.count) items")
    } catch {
      guard isCurrentRequest(did: requestedDID, generation: generation, currentAccountDID: currentAccountDID) else {
        return
      }
      logger.error("Failed to refresh bookmarks: \(error)")
      throw error
    }
  }

  /// Loads the next page of older bookmarks for `appState`'s active account.
  func loadMoreBookmarks(appState: AppState) async {
    let requestedDID = appState.userDID
    guard !requestedDID.isEmpty, let client = appState.atProtoClient else { return }

    let bookmarksManager = appState.bookmarksManager
    do {
      try await loadMoreBookmarks(
        for: requestedDID,
        currentAccountDID: { appState.userDID },
        fetch: { limit, cursor in
          try await bookmarksManager.fetchBookmarks(client: client, limit: limit, cursor: cursor)
        }
      )
    } catch {
      showFailureToast(for: error, action: "load more bookmarks", appState: appState)
    }
  }

  /// Testable pagination load that preserves active search/filters and discards stale-DID responses.
  func loadMoreBookmarks(
    for requestedDID: String,
    currentAccountDID: @escaping @MainActor () -> String,
    fetch: @escaping FetchPage
  ) async throws {
    guard hasMoreContent, !isLoading, !isLoadingMore else { return }
    guard activeAccountDID == requestedDID, currentAccountDID() == requestedDID else { return }

    let generation = accountGeneration
    let pageCursor = cursor
    isLoadingMore = true

    do {
      let (moreBookmarks, nextCursor) = try await runTrackedFetch(limit: pageLimit, cursor: pageCursor, fetch: fetch)
      guard isCurrentRequest(did: requestedDID, generation: generation, currentAccountDID: currentAccountDID) else {
        return
      }

      appendUniqueBookmarks(moreBookmarks)
      cursor = nextCursor
      hasMoreContent = nextCursor != nil && !moreBookmarks.isEmpty
      isLoadingMore = false

      logger.info("Loaded \(moreBookmarks.count) more bookmarks")
    } catch {
      guard isCurrentRequest(did: requestedDID, generation: generation, currentAccountDID: currentAccountDID) else {
        return
      }
      // When auto-paginating unfiltered scroll, stop the footer from retrying in a loop;
      // when filtering on demand, keep the button available so the user can retry.
      if !isFiltering {
        hasMoreContent = false
      }
      isLoadingMore = false
      logger.error("Failed to load more bookmarks: \(error)")
      throw error
    }
  }

  // MARK: - Bookmark Mutations

  /// Removes a bookmark optimistically, restoring the row if the request fails for the same account.
  func removeBookmark(
    _ bookmarkView: AppBskyBookmarkDefs.BookmarkView,
    appState: AppState
  ) async -> Bool {
    let requestedDID = appState.userDID
    let generation = accountGeneration
    guard activeAccountDID == requestedDID,
          let client = appState.atProtoClient,
          let index = bookmarks.firstIndex(where: { $0.subject.uri == bookmarkView.subject.uri })
    else { return false }

    let postUri = bookmarkView.subject.uri
    let postUriString = postUri.uriString()
    _ = bookmarks.remove(at: index)
    await appState.postShadowManager.setBookmarked(postUri: postUriString, isBookmarked: false)

    do {
      try await appState.bookmarksManager.deleteBookmark(postUri: postUri, client: client)
      guard isCurrentRequest(did: requestedDID, generation: generation, currentAccountDID: { appState.userDID }) else {
        return true
      }
      appState.toastManager.show(
        ToastItem(
          message: String(localized: "Bookmark removed", comment: "Toast shown when a post is removed from bookmarks"),
          icon: "bookmark"
        )
      )
      return true
    } catch {
      if isCurrentRequest(did: requestedDID, generation: generation, currentAccountDID: { appState.userDID }) {
        bookmarks.insert(bookmarkView, at: min(index, bookmarks.count))
        await appState.postShadowManager.setBookmarked(postUri: postUriString, isBookmarked: true)
        showFailureToast(for: error, action: "remove this bookmark", appState: appState)
      }
      logger.error("Failed to remove bookmark: \(error)")
      return false
    }
  }

  /// Removes any loaded bookmarks that were unbookmarked elsewhere in the app.
  @discardableResult
  func pruneRemovedBookmarks(using postShadowManager: PostShadowManager) -> Bool {
    guard !bookmarks.isEmpty else { return false }
    let removedURIs = Set(
      bookmarks.compactMap { bookmark -> String? in
        let uri = bookmark.subject.uri.uriString()
        return postShadowManager.getShadow(forUri: uri)?.bookmarked == false ? uri : nil
      }
    )
    guard !removedURIs.isEmpty else { return false }
    bookmarks.removeAll { removedURIs.contains($0.subject.uri.uriString()) }
    return true
  }

  /// Removes a single bookmark when a shadow update marks it unbookmarked.
  @discardableResult
  func removeUnbookmarkedItem(uri: String) -> Bool {
    guard bookmarks.contains(where: { $0.subject.uri.uriString() == uri }) else { return false }
    bookmarks.removeAll { $0.subject.uri.uriString() == uri }
    return true
  }

  // MARK: - Filtering & Search

  private func updateFilteredBookmarks() {
    let query = trimmedSearchText
    let filter = selectedFilter

    guard !query.isEmpty || filter != .all else {
      filteredBookmarks = bookmarks
      return
    }

    filteredBookmarks = bookmarks.filter { bookmark in
      Self.matches(bookmark, filter: filter, query: query)
    }
  }

  static func matches(
    _ bookmark: AppBskyBookmarkDefs.BookmarkView,
    filter: BookmarksFilter,
    query: String
  ) -> Bool {
    guard case .appBskyFeedDefsPostView(let postView) = bookmark.item else {
      return filter == .all && query.isEmpty
    }

    guard matchesFilter(postView, filter: filter) else {
      return false
    }

    guard !query.isEmpty else {
      return true
    }

    return matchesSearch(postView, query: query)
  }

  private static func matchesFilter(
    _ postView: AppBskyFeedDefs.PostView,
    filter: BookmarksFilter
  ) -> Bool {
    switch filter {
    case .all:
      return true
    case .media:
      return hasMediaEmbed(postView.embed)
    case .links:
      return hasLinkContent(postView)
    case .quotes:
      return hasQuoteEmbed(postView.embed)
    }
  }

  private static func hasMediaEmbed(_ embed: AppBskyFeedDefs.PostViewEmbedUnion?) -> Bool {
    guard let embed else { return false }
    switch embed {
    case .appBskyEmbedImagesView, .appBskyEmbedGalleryView, .appBskyEmbedVideoView:
      return true
    case .appBskyEmbedRecordWithMediaView(let recordWithMedia):
      switch recordWithMedia.media {
      case .appBskyEmbedImagesView, .appBskyEmbedGalleryView, .appBskyEmbedVideoView:
        return true
      default:
        return false
      }
    default:
      return false
    }
  }

  private static func hasLinkContent(_ postView: AppBskyFeedDefs.PostView) -> Bool {
    if let embed = postView.embed {
      switch embed {
      case .appBskyEmbedExternalView:
        return true
      case .appBskyEmbedRecordWithMediaView(let recordWithMedia):
        if case .appBskyEmbedExternalView = recordWithMedia.media {
          return true
        }
      default:
        break
      }
    }

    guard let feedPost = postView.record.decoded(AppBskyFeedPost.self),
          let facets = feedPost.facets
    else { return false }

    for facet in facets {
      for feature in facet.features {
        if case .appBskyRichtextFacetLink = feature {
          return true
        }
      }
    }
    return false
  }

  private static func hasQuoteEmbed(_ embed: AppBskyFeedDefs.PostViewEmbedUnion?) -> Bool {
    guard let embed else { return false }
    switch embed {
    case .appBskyEmbedRecordView, .appBskyEmbedRecordWithMediaView:
      return true
    default:
      return false
    }
  }

  private static func matchesSearch(
    _ postView: AppBskyFeedDefs.PostView,
    query: String
  ) -> Bool {
    // 1. Author handle (supports queries with or without leading "@") and display name
    let handle = postView.author.handle.description
    if handle.localizedCaseInsensitiveContains(query)
      || "@\(handle)".localizedCaseInsensitiveContains(query)
    {
      return true
    }
    if let displayName = postView.author.displayName,
       displayName.localizedCaseInsensitiveContains(query)
    {
      return true
    }

    // 2. Post body text
    if let feedPost = postView.record.decoded(AppBskyFeedPost.self),
       feedPost.text.localizedCaseInsensitiveContains(query)
    {
      return true
    }

    // 3. Embed content: quoted post text, image/gallery/video alt text, and external link metadata
    if let embed = postView.embed, matchesEmbedSearch(embed, query: query) {
      return true
    }

    return false
  }

  private static func matchesEmbedSearch(
    _ embed: AppBskyFeedDefs.PostViewEmbedUnion,
    query: String
  ) -> Bool {
    switch embed {
    case .appBskyEmbedImagesView(let imagesView):
      return imagesView.images.contains { $0.alt.localizedCaseInsensitiveContains(query) }

    case .appBskyEmbedGalleryView(let galleryView):
      return galleryView.items.contains { item in
        guard case .appBskyEmbedGalleryViewImage(let image) = item else { return false }
        return image.alt.localizedCaseInsensitiveContains(query)
      }

    case .appBskyEmbedVideoView(let videoView):
      return videoView.alt?.localizedCaseInsensitiveContains(query) ?? false

    case .appBskyEmbedExternalView(let externalView):
      return matchesExternalSearch(externalView.external, query: query)

    case .appBskyEmbedRecordView(let recordView):
      return matchesQuotedRecordSearch(recordView.record, query: query)

    case .appBskyEmbedRecordWithMediaView(let recordWithMedia):
      if matchesQuotedRecordSearch(recordWithMedia.record.record, query: query) {
        return true
      }
      switch recordWithMedia.media {
      case .appBskyEmbedImagesView(let imagesView):
        return imagesView.images.contains { $0.alt.localizedCaseInsensitiveContains(query) }
      case .appBskyEmbedGalleryView(let galleryView):
        return galleryView.items.contains { item in
          guard case .appBskyEmbedGalleryViewImage(let image) = item else { return false }
          return image.alt.localizedCaseInsensitiveContains(query)
        }
      case .appBskyEmbedVideoView(let videoView):
        return videoView.alt?.localizedCaseInsensitiveContains(query) ?? false
      case .appBskyEmbedExternalView(let externalView):
        return matchesExternalSearch(externalView.external, query: query)
      default:
        return false
      }

    default:
      return false
    }
  }

  private static func matchesExternalSearch(
    _ external: AppBskyEmbedExternal.ViewExternal,
    query: String
  ) -> Bool {
    external.title.localizedCaseInsensitiveContains(query)
      || external.description.localizedCaseInsensitiveContains(query)
      || external.uri.uriString().localizedCaseInsensitiveContains(query)
  }

  private static func matchesQuotedRecordSearch(
    _ record: AppBskyEmbedRecord.ViewRecordUnion,
    query: String
  ) -> Bool {
    guard case .appBskyEmbedRecordViewRecord(let viewRecord) = record else {
      return false
    }
    if let quotedPost = viewRecord.value.decoded(AppBskyFeedPost.self),
       quotedPost.text.localizedCaseInsensitiveContains(query)
    {
      return true
    }
    return false
  }

  // MARK: - Private Helpers

  private func runTrackedFetch(
    limit: Int,
    cursor: String?,
    fetch: @escaping FetchPage
  ) async throws -> (bookmarks: [AppBskyBookmarkDefs.BookmarkView], cursor: String?) {
    let fetchTask = Task {
      try await fetch(limit, cursor)
    }
    activeFetchTask?.cancel()
    activeFetchTask = fetchTask
    defer {
      if activeFetchTask == fetchTask {
        activeFetchTask = nil
      }
    }
    return try await withTaskCancellationHandler {
      try await fetchTask.value
    } onCancel: {
      fetchTask.cancel()
    }
  }

  private func isCurrentRequest(
    did requestedDID: String,
    generation: UInt64,
    currentAccountDID: @MainActor () -> String
  ) -> Bool {
    !Task.isCancelled
      && generation == accountGeneration
      && activeAccountDID == requestedDID
      && currentAccountDID() == requestedDID
  }

  private func appendUniqueBookmarks(_ incoming: [AppBskyBookmarkDefs.BookmarkView]) {
    guard !incoming.isEmpty else { return }
    var seen = Set(bookmarks.map { $0.subject.uri.uriString() })
    let unique = incoming.filter { seen.insert($0.subject.uri.uriString()).inserted }
    guard !unique.isEmpty else { return }
    bookmarks.append(contentsOf: unique)
  }

  private func showFailureToast(for error: Error, action: String, appState: AppState) {
    guard let message = UserFacingError.message(for: error, action: action) else { return }
    appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
  }
}
