//
//  TypeaheadView.swift
//  Catbird
//
//  Created on 3/9/25.
//

import SwiftUI
import Petrel
import OSLog

/// View displaying search suggestions as the user types
struct TypeaheadView: View {
    var viewModel: RefinedSearchViewModel
  @Binding var path: CatbirdNavigationPath
    @Binding var searchText: String
    @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
    @Environment(\.catbirdTheme) private var catbirdTheme
    @Environment(\.colorScheme) private var colorScheme
    
    private let logger = Logger(subsystem: "blue.catbird", category: "TypeaheadView")
    
    var body: some View {
        Group {
            if viewModel.isCommittedSearch {
                // While a committed search is loading, show a lightweight skeleton list
                List {
                    Section {
                        LoadingRowsView(count: 5)
                            .redacted(reason: .placeholder)
                            .mainContentFrame()
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
            } else if searchText.isEmpty {
                emptyStateView
            } else {
                suggestionsList
            }
        }
    .catbirdAnimation(Motion.instant, value: viewModel.typeaheadResultsCount)
    }
    
    private var emptyStateView: some View {
        SearchHistoryEmptyHint()
            .mainContentFrame()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
    }
    
    private var suggestionsList: some View {
    let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    return List {
      if let parsedATProto = ATProtoURIResolver.parse(trimmed), let sceneContext {
        ATProtoURISuggestionRow(parsed: parsedATProto) {
          Task { @MainActor in
            await ATProtoURIResolver.open(
              trimmed,
              appState: appState,
              sceneContext: sceneContext,
              tabIndex: 1
            )
          }
        }
        .mainContentFrame()
        .modifier(SearchSuggestionRowModifier())
      }

            // Direct search leads, matching the focused suggestions.
            Button {
                guard let client = appState.atProtoClient else {
                    logger.error("Empty client")
                    return
                }
                viewModel.commitSearch(client: client)
            } label: {
                SearchSuggestionRow(systemImage: "magnifyingglass", tint: catbirdTheme.accentChrome) {
                    Text(
                        "Search for “\(searchText.trimmingCharacters(in: .whitespacesAndNewlines))”",
                        comment: "Typeahead action row to submit a search query — variable is the user's typed text"
                    )
                    .appFont(AppTextRole.body.weight(.medium))
                    .foregroundStyle(catbirdTheme.accentText)
                }
                .mainContentFrame()
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("search.typeahead.submit")
            .modifier(SearchSuggestionRowModifier())

            // Profiles Section
            if !viewModel.typeaheadProfiles.isEmpty {
                Section("Profiles") {
                    let items = viewModel.typeaheadProfiles
                    let lastDID = items.last?.did
                    ForEach(items, id: \.did) { profile in
                        VStack(spacing: 0) {
                            ProfileRowView(profile: profile, path: $path)
                                .mainContentFrame()
                .padding(.top, Space.sm)
                                .onTapGesture {
                                    viewModel.addRecentProfileSearchBasic(profile: profile)
                                }

                            if profile.did != lastDID {
                                Rectangle()
                                    .fill(Color.dynamicBorder(appState.themeManager, currentScheme: colorScheme))
                                    .frame(height: 0.5)
                                    .platformIgnoresSafeArea(.container, edges: .horizontal)
                            }
                        }
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
                    }
                }
            }

        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
        .padding(0)
    }
    
}

#if DEBUG
#Preview("TypeaheadView") {
  AsyncPreviewContent { appState in
    NavigationStack {
      TypeaheadView(
        viewModel: RefinedSearchViewModel(appState: appState),
          path: .constant(CatbirdNavigationPath()),
        searchText: .constant("swift")
      )
    }
  }
}
#endif
