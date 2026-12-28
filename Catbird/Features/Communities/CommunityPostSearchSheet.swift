import SwiftUI

struct CommunityPostSearch: Identifiable {
  let id = UUID()
  let query: String
  let viewerDID: String
}

/// Keep the directory's cursor and the Search tab intact. A one-off fallback
/// has no typeahead, community suggestions or extra recent-search write.
struct CommunityPostSearchSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.displayScale) private var displayScale
  @Environment(AppState.self) private var appState
  // periphery:ignore - bound via projected value in SwiftUI view body.
  @State private var path = CatbirdNavigationPath()
  @State private var search: RefinedSearchViewModel
  private let query: String

  init(appState: AppState, query: String) {
    self.query = query
    _search = State(initialValue: RefinedSearchViewModel(appState: appState))
  }

  var body: some View {
    NavigationStack(path: $path) {
      ResultsView(
        viewModel: search, path: $path, selectedContentType: .constant(.top),
        showCommunities: false, onReset: { dismiss() }
      )
      .navigationTitle(query)
      .platformInlineNavigationTitle()
      .catbirdSheetToolbar(cancelTitle: "Done", onCancel: { dismiss() })
      .modifier(CatbirdRouteDestinationModifier(appState: appState, path: $path))
      .task {
        guard let client = appState.atProtoClient, !search.isCommittedSearch else { return }
        search.searchQuery = query
        search.searchState = .results
        search.isCommittedSearch = true
        await search.refreshSearch(client: client, displayScale: displayScale)
      }
    }
  }
}
