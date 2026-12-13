//
//  RepostsView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 2/26/25.
//

import SwiftUI
import Petrel
import OSLog

struct RepostsView: View {
    let postUri: String
    @Binding var path: NavigationPath
    @Environment(AppState.self) private var appState
    @State private var reposts: [AppBskyActorDefs.ProfileView] = []
    @State private var loading: Bool = true
    @State private var isLoadingPage: Bool = false
    @State private var initialError: Error?
    @State private var pageError: Error?
    @State private var cursor: String?
    /// Set once a load succeeds, so returning to the screen doesn't refetch page 1.
    @State private var hasLoaded = false

    private let logger = Logger(subsystem: "blue.catbird", category: "RepostsView")

    var body: some View {
        VStack {
            if loading && reposts.isEmpty {
                ProgressView()
                    .padding()
            } else if let initialError, reposts.isEmpty {
                ErrorStateView(
                    error: initialError,
                    title: String(localized: "Couldn’t Load Reposts", comment: "Error state title when reposts fail to load"),
                    action: String(localized: "load reposts", comment: "Action phrase for error message when reposts fail to load"),
                    retryAction: {
                        Task { await loadReposts() }
                    }
                )
            } else if reposts.isEmpty, hasLoaded {
                Text("No reposts yet")
                    .padding()
                    .foregroundColor(.secondary)
            } else if reposts.isEmpty {
                // A cancelled load leaves nothing loaded yet; `.task` reruns it.
                ProgressView()
                    .padding()
            } else {
                List {
                    ForEach(reposts, id: \.did) { profile in
                        ProfileRowView(profile: profile, path: $path)
                            .mainContentFrame()
                            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                            .alignmentGuide(.listRowSeparatorTrailing) { d in d.width }
                            .listRowSeparator(.visible)
                            .listRowInsets(EdgeInsets())
                            .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
                    }

                    if pageError != nil {
                        ListPageFailureRow {
                            Task { await loadMoreReposts() }
                        }
                        .listRowSeparator(.hidden)
                        .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
                    } else if cursor != nil {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .onAppear {
                                Task { await loadMoreReposts() }
                            }
                            .listRowSeparator(.hidden)
                            .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .refreshable {
                    await loadReposts()
                }
                .catbirdMeasure(.feed)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
        .navigationTitle(Text("Reposts", comment: "Navigation bar title for users who reposted this post"))
        .task {
            // `.task` restarts each time the screen reappears, such as on the way
            // back from a reposter's profile; keep the loaded pages and scroll position.
            // Pull to refresh reloads.
            guard !hasLoaded else { return }
            await loadReposts()
        }
    }
    
    private func loadReposts() async {
        loading = true
        initialError = nil
        pageError = nil
        
        do {
            guard let client = appState.atProtoClient else {
                throw NSError(domain: "RepostsView", code: 401, userInfo: [NSLocalizedDescriptionKey: "Not signed in"])
            }
            
            let uri = try ATProtocolURI(uriString: postUri)
            let input = AppBskyFeedGetRepostedBy.Parameters(uri: uri, limit: 50)
            
            let (responseCode, result) = try await client.app.bsky.feed.getRepostedBy(input: input)
            guard (200 ... 299).contains(responseCode), let result else {
                throw NSError(domain: "RepostsView", code: responseCode, userInfo: [NSLocalizedDescriptionKey: "Unexpected response \(responseCode)"])
            }
            
            var seen = Set<String>()
            reposts = result.repostedBy.filter { seen.insert($0.did.didString()).inserted }
            cursor = result.cursor
            hasLoaded = true
        } catch {
            logger.error("Failed to load reposts: \(error.localizedDescription)")
            // A load cancelled by leaving the screen isn't an error; it reruns on return.
            if !Task.isCancelled {
                if reposts.isEmpty {
                    initialError = error
                } else {
                    pageError = error
                }
            }
        }
        
        loading = false
    }
    
    private func loadMoreReposts() async {
        guard let client = appState.atProtoClient,
              let currentCursor = cursor,
              !loading, !isLoadingPage else { return }
        
        isLoadingPage = true
        pageError = nil
        
        do {
            let uri = try ATProtocolURI(uriString: postUri)
            let input = AppBskyFeedGetRepostedBy.Parameters(
                uri: uri,
                limit: 50,
                cursor: currentCursor
            )
            
            let (responseCode, result) = try await client.app.bsky.feed.getRepostedBy(input: input)
            guard (200 ... 299).contains(responseCode), let result else {
                throw NSError(domain: "RepostsView", code: responseCode, userInfo: [NSLocalizedDescriptionKey: "Unexpected response \(responseCode)"])
            }
            
            var seen = Set(reposts.map { $0.did.didString() })
            reposts.append(contentsOf: result.repostedBy.filter { seen.insert($0.did.didString()).inserted })
            if result.cursor == currentCursor || result.repostedBy.isEmpty {
                cursor = nil
            } else {
                cursor = result.cursor
            }
        } catch {
            logger.error("Failed to load more reposts: \(error.localizedDescription)")
            pageError = error
        }
        
        isLoadingPage = false
    }
}

#if DEBUG
#Preview("RepostsView") {
  @Previewable @State var path = NavigationPath()
  NavigationStack(path: $path) {
    RepostsView(
      postUri: "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.post/3l2s5xxv6fn2c",
      path: $path
    )
  }
  .previewWithAuthenticatedState()
}
#endif
