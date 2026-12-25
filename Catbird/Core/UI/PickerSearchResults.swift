import SwiftUI

/// The rows under a picker's search field: what matches, that nothing does, or why it could not look.
struct PickerSearchResults<Item, ID: Hashable, Row: View>: View {
  let search: PickerSearch<Item>
  let id: KeyPath<Item, ID>
  var footer: Text?
  @ViewBuilder let row: (Item) -> Row

  var body: some View {
    switch search.phase {
    case .idle:
      EmptyView()
    case .searching:
      ProgressView()
        .frame(maxWidth: .infinity)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    case .found(let items) where items.isEmpty:
      ContentUnavailableView.search(text: search.query)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    case .found(let items):
      SettingsSection {
        ForEach(items, id: id) { row($0) }
      } header: {
        Text("Search Results")
      } footer: {
        footer
      }
    case .failed(let error):
      SearchErrorView(error: error) { search.retry() }
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }
  }
}
