#if os(iOS)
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

  struct SearchPostResultsHeaderView: View {
    let viewModel: RefinedSearchViewModel
    let appState: AppState
    let onOpenFilters: @MainActor () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        if viewModel.filterState.activeFilterCount > 0 {
          SearchFilterBar(
            filterState: viewModel.filterState,
            locale: locale,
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
        }

        let readerLanguages = Set(
          (appState.appSettings.contentLanguages + [locale.language.languageCode?.identifier ?? ""])
            .map(Self.baseLanguageCode)
            .filter { !$0.isEmpty }
        )
        let unselected = DetectedQueryLanguagesAdmonition.unselectedLanguages(
          from: viewModel.detectedQueryLanguages,
          selectedLanguage: viewModel.filterState.language
        )
        .filter { !readerLanguages.contains(Self.baseLanguageCode($0)) }
        if !unselected.isEmpty {
          DetectedQueryLanguagesAdmonition(
            detectedLanguages: unselected,
            onSelectLanguage: { langCode in
              if let client = appState.atProtoClient {
                viewModel.selectDetectedLanguage(langCode, client: client)
              }
            }
          )
          .padding(.horizontal, Space.xs)
          .padding(.vertical, Space.sm)
        }

        Text(
          viewModel.selectedContentType == .top
            ? LocalizedStringResource("Top Posts", comment: "Section header for top post search results")
            : LocalizedStringResource("Latest Posts", comment: "Section header for latest post search results")
        )
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))
        .padding(.horizontal, Space.xs)
        .padding(.vertical, Space.sm)
      }
    }

    private static func baseLanguageCode(_ code: String) -> String {
      let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      return normalized.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? normalized
    }
  }

  struct SearchHostedContentView: View {
    let viewModel: RefinedSearchViewModel
    @Bindable var bridgeState: SearchUIKitBridgeState
    @Binding var path: CatbirdNavigationPath
    let onQueryLoaded: @MainActor (String) -> Void
    let onSelectTopic: @MainActor (AppBskyUnspeccedDefs.TrendView) -> Void
    let onSelectScope: @MainActor (ContentType) -> Void
    let onReset: @MainActor () -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.catbirdTheme) private var theme
    @Environment(\.locale) private var locale

    private var shouldShowPostFiltersScopeNote: Bool {
      viewModel.searchState == .results
        && viewModel.filterState.activeFilterCount > 0
        && viewModel.selectedContentType != .top
        && viewModel.selectedContentType != .latest
    }

    var body: some View {
      VStack(spacing: 0) {
        if shouldShowPostFiltersScopeNote {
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
              onReset: onReset
            )
          }
        }
      }
      .background(theme.surface(.canvas))
    }
  }
#endif
