/// Full-screen feed presentation, independent of a request task's lifetime.
enum FeedContentState: Equatable {
  case content
  case loading
  case error
  case empty
  case filteredEmpty

  init(
    hasPosts: Bool,
    hasLoadedInitialResponse: Bool,
    isLoading: Bool,
    hasError: Bool,
    hasFilteredOutPosts: Bool = false
  ) {
    if hasPosts {
      self = .content
    } else if isLoading {
      self = .loading
    } else if hasError {
      self = .error
    } else if hasLoadedInitialResponse {
      self = hasFilteredOutPosts ? .filteredEmpty : .empty
    } else {
      self = .loading
    }
  }
}
