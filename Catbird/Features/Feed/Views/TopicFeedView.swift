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
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy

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
  }

  @State private var selectedTab: Tab = .top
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

  private var effectiveReduceMotion: Bool {
    accessibilityPolicy.effectiveReduceMotion(systemReduceMotion: systemReduceMotion)
  }

  private var resolvedContext: TopicHeaderContext? {
    TopicHeaderContext.resolve(for: topic, appState: appState)
  }

  public var body: some View {
    VStack(spacing: 0) {
      if let context = resolvedContext {
        TopicContextHeaderView(context: context)
      }

      TopicFeedTabBar(
        selectedTab: $selectedTab,
        reduceMotion: effectiveReduceMotion
      )

      TopicFeedPager(
        selectedTab: $selectedTab,
        topContent: {
          TopicTabContentView(
            topic: topic,
            tab: .top,
            state: topTabState,
            path: $path,
            appState: appState,
            scrollsToTop: selectedTab == .top,
            onSwitchToLatest: switchToLatest
          )
        },
        latestContent: {
          TopicTabContentView(
            topic: topic,
            tab: .latest,
            state: latestTabState,
            path: $path,
            appState: appState,
            scrollsToTop: selectedTab == .latest,
            onSwitchToLatest: nil
          )
        }
      )
    }
    .navigationTitle(topic)
    .modifier(TopicFeedInlineTitleModifier())
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        ShareLink(item: shareURL)
      }
    }
    .task(id: selectedTab) {
      let state = selectedTab == .top ? topTabState : latestTabState
      if !state.hasLoadedInitial {
        await state.loadInitial(topic: topic, appState: appState)
      }
    }
  }

  private func switchToLatest() {
    PlatformHaptics.selection()
    Motion.withAnimation(Motion.instant, reduceMotion: effectiveReduceMotion) {
      selectedTab = .latest
    }
  }
}

// MARK: - Tab Content View

private struct TopicTabContentView: View {
  let topic: String
  let tab: TopicFeedView.Tab
  @Bindable var state: TopicTabState
  @Binding var path: CatbirdNavigationPath
  let appState: AppState
  let scrollsToTop: Bool
  let onSwitchToLatest: (() -> Void)?

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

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
        ErrorStateView(
          message: error,
          title: String(localized: "Couldn’t Load Posts", comment: "Error state title when topic posts fail to load."),
          style: .overlay,
          retryAction: { Task { await state.refresh(topic: topic, appState: appState) } }
        )
      } else if state.posts.isEmpty && state.hasLoadedInitial {
        emptyStateView
      } else {
        PostListCollectionView(
          posts: state.posts,
          hasMore: state.cursor != nil,
          isLoadingMore: state.isLoadingMore,
          footerState: state.errorMessage != nil
            ? .failed
            : (state.cursor != nil ? (state.isLoadingMore ? .loading : .hidden) : .hidden),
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
            CatbirdHairline(extent: .fullWidth)
          }
        }
      }
    }
  }

  private var emptyStateView: some View {
    ScrollView {
      VStack(spacing: Space.md) {
        Image(systemName: "text.bubble")
          .catbirdSymbol(.hero)
          .foregroundStyle(theme.text(.secondary))
          .accessibilityHidden(true)

        Text("No posts found for “\(topic)”")
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
          .multilineTextAlignment(.center)

        Text("Try switching to Latest posts or refreshing to check for new activity.")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
          .multilineTextAlignment(.center)
          .padding(.horizontal, Space.x3l)

        recoveryActions
          .padding(.top, Space.sm)
      }
      .frame(maxWidth: .infinity)
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.x4l)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  @ViewBuilder
  private var recoveryActions: some View {
    let layout =
      dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: Space.sm))
      : AnyLayout(HStackLayout(spacing: Space.sm))
    layout {
      if let onSwitchToLatest, tab == .top {
        Button {
          onSwitchToLatest()
        } label: {
          Text("Switch to Latest")
        }
        .buttonStyle(.catbird(.primary, size: .md))
      }

      Button {
        Task { await state.refresh(topic: topic, appState: appState) }
      } label: {
        Text("Refresh")
      }
      .buttonStyle(.catbird(tab == .top && onSwitchToLatest != nil ? .muted : .primary, size: .md))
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
