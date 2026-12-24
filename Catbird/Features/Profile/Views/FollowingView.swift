//
//  FollowingView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 4/3/25.
//

import SwiftUI
import Petrel

struct FollowingView: View {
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
            if !viewModel.follows.isEmpty {
                let lastFollowDID = viewModel.follows.last?.did
                ForEach(viewModel.follows, id: \.did) { follow in
                    ProfileRowView(profile: follow, path: $path)
                        .listRowInsets(EdgeInsets())
                        .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
                        .onAppear {
                            // Load more when reaching the end
                            if follow.did == lastFollowDID && viewModel.hasMoreFollows && !viewModel.isLoadingMore && viewModel.error == nil {
                                Task { await viewModel.loadFollowing() }
                            }
                        }
                }
                
                // Loading indicator for pagination
                if viewModel.hasMoreFollows && viewModel.isLoadingMore {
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
                            Task { await retryLoadFollowing() }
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
          title: String(
            localized: "Couldn’t Load Following",
            comment: "Error state title when the accounts a user follows fail to load."),
          style: .overlay,
                    retryAction: { Task { await retryLoadFollowing() } }
                )
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets())
                .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
            } else if !viewModel.hasLoadedFollows || viewModel.isLoadingMore {
                ProgressView("Loading…")
                    .frame(maxWidth: .infinity, minHeight: 100)
                    .padding()
                    .listRowSeparator(.hidden)
                    .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
            } else {
                Text("Not following anyone yet.", comment: "Empty state when a user does not follow any accounts.")
                    .foregroundColor(.secondary)
                    .listRowSeparator(.hidden)
                    .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
        .navigationTitle(Text("Following", comment: "Navigation title for the list of accounts a user follows."))
    #if os(iOS)
    .toolbarTitleDisplayMode(.large)
    #endif
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Menu {
          Picker(
            "Sort by",
            selection: Binding(
              get: { viewModel.order ?? (appState.userDID == userDID ? .latest : .top) },
              set: { viewModel.selectOrder($0) }
            )
          ) {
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
            await viewModel.refreshFollowing()
        }
    .task(id: viewModel.order ?? (appState.userDID == userDID ? .latest : .top)) {
      viewModel.setDefaultOrder(viewer: appState.userDID)
            if viewModel.follows.isEmpty && !viewModel.isLoadingMore {
                await viewModel.loadFollowing()
            }
        }
    }
    
    private func retryLoadFollowing() async {
        viewModel.clearError()
        await viewModel.loadFollowing()
    }
}

#if DEBUG
#Preview("FollowingView") {
  AsyncPreviewContent { appState in
    NavigationStack {
      FollowingView(
        userDID: appState.userDID,
        client: appState.atProtoClient,
          path: .constant(CatbirdNavigationPath())
      )
    }
  }
}
#endif
