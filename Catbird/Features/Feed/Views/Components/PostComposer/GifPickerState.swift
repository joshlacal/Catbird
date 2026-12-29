import Foundation

// MARK: - GIF Search & Pagination State

/// Identifies a specific GIF search request so stale responses and failures are ignored,
/// including when a new search is issued with the same query text.
struct GifSearchRequestToken: Equatable, Sendable {
  let generation: UInt64
  let query: String
}

/// Identifies a specific GIF pagination request tied to both the active search generation
/// and the cursor being fetched.
struct GifPaginationRequestToken: Equatable, Sendable {
  let generation: UInt64
  let query: String
  let cursor: String
}

/// Tracks active GIF search and pagination state while rejecting stale responses and errors.
struct GifSearchPaginationState: Equatable, Sendable {
  var gifs: [TenorGif] = []
  var isLoading = false
  var isLoadingMore = false
  var hasSearched = false
  var searchFailed = false
  var showingSearch = false
  var nextCursor: String?
  var currentQuery: String?
  private(set) var generation: UInt64 = 0
  private(set) var activePaginationCursor: String?

  var canLoadMore: Bool {
    !isLoading
      && !isLoadingMore
      && currentQuery != nil
      && nextCursor != nil
      && !(nextCursor?.isEmpty ?? true)
  }

  mutating func beginSearch(query: String) -> GifSearchRequestToken? {
    guard !query.isEmpty else { return nil }
    generation &+= 1
    gifs = []
    isLoading = true
    hasSearched = false
    searchFailed = false
    showingSearch = true
    isLoadingMore = false
    nextCursor = nil
    activePaginationCursor = nil
    currentQuery = query
    return GifSearchRequestToken(generation: generation, query: query)
  }

  @discardableResult
  mutating func applySearchSuccess(
    _ token: GifSearchRequestToken,
    results: [TenorGif],
    nextCursor: String?
  ) -> Bool {
    guard isCurrentSearch(token) else { return false }
    gifs = results
    self.nextCursor = Self.normalizedCursor(nextCursor)
    isLoading = false
    hasSearched = true
    searchFailed = false
    showingSearch = true
    return true
  }

  @discardableResult
  mutating func applySearchFailure(_ token: GifSearchRequestToken) -> Bool {
    guard isCurrentSearch(token) else { return false }
    isLoading = false
    hasSearched = true
    searchFailed = true
    showingSearch = true
    return true
  }

  mutating func beginPagination() -> GifPaginationRequestToken? {
    guard canLoadMore,
      let query = currentQuery,
      let cursor = nextCursor
    else { return nil }
    isLoadingMore = true
    activePaginationCursor = cursor
    return GifPaginationRequestToken(generation: generation, query: query, cursor: cursor)
  }

  @discardableResult
  mutating func applyPaginationSuccess(
    _ token: GifPaginationRequestToken,
    results: [TenorGif],
    nextCursor: String?
  ) -> Bool {
    guard isCurrentPagination(token) else { return false }
    let existingIDs = Set(gifs.map(\.id))
    let newGifs = results.filter { !existingIDs.contains($0.id) }
    gifs.append(contentsOf: newGifs)
    self.nextCursor = Self.normalizedCursor(nextCursor)
    isLoadingMore = false
    activePaginationCursor = nil
    return true
  }

  @discardableResult
  mutating func applyPaginationFailure(_ token: GifPaginationRequestToken) -> Bool {
    guard isCurrentPagination(token) else { return false }
    isLoadingMore = false
    activePaginationCursor = nil
    return true
  }

  mutating func clear() {
    generation &+= 1
    showingSearch = false
    hasSearched = false
    isLoading = false
    isLoadingMore = false
    searchFailed = false
    gifs = []
    nextCursor = nil
    activePaginationCursor = nil
    currentQuery = nil
  }

  private func isCurrentSearch(_ token: GifSearchRequestToken) -> Bool {
    generation == token.generation && currentQuery == token.query
  }

  private func isCurrentPagination(_ token: GifPaginationRequestToken) -> Bool {
    generation == token.generation
      && currentQuery == token.query
      && nextCursor == token.cursor
      && activePaginationCursor == token.cursor
  }

  private static func normalizedCursor(_ cursor: String?) -> String? {
    guard let cursor, !cursor.isEmpty else { return nil }
    return cursor
  }
}

// MARK: - Light-Table Playback State

/// Concrete playback action produced by a `GifLightTablePlaybackState` transition.
enum GifLightTablePlaybackAction: Equatable, Sendable {
  case play
  case pause
}

/// Keeps preview playback state and play/pause accessibility labels in sync across
/// tile hold-scrubs, inline scrubber drags, manual toggles, and Reduce Motion.
struct GifLightTablePlaybackState: Equatable, Sendable {
  private(set) var isPlaying = false
  private(set) var resumePlaybackAfterTrackScrub = false

  var toggleAccessibilityLabel: String {
    isPlaying ? "Pause GIF preview" : "Play GIF preview"
  }

  @discardableResult
  mutating func configureInitialPlayback(
    hasInitialExternalScrub: Bool,
    reduceMotion: Bool
  ) -> GifLightTablePlaybackAction {
    resumePlaybackAfterTrackScrub = false
    if hasInitialExternalScrub || reduceMotion {
      isPlaying = false
      return .pause
    }
    isPlaying = true
    return .play
  }

  @discardableResult
  mutating func togglePlayback() -> GifLightTablePlaybackAction {
    resumePlaybackAfterTrackScrub = false
    if isPlaying {
      isPlaying = false
      return .pause
    }
    isPlaying = true
    return .play
  }

  @discardableResult
  mutating func applyExternalScrub() -> GifLightTablePlaybackAction {
    resumePlaybackAfterTrackScrub = false
    isPlaying = false
    return .pause
  }

  @discardableResult
  mutating func beginTrackScrub() -> GifLightTablePlaybackAction {
    resumePlaybackAfterTrackScrub = isPlaying
    isPlaying = false
    return .pause
  }

  @discardableResult
  mutating func endTrackScrub(reduceMotion: Bool) -> GifLightTablePlaybackAction {
    let shouldResume = resumePlaybackAfterTrackScrub && !reduceMotion
    resumePlaybackAfterTrackScrub = false
    if shouldResume {
      isPlaying = true
      return .play
    }
    isPlaying = false
    return .pause
  }

  mutating func reset() {
    isPlaying = false
    resumePlaybackAfterTrackScrub = false
  }
}
