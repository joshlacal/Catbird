//
//  QuotesView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 2/26/25.
//

import OSLog
import Petrel
import SwiftUI

struct QuotesView: View {
    let postUri: String
    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme
    @State private var quotes: [AppBskyFeedDefs.PostView] = []
    @State private var loading: Bool = true
    @State private var isLoadingPage: Bool = false
    @State private var initialError: Error?
    @State private var pageError: Error?
    @State private var cursor: String?
    /// Set once a load succeeds, so returning to the screen doesn't refetch page 1.
    @State private var hasLoaded = false
  @Binding var path: CatbirdNavigationPath

    private let logger = Logger(subsystem: "blue.catbird", category: "QuotesView")
  private static let contentFilterService = ContentFilterService()
    
    var body: some View {
        VStack {
            if loading && quotes.isEmpty {
                ProgressView()
                    .padding()
            } else if let initialError, quotes.isEmpty {
        ErrorStateView(
          error: initialError,
          title: String(localized: "Couldn’t Load Quotes", comment: "Error state title when quotes fail to load"),
          retryAction: {
            Task { await loadQuotes() }
          }
        )
            } else if quotes.isEmpty, hasLoaded {
                Text("No quotes yet")
                    .padding()
                    .foregroundColor(.secondary)
            } else if quotes.isEmpty {
                // A cancelled load leaves nothing loaded yet; `.task` reruns it.
                ProgressView()
                    .padding()
            } else {
                PostListCollectionView(
                    posts: quotes,
                    hasMore: cursor != nil,
                    isLoadingMore: isLoadingPage,
                    footerState: pageError != nil ? .failed : (cursor != nil ? .loading : .hidden),
                    onLoadMore: { await loadMoreQuotes() },
                    onRefresh: { await loadQuotes() },
                    appState: appState,
                    accessibilityIdentifier: "quotes.posts"
                ) { post in
                    VStack(spacing: 0) {
                        EnhancedFeedPost(
                            feedViewPost: AppBskyFeedDefs.FeedViewPost(post: post),
                            path: $path
                        )

                        Rectangle()
                            .fill(Color.separator)
                            .frame(height: 0.5)
                    }
                }
                .background(
                    Color.primaryBackground(
                        themeManager: appState.themeManager,
                        currentScheme: colorScheme
                    )
                )
            }
        }
        .navigationTitle(Text("Quotes", comment: "Navigation bar title for posts quoting this post"))
        .task {
            // `.task` restarts each time the screen reappears, such as on the way
            // back from a quoting post; keep the loaded pages and scroll position.
            // Pull to refresh reloads.
            guard !hasLoaded else { return }
            await loadQuotes()
        }
    }
    
    private func loadQuotes() async {
        loading = true
        initialError = nil
        pageError = nil
        
        do {
            guard let client = appState.atProtoClient else {
                throw NSError(domain: "QuotesView", code: 401, userInfo: [NSLocalizedDescriptionKey: "Not signed in"])
            }
            
            let uri = try ATProtocolURI(uriString: postUri)
            let input = AppBskyFeedGetQuotes.Parameters(uri: uri, limit: 25)
            
            let (responseCode, result) = try await client.app.bsky.feed.getQuotes(input: input)
            guard (200 ... 299).contains(responseCode), let result else {
                throw NSError(domain: "QuotesView", code: responseCode, userInfo: [NSLocalizedDescriptionKey: "Unexpected response \(responseCode)"])
            }
            
      let settings = await appState.buildFilterSettings()
      let visiblePosts = await Self.contentFilterService.filterPostViews(
        result.posts,
        settings: settings
      )
      var seen = Set<String>()
      quotes = visiblePosts.filter { seen.insert($0.uri.uriString()).inserted }
            cursor = result.cursor
            hasLoaded = true
        } catch {
            logger.error("Failed to load quotes: \(error.localizedDescription)")
            // A load cancelled by leaving the screen isn't an error; it reruns on return.
            if !Task.isCancelled {
                if quotes.isEmpty {
                    initialError = error
                } else {
                    pageError = error
                }
            }
        }
        
        loading = false
    }
    
    private func loadMoreQuotes() async {
        guard let client = appState.atProtoClient,
              let currentCursor = cursor,
              !loading, !isLoadingPage else { return }
        
        isLoadingPage = true
        pageError = nil
        
        do {
            let uri = try ATProtocolURI(uriString: postUri)
            let input = AppBskyFeedGetQuotes.Parameters(
                uri: uri,
                limit: 25,
                cursor: currentCursor
            )
            
            let (responseCode, result) = try await client.app.bsky.feed.getQuotes(input: input)
            guard (200 ... 299).contains(responseCode), let result else {
                throw NSError(domain: "QuotesView", code: responseCode, userInfo: [NSLocalizedDescriptionKey: "Unexpected response \(responseCode)"])
            }
            
      let settings = await appState.buildFilterSettings()
      let visiblePosts = await Self.contentFilterService.filterPostViews(
        result.posts,
        settings: settings
      )
      var seen = Set(quotes.map { $0.uri.uriString() })
      quotes.append(contentsOf: visiblePosts.filter { seen.insert($0.uri.uriString()).inserted })
            if result.cursor == currentCursor || result.posts.isEmpty {
                cursor = nil
            } else {
                cursor = result.cursor
            }
        } catch {
            logger.error("Failed to load more quotes: \(error.localizedDescription)")
            // Pull to refresh cancels a page load still in flight; the refresh
            // replaces the pages, so that isn't a failed page.
            if !Task.isCancelled {
                pageError = error
            }
        }
        
        isLoadingPage = false
    }
}

#if DEBUG
#Preview("QuotesView") {
    @Previewable @State var path = CatbirdNavigationPath()
  NavigationStack(path: $path) {
    QuotesView(
      postUri: "at://did:plc:z72i7hdynmk6r22z27h6tvur/app.bsky.feed.post/3l2s5xxv6fn2c",
      path: $path
    )
  }
  .previewWithAuthenticatedState()
}
#endif
