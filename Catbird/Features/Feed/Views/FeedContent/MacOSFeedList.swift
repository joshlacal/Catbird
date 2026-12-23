#if os(macOS)
  import SwiftUI

  /// The native list asks about each row as it appears. Never scan the whole feed here.
  extension FeedStateManager {
    func shouldPrefetchMacOSPage(whenShowing post: CachedFeedViewPost) -> Bool {
      guard !isLoading, !hasReachedEnd, paginationError == nil else { return false }
      // Ignore a late appearance from a row that a refresh replaced.
      let tail: ArraySlice<CachedFeedViewPost> = posts.suffix(5)
      return tail.contains { $0 === post }
    }

    /// Resolve visibility against the current feed only when leaving it. Visibility
    /// changes can arrive in either direction, including IDs removed by a refresh.
    func rememberMacOSReadingPosition(visibleIDs: [String], in viewport: FeedViewportState) {
      guard !isCleanedUp, !visibleIDs.isEmpty else { return }
      guard let first = visibleIDs.compactMap(index(of:)).min(), first > 0 else {
        viewport.clearScrollAnchor()
        return
      }
      viewport.setScrollAnchor(.init(postID: posts[first].id, offsetFromTop: 0, timestamp: Date()))
    }

    var macOSPaginationFooter: PostListFooterState {
      if loadingState == .loadingMore { return .loading }
      if paginationError != nil { return .failed }
      return hasReachedEnd ? .end : .hidden
    }
  }

  /// The Mac feed shares post content, paging and refresh behavior across its two scrolling surfaces.
  struct FeedCollectionViewWrapper: View {
    @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(\.displayScale) private var displayScale
    @Environment(\.catbirdTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var stateManager: FeedStateManager
    @Binding var navigationPath: CatbirdNavigationPath
    var onScrollOffsetChanged: ((CGFloat) -> Void)?
    var headerView: AnyView?

    @State private var isManualRefreshing = false
    @State private var isRequestingPage = false

    var body: some View {
      Group {
        switch stateManager.contentState {
        case .error:
          ErrorStateView(
            error: stateManager.feedLoadError ?? NetworkError.connectionFailed,
            title: String(localized: "Couldn’t Load Feed", comment: "Error state title when loading a feed fails"),
            action: String(
              localized: "load this feed", comment: "Action phrase for error message when loading a feed fails"),
            retryAction: { Task { await stateManager.retry() } }
          )
        case .loading:
          LoadingStateView(
            message: String(localized: "Loading feed…", comment: "Status message shown while loading a feed")
          )
        case .filteredEmpty:
          FilteredEmptyFeedStateView(
            onEditFilters: { sceneContext.presentSettings(.followingFeed) },
            onClearQuickFilters: { Task { await stateManager.clearQuickFiltersAndReload() } }
          )
        case .empty:
          emptyFeed
        case .content:
          timeline
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(theme.surface(.canvas))
      .catalystPlainButtons()
      .modifier(MacOSRefreshAction(refresh: performManualRefresh))
      .task {
        if stateManager.posts.isEmpty {
          await stateManager.loadInitialData()
        }
      }
    }

    @ViewBuilder
    private var emptyFeed: some View {
      if stateManager.currentFeedType == .timeline {
        CatbirdEmptyState(
          "Start Your Timeline",
          message: "Follow a few people and their posts will gather here.",
          mood: .curious
        ) {
          Button("Discover People") {
            sceneContext.navigationManager.tabSelection?(1)
          }
          .buttonStyle(.catbird(.primary, size: .md))
        }
      } else {
        let feedName = stateManager.currentFeedType.displayName
        let hasName =
          !feedName.isEmpty
          && feedName.lowercased() != "feed"
          && !feedName.hasPrefix("Feed: ")
          && !feedName.hasPrefix("List: ")
        let emptyTitle: LocalizedStringResource =
          hasName
          ? LocalizedStringResource(
            "No Posts in \(feedName)", comment: "Empty state title for a named feed — variable is feed name.")
          : LocalizedStringResource("No Posts Yet", comment: "Empty state title when a feed has no posts.")
        CatbirdEmptyState(
          emptyTitle,
          message: "This feed doesn’t have any posts yet. Check back later for new posts.",
          mood: .neutral
        ) {
          Button("Refresh") {
            Task { await performManualRefresh() }
          }
          .buttonStyle(.catbird(.primary, size: .md))
        }
      }
    }

    private var timeline: some View {
      let away = FeedStateManager.minScrollOffsetForNewPosts
      let near = stateManager.newPostsDismissDistance
      return ScrollViewReader { proxy in
        scrollingContent(proxy: proxy)
          .contentMargins(.top, Space.sm, for: .scrollContent)
          // Row lifetimes include offscreen prefetch. Observe only threshold crossings,
          // so a tall first post works without publishing every pixel of a scroll.
          .onScrollGeometryChange(for: CGFloat?.self) { geometry in
            let distance = geometry.contentOffset.y + geometry.contentInsets.top
            if distance <= near { return 0 }
            return distance >= away ? away : nil
          } action: { _, marker in
            if let marker {
              stateManager.updateScrollPosition(distanceFromTop: marker)
            }
          }
          .overlay(alignment: .top) {
            if stateManager.hasNewPosts, stateManager.newPostsCount > 0, stateManager.isScrolledAwayFromTop {
              NewPostsIndicator(
                newPostsCount: stateManager.newPostsCount,
                authorAvatars: stateManager.newPostsAuthorAvatars,
                onActivate: { revealNewPosts(using: proxy) },
                onDismiss: { stateManager.dismissNewPostsIndicator() }
              )
              .padding(.top, Space.sm)
            }
          }
      }
    }

    @ViewBuilder
    private func scrollingContent(proxy: ScrollViewProxy) -> some View {
      // Only a feed generator can offer swipe feedback. Keep its List even while
      // metadata is loading so the scroll position survives the response.
      if case .feed = stateManager.currentFeedType {
        List {
          if let headerView { headerView.macOSFeedRow() }
          postRows(feedbackTarget: stateManager.feedInteractionTarget)
            .macOSFeedRow()
          paginationFooter.macOSFeedRow()
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
      } else {
        let viewport = sceneContext.feedViewportStore.state(
          accountDID: sceneContext.accountDID, feedType: stateManager.currentFeedType)
        ScrollView {
          LazyVStack(spacing: 0) {
            headerView
            postRows(feedbackTarget: nil)
            paginationFooter
          }
          .scrollTargetLayout()
          .catbirdMeasure(.feed)
        }
        .modifier(MacOSFeedReadingPosition(viewport: viewport, manager: stateManager, proxy: proxy))
      }
    }

    private func postRows(feedbackTarget: FeedInteractionTarget?) -> some View {
      ForEach(stateManager.posts, id: \.id) { post in
        FeedPostRow(
          viewModel: stateManager.viewModel(for: post),
          navigationPath: $navigationPath,
          feedTypeIdentifier: stateManager.currentFeedType.identifier,
          tracksVisibilityForFeedback: feedbackTarget != nil
        )
        .environment(\.feedInteractionTarget, feedbackTarget)
        .onAppear {
          if stateManager.shouldPrefetchMacOSPage(whenShowing: post) {
            requestPage()
          }
        }
      }
    }

    @ViewBuilder
    private var paginationFooter: some View {
      let footer = stateManager.macOSPaginationFooter
      switch footer {
      case .loading, .failed:
        PostListPaginationFooterView(state: footer, onRetry: requestPage)
      case .hidden:
        // A fully filtered page can advance the cursor without causing another row to appear.
        Button("Load More", action: requestPage)
          .buttonStyle(.catbird(.tonal))
          .disabled(isRequestingPage || stateManager.isLoading)
          .frame(maxWidth: .infinity)
          .padding(.vertical, Space.sm)
      case .end:
        EmptyView()
      }
    }

    private func requestPage() {
      // Several of the last five rows can appear before loadMore enters its own task.
      guard !isRequestingPage, !stateManager.isLoading, !stateManager.hasReachedEnd else { return }
      isRequestingPage = true
      Task {
        defer { isRequestingPage = false }
        await stateManager.loadMore()
      }
    }

    private func revealNewPosts(using proxy: ScrollViewProxy) {
      let alreadyInserted = stateManager.insertedPostsAreVisible
      stateManager.clearNewPostsIndicator()
      if let firstID = stateManager.posts.first?.id {
        Motion.withAnimation(MotionIntent.enter, reduceMotion: reduceMotion) {
          proxy.scrollTo(firstID, anchor: .top)
        }
      }
      if !alreadyInserted {
        Task { await performManualRefresh() }
      }
    }

    private func performManualRefresh() async {
      guard !isManualRefreshing else { return }
      isManualRefreshing = true
      defer { isManualRefreshing = false }
      stateManager.clearNewPostsIndicator()
      await stateManager.refreshUserInitiated(displayScale: displayScale)
    }
  }

  /// Sidebar switches recreate the detail stack. Keep just the post the reader left on,
  /// in this window's existing account and feed viewport. Do not publish every scroll.
  private struct MacOSFeedReadingPosition: ViewModifier {
    let viewport: FeedViewportState
    let manager: FeedStateManager
    let proxy: ScrollViewProxy
    @State private var visibleIDs: [String] = []
    @State private var didRestore = false

    func body(content: Content) -> some View {
      content
        .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.05) { ids in
          if !ids.isEmpty { visibleIDs = ids }
        }
        .onAppear {
          // A thread can cover a still-live feed. Preserve its precise offset on Back.
          guard !didRestore else { return }
          didRestore = true
          guard let anchor = viewport.getScrollAnchor(), manager.contains(postID: anchor.postID) else { return }
          proxy.scrollTo(anchor.postID, anchor: .top)
        }
        .onDisappear {
          manager.rememberMacOSReadingPosition(visibleIDs: visibleIDs, in: viewport)
        }
    }
  }

  extension View {
    fileprivate func macOSFeedRow() -> some View {
      catbirdMeasure(.feed)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }
  }
#endif
