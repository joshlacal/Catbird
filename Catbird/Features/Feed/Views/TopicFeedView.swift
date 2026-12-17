//
//  TopicFeedView.swift
//  Catbird
//
//  Created by Josh LaCalamito on 8/24/26.
//

import OSLog
import Petrel
import SwiftUI

/// Screen for viewing posts associated with a specific topic (queried via searchPostsV2).
public struct TopicFeedView: View {
  public let topic: String
  @Binding var path: CatbirdNavigationPath
  @Environment(AppState.self) private var appState

  public enum Tab: String, CaseIterable, Identifiable {
    case top = "Top"
    case latest = "Latest"

    public var id: String { rawValue }
    var localizedTitle: LocalizedStringResource {
      switch self {
      case .top:
        return LocalizedStringResource("Top", comment: "Topic feed sort segment showing top posts")
      case .latest:
        return LocalizedStringResource("Latest", comment: "Topic feed sort segment showing most recent posts")
      }
    }
    var sortKey: String {
      switch self {
      case .top: return "top"
      case .latest: return SearchSort.latest.searchPostsV2Value
      }
    }
  }

  @State private var selectedTab: Tab = .top
  @State private var visitedTabs: Set<Tab> = [.top]
  @State private var topTabState = TopicTabState(sort: "top")
  @State private var latestTabState = TopicTabState(sort: SearchSort.latest.searchPostsV2Value)
  init(topic: String, path: Binding<CatbirdNavigationPath>) {
    self.topic = topic
    self._path = path
  }

  private var shareURL: URL {
    let encodedTopic = topic.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? topic
    return URL(string: "https://bsky.app/topic/\(encodedTopic)") ?? URL(string: "https://bsky.app")!
  }

  public var body: some View {
    VStack(spacing: 0) {
      Picker("Sort", selection: $selectedTab) {
        ForEach(Tab.allCases) { tab in
          Text(tab.localizedTitle).tag(tab)
        }
      }
      .pickerStyle(.segmented)
      .padding(.horizontal)
      .padding(.vertical, 8)

      ZStack {
        // Top tab
        if visitedTabs.contains(.top) {
          TopicTabContentView(
            topic: topic,
            state: topTabState,
            path: $path,
            appState: appState,
            scrollsToTop: selectedTab == .top
          )
          .opacity(selectedTab == .top ? 1 : 0)
          .allowsHitTesting(selectedTab == .top)
        }

        // Latest tab
        if visitedTabs.contains(.latest) {
          TopicTabContentView(
            topic: topic,
            state: latestTabState,
            path: $path,
            appState: appState,
            scrollsToTop: selectedTab == .latest
          )
          .opacity(selectedTab == .latest ? 1 : 0)
          .allowsHitTesting(selectedTab == .latest)
        }
      }
    }
    .navigationTitle(topic)
    #if os(iOS)
    .toolbarTitleDisplayMode(.inline)
    #endif
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        ShareLink(item: shareURL)
      }
    }
    .onChange(of: selectedTab) { _, tab in
      visitedTabs.insert(tab)
    }
    .task(id: selectedTab) {
      let state = selectedTab == .top ? topTabState : latestTabState
      if !state.hasLoadedInitial {
        await state.loadInitial(topic: topic, appState: appState)
      }
    }
  }
}

// MARK: - Tab Content View

private struct TopicTabContentView: View {
  let topic: String
  @Bindable var state: TopicTabState
  @Binding var path: CatbirdNavigationPath
  let appState: AppState
  let scrollsToTop: Bool

  var body: some View {
    Group {
      if state.isLoading && state.posts.isEmpty {
        VStack {
          Spacer()
          ProgressView()
            .scaleEffect(1.3)
          Spacer()
        }
      } else if let error = state.errorMessage, state.posts.isEmpty {
        VStack(spacing: 16) {
          Spacer()
          Image(systemName: "exclamationmark.triangle")
            .font(.system(size: 44))
            .foregroundStyle(.secondary)
          Text(error)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 32)
          Button("Try Again") {
            Task {
              await state.refresh(topic: topic, appState: appState)
            }
          }
          .buttonStyle(.catbird(.primary))
          Spacer()
        }
      } else if state.posts.isEmpty && state.hasLoadedInitial {
        VStack(spacing: 12) {
          Spacer()
          Image(systemName: "text.bubble")
            .font(.system(size: 44))
            .foregroundStyle(.secondary)
          Text("No posts found for “\(topic)”")
            .appFont(AppTextRole.headline)
            .foregroundStyle(.primary)
          Text("Try checking back later or explore other topics.")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 32)
          Spacer()
        }
      } else {
        PostListCollectionView(
          posts: state.posts,
          hasMore: state.cursor != nil,
          isLoadingMore: state.isLoadingMore,
          footerState: state.errorMessage != nil ? .failed : (state.cursor != nil ? (state.isLoadingMore ? .loading : .hidden) : .hidden),
          onLoadMore: { await state.loadMore(topic: topic, appState: appState) },
          onRefresh: { await state.refresh(topic: topic, appState: appState) },
          scrollsToTop: scrollsToTop,
          appState: appState,
          accessibilityIdentifier: "topic.posts"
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
      }
    }
  }
}

// MARK: - Tab State Model

@MainActor
@Observable
final class TopicTabState {
  let sort: String
  var posts: [AppBskyFeedDefs.PostView] = []
  var cursor: String? = nil
  var isLoading: Bool = false
  var isLoadingMore: Bool = false
  var errorMessage: String? = nil
  var hasLoadedInitial: Bool = false

  @ObservationIgnored private var usesKeywordFallback: Bool = false
  @ObservationIgnored private let contentFilterService = ContentFilterService()
  @ObservationIgnored private let logger = Logger(subsystem: "blue.catbird", category: "TopicFeed")

  init(sort: String) {
    self.sort = sort
  }

  /// Builds `searchPostsV2` query parameters: declared `topics` first for `app.bsky.feed.post#topic`
  /// posts, or free-text `query` when falling back for keyword/trending topic views.
  static func searchParameters(
    topic: String,
    sort: String,
    cursor: String?,
    usesKeywordFallback: Bool
  ) -> AppBskyFeedSearchPostsV2.Parameters {
    if usesKeywordFallback {
      return AppBskyFeedSearchPostsV2.Parameters(
        cursor: cursor,
        limit: 25,
        query: topic,
        sort: sort
      )
    }
    return AppBskyFeedSearchPostsV2.Parameters(
      cursor: cursor,
      limit: 25,
      sort: sort,
      topics: [topic]
    )
  }

  func loadInitial(topic: String, appState: AppState) async {
    guard !isLoading, !hasLoadedInitial else { return }
    isLoading = true
    errorMessage = nil
    usesKeywordFallback = false

    if let page = await fetchPage(topic: topic, cursor: nil, appState: appState) {
      self.posts = page.posts
      self.cursor = page.cursor
      self.hasLoadedInitial = true
    }
    self.isLoading = false
  }

  func refresh(topic: String, appState: AppState) async {
    guard !isLoading else { return }
    isLoading = true
    errorMessage = nil
    usesKeywordFallback = false

    if let page = await fetchPage(topic: topic, cursor: nil, appState: appState) {
      self.posts = page.posts
      self.cursor = page.cursor
      self.hasLoadedInitial = true
    }
    self.isLoading = false
  }

  func loadMore(topic: String, appState: AppState) async {
    guard let currentCursor = cursor, !isLoading, !isLoadingMore else { return }
    isLoadingMore = true
    errorMessage = nil

    if let page = await fetchPage(topic: topic, cursor: currentCursor, appState: appState) {
      let existingURIs = Set(self.posts.map { $0.uri.uriString() })
      let newPosts = page.posts.filter { !existingURIs.contains($0.uri.uriString()) }
      self.posts.append(contentsOf: newPosts)
      self.cursor = page.cursor
    }
    self.isLoadingMore = false
  }

  /// Fetches one page and drops posts the viewer has muted, blocked or hidden, the
  /// same way search results are filtered. Sets `errorMessage` and returns nil on failure.
  private func fetchPage(
    topic: String, cursor: String?, appState: AppState
  ) async -> (posts: [AppBskyFeedDefs.PostView], cursor: String?)? {
    guard let client = appState.atProtoClient else {
      errorMessage = String(localized: "Couldn’t load posts. Sign in again and try again.", comment: "Error message when topic posts cannot load due to missing session")
      return nil
    }

    let settings = await appState.buildFilterSettings()

    // On page 1, prefer declared `topics: [topic]` search so posts tagged via `record.topic`
    // surface even if the post body doesn't repeat the word; fall back to keyword `query`
    // for trending topic phrases or AppViews without `topics` index coverage.
    if cursor == nil && !usesKeywordFallback {
      if let (code, data) = try? await client.app.bsky.feed.searchPostsV2(
        input: Self.searchParameters(topic: topic, sort: sort, cursor: nil, usesKeywordFallback: false)
      ), (200...299).contains(code), let data, !data.posts.isEmpty {
        let visible = await contentFilterService.filterPostViews(data.posts, settings: settings)
        if !visible.isEmpty {
          return (visible, data.cursor)
        }
      }
      usesKeywordFallback = true
    }

    do {
      let (responseCode, data) = try await client.app.bsky.feed.searchPostsV2(
        input: Self.searchParameters(
          topic: topic,
          sort: sort,
          cursor: cursor,
          usesKeywordFallback: usesKeywordFallback
        )
      )
      guard (200...299).contains(responseCode), let data else {
        logger.error("Topic search failed with status \(responseCode)")
        errorMessage = String(localized: "Couldn’t load posts. Pull to try again.", comment: "Error message when topic search returns a server error")
        return nil
      }
      let visible = await contentFilterService.filterPostViews(data.posts, settings: settings)
      return (visible, data.cursor)
    } catch {
      logger.error("Topic search failed: \(error.localizedDescription)")
      errorMessage = UserFacingError.message(for: error, action: "load posts")
      return nil
    }
  }
}
