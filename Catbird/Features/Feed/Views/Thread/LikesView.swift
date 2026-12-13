//
//  LikesView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 2/26/25.
//

import SwiftUI
import Petrel

struct LikesView: View {
    let postUri: String
    var title: String? = nil
    @Binding var path: NavigationPath
    @Environment(AppState.self) private var appState
    @State private var likes: [AppBskyFeedGetLikes.Like] = []

    private var resolvedTitle: String {
        if let title {
            return title
        }
        if postUri.contains("app.bsky.labeler.service") {
            return String(localized: "Liked By", comment: "Navigation bar title for users who liked a labeler service")
        }
        return String(localized: "Likes", comment: "Navigation bar title for users who liked a post")
    }

    @State private var loading: Bool = true
    @State private var isLoadingPage: Bool = false
    @State private var initialError: Error?
    @State private var pageError: Error?
    @State private var cursor: String?
    /// Set once a load succeeds, so returning to the screen doesn't refetch page 1.
    @State private var hasLoaded = false
    var body: some View {
        VStack {
            if loading && likes.isEmpty {
                ProgressView()
                    .padding()
            } else if let initialError = initialError, likes.isEmpty {
                ErrorStateView(
                    error: initialError,
                    title: String(localized: "Couldn’t Load Likes", comment: "Error state title when likes fail to load"),
                    action: String(localized: "load likes", comment: "Action phrase for error message when likes fail to load"),
                    retryAction: {
                        Task { await loadLikes() }
                    }
                )
            } else if likes.isEmpty, hasLoaded {
                Text("No likes yet")
                    .padding()
                    .foregroundColor(.secondary)
            } else if likes.isEmpty {
                // A cancelled load leaves nothing loaded yet; `.task` reruns it.
                ProgressView()
                    .padding()
            } else {
                List {
                    ForEach(likes, id: \.actor.did) { like in
                        ProfileRowView(profile: like.actor, path: $path)
                            .mainContentFrame()
                            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                            .alignmentGuide(.listRowSeparatorTrailing) { d in d.width }
                            .listRowSeparator(.visible)
                            .listRowInsets(EdgeInsets())
                            .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
                    }

                    if pageError != nil {
                        ListPageFailureRow {
                            Task { await loadMoreLikes() }
                        }
                        .listRowSeparator(.hidden)
                        .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
                    } else if cursor != nil {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .onAppear {
                                Task { await loadMoreLikes() }
                            }
                            .listRowSeparator(.hidden)
                            .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .refreshable {
                    await loadLikes()
                }
                .catbirdMeasure(.feed)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
        .navigationTitle(resolvedTitle)
        .task {
            // `.task` restarts each time the screen reappears, such as on the way
            // back from a liker's profile; keep the loaded pages and scroll position.
            // Pull to refresh reloads.
            guard !hasLoaded else { return }
            await loadLikes()
        }
    }
    
    private func loadLikes() async {
        loading = true
        initialError = nil
        pageError = nil
        
        do {
            guard let client = appState.atProtoClient else {
                throw NSError(domain: "AppError", code: 0, userInfo: [NSLocalizedDescriptionKey: "Not logged in"])
            }
            
            let uri = try ATProtocolURI(uriString: postUri)
            let input = AppBskyFeedGetLikes.Parameters(uri: uri, limit: 50)
            
            let (responseCode, result) = try await client.app.bsky.feed.getLikes(input: input)
            guard (200 ... 299).contains(responseCode) else {
                throw NSError(
                    domain: "LikesView",
                    code: responseCode,
                    userInfo: [NSLocalizedDescriptionKey: "Server returned error code \(responseCode)"]
                )
            }
            guard let result else {
                throw NSError(
                    domain: "LikesView",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Empty response from server"]
                )
            }
            
            var seen = Set<DID>()
            var uniqueLikes: [AppBskyFeedGetLikes.Like] = []
            for like in result.likes {
                if seen.insert(like.actor.did).inserted {
                    uniqueLikes.append(like)
                }
            }
            likes = uniqueLikes
            cursor = result.cursor
            hasLoaded = true
        } catch {
            // A load cancelled by leaving the screen isn't an error; it reruns on return.
            if !Task.isCancelled {
                self.initialError = error
            }
        }
        
        loading = false
    }
    
    private func loadMoreLikes() async {
        guard let currentCursor = cursor, !isLoadingPage else { return }
        isLoadingPage = true
        pageError = nil
        
        do {
            guard let client = appState.atProtoClient else {
                throw NSError(domain: "AppError", code: 0, userInfo: [NSLocalizedDescriptionKey: "Not logged in"])
            }
            
            let uri = try ATProtocolURI(uriString: postUri)
            let input = AppBskyFeedGetLikes.Parameters(uri: uri, limit: 50, cursor: currentCursor)
            
            let (responseCode, result) = try await client.app.bsky.feed.getLikes(input: input)
            guard (200 ... 299).contains(responseCode) else {
                throw NSError(
                    domain: "LikesView",
                    code: responseCode,
                    userInfo: [NSLocalizedDescriptionKey: "Server returned error code \(responseCode)"]
                )
            }
            guard let result else {
                throw NSError(
                    domain: "LikesView",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Empty response from server"]
                )
            }
            
            var seen = Set(likes.map(\.actor.did))
            var newLikes: [AppBskyFeedGetLikes.Like] = []
            for like in result.likes {
                if seen.insert(like.actor.did).inserted {
                    newLikes.append(like)
                }
            }
            likes.append(contentsOf: newLikes)
            if result.cursor == currentCursor || result.likes.isEmpty {
                self.cursor = nil
            } else {
                self.cursor = result.cursor
            }
        } catch {
            self.pageError = error
        }
        
        isLoadingPage = false
    }
}

#if DEBUG
#Preview("LikesView") {
  @Previewable @State var path = NavigationPath()
  NavigationStack(path: $path) {
    LikesView(
      postUri: "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.post/3l2s5xxv6fn2c",
      path: $path
    )
  }
  .previewWithAuthenticatedState()
}
#endif
