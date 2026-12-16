//
//  FollowersView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 4/3/25.
//

import Petrel
import SwiftUI

struct FollowersView: View {
    let userDID: String
    @Environment(AppState.self) private var appState
    @State private var viewModel: FollowViewModel
  @Binding var path: CatbirdNavigationPath

  init(userDID: String, client: ATProtoClient?, path: Binding<CatbirdNavigationPath>) {
        self.userDID = userDID
        self._path = path
        _viewModel = State(initialValue: FollowViewModel(client: client, userDID: userDID))
    }

    var body: some View {
        List {
            if !viewModel.followers.isEmpty {
                let lastFollowerDID = viewModel.followers.last?.did
                ForEach(viewModel.followers, id: \.did) { follower in
                    ProfileRowView(profile: follower, path: $path)
                        .listRowInsets(EdgeInsets())
                        .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
                        .onAppear {
                            // Load more when reaching the end
                            if follower.did == lastFollowerDID && viewModel.hasMoreFollowers && !viewModel.isLoadingMore && viewModel.error == nil {
                                Task { await viewModel.loadFollowers() }
                            }
                        }
                }
                
                // Loading indicator for pagination
                if viewModel.hasMoreFollowers && viewModel.isLoadingMore {
                    ProgressView()
                        .padding()
                        .frame(maxWidth: .infinity)
                        .listRowSeparator(.hidden)
                        .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
                } else if viewModel.error != nil {
                    HStack {
                        Text("Couldn’t load more.")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Try Again") {
                            Task { await retryLoadFollowers() }
                        }
                        .buttonStyle(.catbird(.tonal, size: .sm))
                    }
                    .padding()
                    .listRowSeparator(.hidden)
                    .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
                }
            } else if let error = viewModel.error {
                ErrorStateView(
                    error: error,
                    context: String(localized: "Failed to load followers", comment: "Error context shown when loading a user's followers fails."),
                    retryAction: { Task { await retryLoadFollowers() } }
                )
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets())
                .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
            } else if !viewModel.hasLoadedFollowers || viewModel.isLoadingMore {
                ProgressView("Loading…")
                    .frame(maxWidth: .infinity, minHeight: 100)
                    .padding()
                    .listRowSeparator(.hidden)
                    .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
            } else {
                Text("No followers yet.", comment: "Empty state when a user has no followers.")
                    .foregroundColor(.secondary)
                    .listRowSeparator(.hidden)
                    .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
        .navigationTitle(Text("Followers", comment: "Navigation title for the list of accounts following a user."))
    #if os(iOS)
    .toolbarTitleDisplayMode(.large)
    #endif
        .toolbar {
          ToolbarItem(placement: .primaryAction) {
            Menu {
              Picker("Sort by", selection: Binding(
                get: { viewModel.order ?? (appState.userDID == userDID ? .latest : .top) },
                set: { viewModel.selectOrder($0) }
              )) {
                Text("Latest").tag(FollowViewModel.Sort.latest)
                Text("Top").tag(FollowViewModel.Sort.top)
              }
            } label: {
              Label("Sort by", systemImage: "arrow.up.arrow.down")
            }
            .disabled(viewModel.isLoadingMore)
          }
        }
        .refreshable {
            await viewModel.refreshFollowers()
        }
        .task(id: viewModel.order ?? (appState.userDID == userDID ? .latest : .top)) {
            viewModel.setDefaultOrder(viewer: appState.userDID)
            // Then load followers
            if viewModel.followers.isEmpty && !viewModel.isLoadingMore {
                await viewModel.loadFollowers()
            }
        }
    }
    
    private func retryLoadFollowers() async {
        viewModel.clearError()
        await viewModel.loadFollowers()
    }
}

#if DEBUG
#Preview("FollowersView") {
  AsyncPreviewContent { appState in
    NavigationStack {
      FollowersView(
        userDID: appState.userDID,
        client: appState.atProtoClient,
          path: .constant(CatbirdNavigationPath())
      )
    }
  }
}
#endif
