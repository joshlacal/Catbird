#if os(iOS)
  import UIKit

  extension SearchViewController {
    func applyOperatorQueryUpdate(_ query: String) {
      self.cancelPendingRefill()
      self.setSearchBarText(query)
      self.applySearchTextChange(query)
      self.setSearchFieldFocused(true)
      if !self.searchController.isActive {
        self.searchController.isActive = true
      }
      if !self.searchController.searchBar.searchTextField.isFirstResponder {
        self.searchController.searchBar.becomeFirstResponder()
      }
      let searchTextField = self.searchController.searchBar.searchTextField
      if searchTextField.isFirstResponder {
        let end = searchTextField.endOfDocument
        searchTextField.selectedTextRange = searchTextField.textRange(from: end, to: end)
      }
    }
  }
#endif
