//
//  KnownFollowersView.swift
//  Catbird
//
//  Shows known followers (mutual connections)
//

import Petrel
import SwiftUI

struct KnownFollowersView: View {
    let userDID: String
    @Environment(AppState.self) private var appState
    @State private var knownFollowers: [AppBskyActorDefs.ProfileView] = []
    @State private var cursor: String?
    @State private var isLoading = false
    @State private var hasMore = true
    @State private var error: Error?
    @State private var hasLoadedOnce = false
  @Binding var path: CatbirdNavigationPath
    
    var body: some View {
        List {
            if !knownFollowers.isEmpty {
                ForEach(knownFollowers, id: \.did) { follower in
                    ProfileRowView(profile: follower, path: $path)
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets())
                        .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
                    .onAppear {
                        // Load more when reaching the end
                        if follower == knownFollowers.last && hasMore && !isLoading && error == nil {
                            Task { await loadKnownFollowers() }
                        }
                    }
                }
                
                // Loading indicator for pagination
                if hasMore && isLoading {
                    ProgressView()
                        .padding()
                        .frame(maxWidth: .infinity)
                        .listRowSeparator(.hidden)
                        .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
                } else if error != nil {
                    HStack {
                        Text("Couldn’t load more.")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Try Again") {
                            Task { await loadKnownFollowers() }
                        }
                        .buttonStyle(.catbird(.tonal, size: .sm))
                    }
                    .padding()
                    .listRowSeparator(.hidden)
                    .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
                }
            } else if let error = error {
                ErrorStateView(
                    error: error,
          title: String(
            localized: "Couldn’t Load Followers You Know",
            comment: "Error state title when mutual followers fail to load."),
          style: .overlay,
                    retryAction: { Task { await loadKnownFollowers() } }
                )
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets())
                .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
            } else if !hasLoadedOnce || isLoading {
                ProgressView("Loading…")
                    .frame(maxWidth: .infinity, minHeight: 100)
                    .padding()
                    .listRowSeparator(.hidden)
                    .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
            } else {
                Text("No followers you know yet.")
                    .foregroundColor(.secondary)
                    .listRowSeparator(.hidden)
                    .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
        .navigationTitle("Followers You Know")
    #if os(iOS)
    .toolbarTitleDisplayMode(.large)
    #endif
        .refreshable {
            guard !isLoading else { return }
            cursor = nil
            await loadKnownFollowers()
        }
        .task {
            if knownFollowers.isEmpty && !isLoading {
                await loadKnownFollowers()
            }
        }
    }
    
    private func loadKnownFollowers() async {
        guard let client = appState.atProtoClient, !isLoading else { return }
        
        isLoading = true
        error = nil
        
        do {
            let params = AppBskyGraphGetKnownFollowers.Parameters(
                actor: try ATIdentifier(string: userDID),
                limit: 50,
                cursor: cursor
            )
            
            let (responseCode, output) = try await client.app.bsky.graph.getKnownFollowers(input: params)
            
            if responseCode == 200, let output = output {
                let followers = output.followers
                
                await MainActor.run {
                    if cursor == nil {
                        knownFollowers = followers
                    } else {
                        knownFollowers.append(contentsOf: followers)
                    }
                    cursor = output.cursor
                    hasMore = output.cursor != nil
                    isLoading = false
                    hasLoadedOnce = true
                }
            } else {
                await MainActor.run {
                    error = NSError(
                        domain: "KnownFollowersView",
                        code: responseCode,
                        userInfo: [
                            NSLocalizedDescriptionKey: String(
                                localized: "Couldn’t load followers you know.",
                                comment: "Error message when loading mutual followers fails."
                            )
                        ]
                    )
                    isLoading = false
                    hasLoadedOnce = true
                }
            }
        } catch {
            await MainActor.run {
                self.error = error
                isLoading = false
                hasLoadedOnce = true
            }
        }
    }
}

#if DEBUG
#Preview("KnownFollowersView") {
  AsyncPreviewContent { appState in
    NavigationStack {
      KnownFollowersView(
        userDID: appState.userDID,
          path: .constant(CatbirdNavigationPath())
      )
    }
  }
}
#endif
