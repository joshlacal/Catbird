#if os(iOS)
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  extension PostListAndSearchUIKitTests {
    @Test("Search only exposes the visible suggestions or results to VoiceOver")
    func suggestionsHideCoveredResultsUntilDismissal() async throws {
      let (appState, sceneContext) = await self.makeTestAccount(didSuffix: "searchsuggestions")
      defer {
        sceneContext.invalidate()
        appState.cleanup()
      }

      let search = SearchViewController(
        appState: appState, appStateManager: .isolatedForTesting(), sceneContext: sceneContext,
        shellEnvironment: CatbirdShellEnvironment(), pathBinding: .constant(CatbirdNavigationPath())
      )
      search.reconcileContentForTesting()
      let discovery = try #require(search.hostedContentController)
      #expect(!discovery.view.accessibilityElementsHidden)

      search.bridgeState.isSearchFieldFocused = true
      search.reconcileSuggestionsOverlay()
      let suggestions = try #require(search.suggestionsController)
      #expect(discovery.view.accessibilityElementsHidden)
      #expect(!suggestions.view.accessibilityElementsHidden)
      #expect(!search.searchController.searchBar.accessibilityElementsHidden)

      // A response can swap the content underneath the suggestions before editing ends.
      search.viewModel.searchQuery = "catbird"
      search.viewModel.selectedContentType = .top
      search.viewModel.postResults = [try self.makeSamplePost()]
      search.viewModel.searchState = .results
      search.reconcileContentForTesting()
      let posts = try #require(search.activePostListController)
      #expect(posts.view.accessibilityElementsHidden)
      #expect(search.suggestionsController === suggestions)
      search.bridgeState.isSearchFieldFocused = false
      search.reconcileSuggestionsOverlay()
      #expect(!posts.view.accessibilityElementsHidden)
      #expect(search.suggestionsController == nil)

      search.viewModel.selectedContentType = .people
      search.bridgeState.isSearchFieldFocused = true
      search.reconcileContentForTesting()
      let people = try #require(search.hostedContentController)
      #expect(people.view.accessibilityElementsHidden)
      search.bridgeState.isSearchFieldFocused = false
      search.reconcileSuggestionsOverlay()
      #expect(!people.view.accessibilityElementsHidden)
    }
  }
#endif
