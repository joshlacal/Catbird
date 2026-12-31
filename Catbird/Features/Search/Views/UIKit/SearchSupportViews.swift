import Petrel
import SwiftUI

// MARK: - Search Support Views

struct SearchPostResultRowHostView: View {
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

/// Shared by the native post list and the SwiftUI post list.
struct SearchPostSummary: View {
  let viewModel: RefinedSearchViewModel
  let appState: AppState
  let communitySearch: CommunitySearchSession?
  @Binding var path: CatbirdNavigationPath
  @Environment(\.locale) private var locale

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      let languages = viewModel.languagesToOffer(
        contentLanguages: appState.appSettings.contentLanguages, locale: locale)
      if !languages.isEmpty {
        DetectedQueryLanguagesAdmonition(
          detectedLanguages: languages,
          onSelectLanguage: { langCode in
            if let client = appState.atProtoClient {
              viewModel.selectDetectedLanguage(langCode, client: client)
            }
          }
        )
      }
      if let communitySearch {
        CommunitySearchMatches(search: viewModel, session: communitySearch, path: $path)
      }
    }
    .onChange(of: CommunitySearchRequest(search: viewModel, appState: appState)) { _, request in
      communitySearch?.discardUnlessCurrent(request)
    }
  }
}

#if os(iOS)
  struct SearchPostResultsHeaderView: View {
    let viewModel: RefinedSearchViewModel
    let appState: AppState
    let communitySearch: CommunitySearchSession
    @Binding var path: CatbirdNavigationPath
    let onOpenFilters: @MainActor () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        SearchFilterBar(
          filterState: viewModel.filterState,
          locale: locale,
          onUpdateFilters: { updated in
            if let client = appState.atProtoClient {
              viewModel.applyFilterState(updated, client: client)
            }
          },
          onFiltersTap: onOpenFilters,
          onResetFilters: {
            if let client = appState.atProtoClient {
              viewModel.applyFilterState(
                SearchFilterState(sort: viewModel.filterState.sort),
                client: client
              )
            }
          }
        )

        SearchPostSummary(viewModel: viewModel, appState: appState, communitySearch: communitySearch, path: $path)
      }
    }

    /// Keep the filter header mounted for Top and Latest post results so header height remains stable.
    static func hasContent(viewModel: RefinedSearchViewModel, appState: AppState, locale: Locale) -> Bool {
      viewModel.selectedContentType == .top
        || viewModel.selectedContentType == .latest
        || viewModel.filterState.activeFilterCount > 0
        || !viewModel.languagesToOffer(
          contentLanguages: appState.appSettings.contentLanguages, locale: locale
        ).isEmpty
    }
  }

  struct SearchHostedContentView: View {
    let viewModel: RefinedSearchViewModel
    @Bindable var bridgeState: SearchUIKitBridgeState
    @Binding var path: CatbirdNavigationPath
    let onOpenFilters: @MainActor () -> Void
    let onQueryLoaded: @MainActor (String) -> Void
    let onSelectTopic: @MainActor (AppBskyUnspeccedDefs.TrendView) -> Void
    let onSelectScope: @MainActor (ContentType) -> Void
    let onReset: @MainActor () -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var theme
    @Environment(\.locale) private var locale

    private var shouldShowInlineFilterBar: Bool {
      (viewModel.searchState == .results || (viewModel.searchState == .loading && viewModel.isCommittedSearch))
        && (viewModel.selectedContentType == .top || viewModel.selectedContentType == .latest)
    }

    private var shouldShowPostFiltersScopeNote: Bool {
      viewModel.searchState == .results
        && viewModel.filterState.activeFilterCount > 0
        && viewModel.selectedContentType != .top
        && viewModel.selectedContentType != .latest
    }

    var body: some View {
      VStack(spacing: 0) {
        if shouldShowInlineFilterBar {
          SearchFilterBar(
            filterState: viewModel.filterState,
            locale: locale,
            onUpdateFilters: { updated in
              if let client = appState.atProtoClient {
                viewModel.applyFilterState(updated, client: client)
              }
            },
            onFiltersTap: onOpenFilters,
            onResetFilters: {
              if let client = appState.atProtoClient {
                viewModel.applyFilterState(
                  SearchFilterState(sort: viewModel.filterState.sort),
                  client: client
                )
              }
            }
          )
        } else if shouldShowPostFiltersScopeNote {
          HStack(spacing: Space.sm) {
            Image(systemName: "line.3.horizontal.decrease.circle")
              .foregroundStyle(theme.text(.secondary))
              .accessibilityHidden(true)
            Text("Post filters apply to Top and Latest results.")
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.secondary))
              .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.xs)
            Button("View Posts") {
              onSelectScope(.top)
            }
            .buttonStyle(.catbird(.quiet, size: .sm))
          }
          .padding(.horizontal, Space.screenMargin)
          .padding(.vertical, Space.xs)
          .background(theme.surface(.card))
          .overlay(alignment: .bottom) {
            CatbirdHairline()
          }
        }

        Group {
          switch viewModel.searchState {
          case .idle:
            DiscoveryView(
              viewModel: viewModel,
              path: $path,
              showAllTrendingTopics: $bridgeState.isShowingAllTrendingTopics,
              showAllSavedSearches: $bridgeState.isShowingAllSavedSearches,
              showSuggestedProfiles: $bridgeState.isShowingSuggestedProfiles,
              showAddFeedSheet: $bridgeState.isShowingAddFeedSheet,
              onQueryLoaded: onQueryLoaded,
              onSelectTopic: onSelectTopic
            )
          case .searching:
            TypeaheadView(
              viewModel: viewModel,
              path: $path,
              searchText: $bridgeState.searchText
            )
          case .loading:
            SearchLoadingSkeletonView()
          case .results:
            @Bindable var bindableVM = viewModel
            ResultsView(
              viewModel: viewModel,
              path: $path,
              selectedContentType: $bindableVM.selectedContentType,
              communitySearch: bridgeState.communitySearch,
              onReset: onReset
            )
          }
        }
      }
      .background(theme.surface(.canvas))
    }
  }
#endif
