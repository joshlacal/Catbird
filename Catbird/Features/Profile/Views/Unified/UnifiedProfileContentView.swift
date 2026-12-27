import AppIntents
import Petrel
import SwiftUI

struct UnifiedProfileContentView: View {
  let profile: AppBskyActorDefs.ProfileViewDetailed
  let viewModel: ProfileViewModel
  let appState: AppState
  let contentMaxWidth: CGFloat
  let hasAttemptedLoadPosts: Bool
  let hasAttemptedLoadReplies: Bool
  let hasAttemptedLoadMedia: Bool
  @Binding var isEditingProfile: Bool
  @Binding var navigationPath: CatbirdNavigationPath
  let refreshAllContent: @MainActor () async -> Void
  let onTabChange: @MainActor (ProfileTab) -> Void
  let requestUnblock: @MainActor () -> Void
  /// Reports whether the banner has scrolled fully out of view, taking the header name under the bar.
  var onHeaderScrolledPastChange: @MainActor (Bool) -> Void = { _ in }
  var scrollToTopRequestID: Int = 0

  private static let bannerHeight: CGFloat = 200

  @State private var inlineSuggestedFollows: [AppBskyActorDefs.ProfileView] = []
  @State private var showingAllSuggestedFollows = false

  #if os(iOS)
  @State private var headerGeometry = FlexibleHeaderGeometry()
  @State private var scrollThresholdTracker = ScrollThresholdTracker()
    @State private var scrollToPinnedHeaderRequestID = 0
  #endif
  #if os(macOS)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
  #endif

  var body: some View {
    Group {
      #if os(iOS)
      iosBody
      #else
      macOSBody
      #endif
    }
    .onChange(of: profile.did) { _, _ in
      inlineSuggestedFollows = []
      showingAllSuggestedFollows = false
    }
    .sheet(isPresented: $showingAllSuggestedFollows) {
      ContextualSuggestedFollowsSheet(
        actorDID: profile.did.didString(),
        actorHandle: profile.handle.description,
        path: $navigationPath,
        initialSuggestions: inlineSuggestedFollows
      )
    }
  }

  // MARK: - iOS Implementation (PostListCollectionView Stack)

  #if os(iOS)
  private var iosBody: some View {
    ZStack {
      PostListCollectionView(
        boxedPosts: currentBoxedPosts,
        headerView: AnyView(profileHeaderView),
        pinnedHeaderView: AnyView(profileTabPicker),
        // Labeler info, More, and the loading and empty states. Each shows only while the
        // tab has no rows, so it sits under the picker in the rows' place.
        emptyView: AnyView(VStack(spacing: 0) { tabContent }),
        hasMore: currentHasMore,
        isLoadingMore: currentIsLoadingMore,
        footerState: currentFooterState,
        onLoadMore: currentLoadMoreAction,
        onRefresh: { await headerGeometry.refresh(refreshAllContent) },
        onScrollOffsetChanged: { normalizedOffset in
          let clamped = min(normalizedOffset, 0)
          if abs(headerGeometry.offset - clamped) > 0.01 {
            headerGeometry.offset = clamped
          }
          let scrolledPast = normalizedOffset > Self.bannerHeight
          if scrollThresholdTracker.lastReportedScrolledPast != scrolledPast {
            scrollThresholdTracker.lastReportedScrolledPast = scrolledPast
            onHeaderScrolledPastChange(scrolledPast)
          }
        },
        scrollsToTop: true,
        scrollPositionKey: currentScrollPositionKey,
        scrollPositionScope: scrollPositionScope,
        scrollToTopRequestID: scrollToTopRequestID,
          scrollToPinnedHeaderRequestID: scrollToPinnedHeaderRequestID,
        appState: appState,
        accessibilityIdentifier: "profile.posts"
      ) { boxedPost in
        postRowView(boxedPost: boxedPost)
      }
      .extendingUnderTopBar()
      .refreshingFromHeaderPull()
      .environment(\.moderationListFilterExemptDID, profile.did.didString())
      .ignoresSafeArea(edges: .top)
      .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
    }
    // Loads a tab when it is chosen. Not from the picker's own onChange: the picker lives in a
    // collection view supplementary view, and a tab switch can remove that view for a moment.
    .onChange(of: viewModel.selectedProfileTab) { _, tab in
      if tab != .more { onTabChange(tab) }
    }
    .entityContext(
      EntityIdentifier(
        for: ProfileEntity.self,
        identifier: profile.did.didString()
      )
    )
  }

  private var currentScrollPositionKey: String {
    "\(scrollPositionScope):\(viewModel.selectedProfileTab.rawValue)"
  }

  /// This account's view of this profile: its tabs share the pinned picker's position.
  private var scrollPositionScope: String {
    "\(appState.userDID):\(profile.did.didString())"
  }

  private var currentBoxedPosts: [EquatableBox<AppBskyFeedDefs.FeedViewPost>] {
    switch viewModel.selectedProfileTab {
    case .posts:
      if !hasAttemptedLoadPosts || (viewModel.isLoading && viewModel.boxedPosts.isEmpty) {
        return []
      }
      return viewModel.displayPosts
    case .replies:
      if !hasAttemptedLoadReplies || (viewModel.isLoading && viewModel.boxedReplies.isEmpty) {
        return []
      }
      return viewModel.boxedReplies
    case .media:
      if !hasAttemptedLoadMedia || (viewModel.isLoading && viewModel.boxedPostsWithMedia.isEmpty) {
        return []
      }
      return viewModel.boxedPostsWithMedia
    case .labelerInfo, .more:
      return []
    default:
      return []
    }
  }

  private var currentHasMore: Bool {
    switch viewModel.selectedProfileTab {
    case .posts: viewModel.hasMorePosts
    case .replies: viewModel.hasMoreReplies
    case .media: viewModel.hasMoreMedia
    default: false
    }
  }

  private var currentIsLoadingMore: Bool {
    viewModel.isLoadingMore(for: viewModel.selectedProfileTab)
  }

  private var currentFooterState: PostListFooterState {
    ProfilePostsTabLoading.footerState(
      hasMore: currentHasMore, isLoadingMore: currentIsLoadingMore, listIsEmpty: currentListIsEmpty
    )
  }

  /// Whether the open tab has no rows yet. Checked without building `currentBoxedPosts`,
  /// which copies the array.
  private var currentListIsEmpty: Bool {
    switch viewModel.selectedProfileTab {
    case .posts: viewModel.boxedPosts.isEmpty && viewModel.pinnedPost == nil
    case .replies: viewModel.boxedReplies.isEmpty
    case .media: viewModel.boxedPostsWithMedia.isEmpty
    default: true
    }
  }

  private var currentLoadMoreAction: (@MainActor () async -> Void)? {
    switch viewModel.selectedProfileTab {
    case .posts: { await viewModel.loadMorePosts() }
    case .replies: { await viewModel.loadMoreReplies() }
    case .media: { await viewModel.loadMoreMediaPosts() }
    default: nil
    }
  }

  @ViewBuilder
  private var profileHeaderView: some View {
    VStack(spacing: 0) {
      ProfileBannerHeader(
        bannerURL: profile.banner.flatMap { URL(string: $0.uriString()) },
        did: profile.did.didString(),
        labels: profile.labels
      )
      .frame(maxWidth: contentMaxWidth, alignment: .center)
      .frame(maxWidth: .infinity, alignment: .center)

      ProfileHeader(
        profile: profile,
        viewModel: viewModel,
        appState: appState,
        isEditingProfile: $isEditingProfile,
        path: $navigationPath,
        screenWidth: contentMaxWidth,
        hideAvatar: false,
        requestUnblock: requestUnblock,
        onSuggestedFollowsLoaded: { loaded in
          inlineSuggestedFollows = loaded
          },
          onSelectPostsTab: {
            viewModel.selectedProfileTab = .posts
            onTabChange(.posts)
            scrollToPinnedHeaderRequestID += 1
        }
      )
        .padding(.horizontal, Space.screenMargin)
      .frame(maxWidth: contentMaxWidth, alignment: .center)
      .frame(maxWidth: .infinity, alignment: .center)

      ProfileBlockRelationshipView(
        viewer: profile.viewer,
        navigationPath: $navigationPath,
        requestUnblock: requestUnblock
      )
        .padding(.horizontal, Space.screenMargin)
        .padding(.top, Space.sm)
      .frame(maxWidth: contentMaxWidth, alignment: .center)
      .frame(maxWidth: .infinity, alignment: .center)

      if !viewModel.isCurrentUser && !viewModel.knownFollowers.isEmpty {
        FollowedByView(
          knownFollowers: viewModel.knownFollowers,
          knownFollowersTotal: max(profile.viewer?.knownFollowers?.count ?? 0, viewModel.knownFollowers.count),
          totalFollowersCount: profile.followersCount ?? 0,
          profileDID: profile.did.didString(),
          path: $navigationPath
        )
        .padding(.horizontal, Space.screenMargin)
        .frame(maxWidth: contentMaxWidth, alignment: .center)
        .frame(maxWidth: .infinity, alignment: .center)
      }

      if !viewModel.isCurrentUser && !inlineSuggestedFollows.isEmpty {
        InlineSuggestedFollowsCard(
          actorHandle: profile.handle.description,
          suggestions: inlineSuggestedFollows,
          path: $navigationPath,
          onSeeAll: { showingAllSuggestedFollows = true },
          onDismiss: { inlineSuggestedFollows = [] }
        )
        .padding(.horizontal, Space.screenMargin)
        .padding(.top, Space.sm)
        .frame(maxWidth: contentMaxWidth, alignment: .center)
        .frame(maxWidth: .infinity, alignment: .center)
      }
    }
    // Separates the info block (bio, counts, "Followed by") from the tab picker,
    // whose own top inset adds `Space.sm` for `Space.md` in all.
    .padding(.bottom, Space.xs)
    .frame(maxWidth: .infinity, alignment: .center)
    .environment(headerGeometry)
  }

  /// Under the profile information, and pinned below the navigation bar once scrolled up to it.
  @ViewBuilder
  private var profileTabPicker: some View {
    @Bindable var viewModel = viewModel

    // Tabs load from `iosBody`'s onChange, not from the picker.
    ProfileTabSelector(
      path: $navigationPath,
      selectedTab: $viewModel.selectedProfileTab,
      isLabeler: viewModel.isLabeler
    )
    .padding(.top, Space.sm)
    .padding(.bottom, Space.sm)
    .padding(.horizontal, Space.screenMargin)
    .frame(maxWidth: contentMaxWidth, alignment: .center)
    .frame(maxWidth: .infinity, alignment: .center)
  }

  @ViewBuilder
  private var tabContent: some View {
    switch viewModel.selectedProfileTab {
    case .labelerInfo:
      if let labelerDetails = viewModel.labelerDetails {
        LabelerInfoTab(labelerDetails: labelerDetails)
          .frame(maxWidth: contentMaxWidth, alignment: .center)
          .frame(maxWidth: .infinity, alignment: .center)
      } else {
        ProgressView("Loading…")
          .frame(maxWidth: .infinity, minHeight: 100)
          .padding()
      }
    case .more:
      MoreView(viewModel: viewModel, path: $navigationPath)
        .frame(maxWidth: contentMaxWidth, alignment: .center)
        .frame(maxWidth: .infinity, alignment: .center)
    case .posts:
      if ProfilePostsTabLoading.showsSpinner(
        hasAttempted: hasAttemptedLoadPosts, isLoading: viewModel.isLoading,
        isLoadingMore: viewModel.isLoadingMore(for: .posts), postsEmpty: viewModel.boxedPosts.isEmpty,
        hasPinned: viewModel.pinnedPost != nil
      ) {
        ProgressView("Loading…")
          .frame(maxWidth: .infinity, minHeight: 100)
          .padding()
          .frame(maxWidth: contentMaxWidth, alignment: .center)
          .frame(maxWidth: .infinity, alignment: .center)
      } else if viewModel.boxedPosts.isEmpty && viewModel.pinnedPost == nil {
        ProfileEmptyStateView(
          kind: .posts,
          isCurrentUser: viewModel.isCurrentUser
        )
          .padding(.top, Space.x4l)
        .frame(maxWidth: contentMaxWidth, alignment: .center)
        .frame(maxWidth: .infinity, alignment: .center)
      }
    case .replies:
      if !hasAttemptedLoadReplies || (viewModel.isLoading && viewModel.boxedReplies.isEmpty) {
        ProgressView("Loading…")
          .frame(maxWidth: .infinity, minHeight: 100)
          .padding()
          .frame(maxWidth: contentMaxWidth, alignment: .center)
          .frame(maxWidth: .infinity, alignment: .center)
      } else if viewModel.boxedReplies.isEmpty && viewModel.hasMoreReplies {
          VStack(spacing: Space.md) {
          if viewModel.isLoadingMore(for: .replies) {
            ProgressView()
          } else {
            Text("No recent posts here yet.")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(.secondary)
            Button("Load More") {
              Task { await viewModel.loadMoreReplies() }
            }
            .buttonStyle(.catbird(.tonal, size: .sm))
          }
        }
        .frame(maxWidth: .infinity, minHeight: 160)
          .padding(.top, Space.xxl)
        .frame(maxWidth: contentMaxWidth, alignment: .center)
        .frame(maxWidth: .infinity, alignment: .center)
      } else if viewModel.boxedReplies.isEmpty {
        ProfileEmptyStateView(
          kind: .replies,
          isCurrentUser: viewModel.isCurrentUser
        )
          .padding(.top, Space.x4l)
        .frame(maxWidth: contentMaxWidth, alignment: .center)
        .frame(maxWidth: .infinity, alignment: .center)
      }
    case .media:
      if !hasAttemptedLoadMedia || (viewModel.isLoading && viewModel.boxedPostsWithMedia.isEmpty) {
        ProgressView("Loading…")
          .frame(maxWidth: .infinity, minHeight: 100)
          .padding()
          .frame(maxWidth: contentMaxWidth, alignment: .center)
          .frame(maxWidth: .infinity, alignment: .center)
      } else if viewModel.boxedPostsWithMedia.isEmpty && viewModel.hasMoreMedia {
          VStack(spacing: Space.md) {
          if viewModel.isLoadingMore(for: .media) {
            ProgressView()
          } else {
            Text("No recent posts here yet.")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(.secondary)
            Button("Load More") {
              Task { await viewModel.loadMoreMediaPosts() }
            }
            .buttonStyle(.catbird(.tonal, size: .sm))
          }
        }
        .frame(maxWidth: .infinity, minHeight: 160)
          .padding(.top, Space.xxl)
        .frame(maxWidth: contentMaxWidth, alignment: .center)
        .frame(maxWidth: .infinity, alignment: .center)
      } else if viewModel.boxedPostsWithMedia.isEmpty {
        ProfileEmptyStateView(
          kind: .media,
          isCurrentUser: viewModel.isCurrentUser
        )
          .padding(.top, Space.x4l)
        .frame(maxWidth: contentMaxWidth, alignment: .center)
        .frame(maxWidth: .infinity, alignment: .center)
      }
    default:
      EmptyView()
    }
  }

  @ViewBuilder
  private func postRowView(boxedPost: EquatableBox<AppBskyFeedDefs.FeedViewPost>) -> some View {
    VStack(spacing: 0) {
      EnhancedFeedPost(
        boxedPost: boxedPost,
        id: boxedPost.value.id,
        path: $navigationPath
      )
      // Uses `.catbirdMeasure(.feed)` directly instead of `contentMaxWidth`: the list keeps a
      // row as built until its post changes, while `contentMaxWidth` follows a GeometryReader
      // that mid-rotation briefly measures a narrower screen. `.catbirdMeasure(.feed)` tracks
      // FontManager and horizontalSizeClass live inside the cell without GeometryReader jitter.
      .catbirdMeasure(.feed)

        CatbirdHairline(extent: .fullWidth)
          .padding(.top, Space.sm)
    }
    // Ends ProfileOpen at the first row, the pinned post included (it is row 0).
    .onAppear { viewModel.markFirstPostVisible() }
  }
  #endif

  // MARK: - macOS Implementation

  #if os(macOS)
  private var macOSBody: some View {
    ZStack {
        ScrollViewReader { scrollProxy in
          ScrollView {
            VStack(spacing: 0) {
              ProfileBannerHeader(
                bannerURL: profile.banner.flatMap { URL(string: $0.uriString()) },
                did: profile.did.didString(),
                labels: profile.labels
              )
              .frame(maxWidth: contentMaxWidth, alignment: .center)
              .frame(maxWidth: .infinity, alignment: .center)

              UnifiedProfileDetailsView(
                profile: profile,
                viewModel: viewModel,
                appState: appState,
                contentMaxWidth: contentMaxWidth,
                hasAttemptedLoadPosts: hasAttemptedLoadPosts,
                hasAttemptedLoadReplies: hasAttemptedLoadReplies,
                hasAttemptedLoadMedia: hasAttemptedLoadMedia,
                isEditingProfile: $isEditingProfile,
                navigationPath: $navigationPath,
                onTabChange: onTabChange,
                requestUnblock: requestUnblock,
                inlineSuggestedFollows: $inlineSuggestedFollows,
                onShowAllSuggestedFollows: { showingAllSuggestedFollows = true },
                onSelectPostsTab: {
                  if viewModel.selectedProfileTab != .posts {
                    viewModel.selectedProfileTab = .posts
                    onTabChange(.posts)
                  }
                  Motion.withAnimation(.enter, reduceMotion: reduceMotion) {
                    scrollProxy.scrollTo("profile.feedHeader", anchor: .top)
                  }
                }
              )
            }
            .frame(maxWidth: .infinity, alignment: .center)
          }
          .flexibleHeaderScrollView()
          .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top > Self.bannerHeight
          } action: { _, isPast in
            onHeaderScrolledPastChange(isPast)
        }
        .modifier(MacOSRefreshAction(refresh: refreshAllContent))
          .ignoresSafeArea(edges: .top)
          .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
        }
    }
    .entityContext(
      EntityIdentifier(
        for: ProfileEntity.self,
        identifier: profile.did.didString()
      )
    )
  }
  #endif
}

struct ProfileBlockRelationshipView: View {
  let viewer: AppBskyActorDefs.ViewerState?
  @Binding var navigationPath: CatbirdNavigationPath
  let requestUnblock: @MainActor () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    let relationship = BlockRelationship(viewer: viewer)
    if relationship.direction != .unknown {
      VStack(alignment: .leading, spacing: Space.sm) {
        Text(relationship.statusText)
          .appFont(AppTextRole.subheadline)
          .fontWeight(.medium)
        HStack(spacing: Space.lg) {
          if relationship.canUnblockDirectly {
            Button {
              requestUnblock()
            } label: {
              Text("Unblock", comment: "Action button on the profile block banner to unblock this account.")
            }
            .appFont(AppTextRole.callout)
          }
          if let listRef = relationship.listRef {
            Button {
              navigationPath.append(NavigationDestination.list(listRef.uri))
            } label: {
              Text("View List", comment: "Action button on the profile block banner to view the moderation list blocking this account.")
            }
            .appFont(AppTextRole.callout)
          }
        }
      }
      .padding(Space.md)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(theme.surface(.grouped))
      .catbirdClip(.md)
      .accessibilityElement(children: .contain)
    }
  }
}

#if os(macOS)
private struct UnifiedProfileDetailsView: View {
  let profile: AppBskyActorDefs.ProfileViewDetailed
  let viewModel: ProfileViewModel
  let appState: AppState
  let contentMaxWidth: CGFloat
  let hasAttemptedLoadPosts: Bool
  let hasAttemptedLoadReplies: Bool
  let hasAttemptedLoadMedia: Bool
  @Binding var isEditingProfile: Bool
    @Binding var navigationPath: CatbirdNavigationPath
  let onTabChange: @MainActor (ProfileTab) -> Void
  let requestUnblock: @MainActor () -> Void
  @Binding var inlineSuggestedFollows: [AppBskyActorDefs.ProfileView]
  let onShowAllSuggestedFollows: @MainActor () -> Void
    let onSelectPostsTab: @MainActor () -> Void

  var body: some View {
    @Bindable var viewModel = viewModel

    VStack(spacing: 0) {
      ProfileHeader(
        profile: profile,
        viewModel: viewModel,
        appState: appState,
        isEditingProfile: $isEditingProfile,
        path: $navigationPath,
        screenWidth: contentMaxWidth,
        hideAvatar: false,
        requestUnblock: requestUnblock,
        onSuggestedFollowsLoaded: { loaded in
          inlineSuggestedFollows = loaded
          },
          onSelectPostsTab: onSelectPostsTab
      )
        .padding(.horizontal, Space.screenMargin)
      .frame(maxWidth: contentMaxWidth, alignment: .center)
      .frame(maxWidth: .infinity, alignment: .center)

      ProfileBlockRelationshipView(
        viewer: profile.viewer,
        navigationPath: $navigationPath,
        requestUnblock: requestUnblock
      )
        .padding(.horizontal, Space.screenMargin)
        .padding(.top, Space.sm)
      .frame(maxWidth: contentMaxWidth, alignment: .center)
      .frame(maxWidth: .infinity, alignment: .center)

      if !viewModel.isCurrentUser && !viewModel.knownFollowers.isEmpty {
        FollowedByView(
          knownFollowers: viewModel.knownFollowers,
          knownFollowersTotal: max(profile.viewer?.knownFollowers?.count ?? 0, viewModel.knownFollowers.count),
          totalFollowersCount: profile.followersCount ?? 0,
          profileDID: profile.did.didString(),
          path: $navigationPath
        )
        .padding(.horizontal, Space.screenMargin)
        .frame(maxWidth: contentMaxWidth, alignment: .center)
        .frame(maxWidth: .infinity, alignment: .center)
      }

      if !viewModel.isCurrentUser && !inlineSuggestedFollows.isEmpty {
        InlineSuggestedFollowsCard(
          actorHandle: profile.handle.description,
          suggestions: inlineSuggestedFollows,
          path: $navigationPath,
          onSeeAll: onShowAllSuggestedFollows,
          onDismiss: { inlineSuggestedFollows = [] }
        )
        .padding(.horizontal, Space.screenMargin)
        .padding(.top, Space.sm)
        .frame(maxWidth: contentMaxWidth, alignment: .center)
        .frame(maxWidth: .infinity, alignment: .center)
      }

      ProfileTabSelector(
        path: $navigationPath,
        selectedTab: $viewModel.selectedProfileTab,
        onTabChange: onTabChange,
        isLabeler: viewModel.isLabeler
      )
        .id("profile.feedHeader")
      // Same `Space.md` gap above the tabs as the scrolling header layout.
      .padding(.top, Space.md)
      .padding(.horizontal, Space.screenMargin)
      .frame(maxWidth: contentMaxWidth, alignment: .center)
      .frame(maxWidth: .infinity, alignment: .center)

      ProfileCurrentTabView(
        viewModel: viewModel,
        contentMaxWidth: contentMaxWidth,
        hasAttemptedLoadPosts: hasAttemptedLoadPosts,
        hasAttemptedLoadReplies: hasAttemptedLoadReplies,
        hasAttemptedLoadMedia: hasAttemptedLoadMedia,
        navigationPath: $navigationPath
      )
      .environment(\.moderationListFilterExemptDID, profile.did.didString())

      Spacer(minLength: 200)
    }
  }
}

private struct ProfileCurrentTabView: View {
  let viewModel: ProfileViewModel
  let contentMaxWidth: CGFloat
  let hasAttemptedLoadPosts: Bool
  let hasAttemptedLoadReplies: Bool
  let hasAttemptedLoadMedia: Bool
    @Binding var navigationPath: CatbirdNavigationPath

  var body: some View {
    switch viewModel.selectedProfileTab {
    case .labelerInfo:
      if let labelerDetails = viewModel.labelerDetails {
        LabelerInfoTab(labelerDetails: labelerDetails)
          .frame(maxWidth: contentMaxWidth, alignment: .center)
          .frame(maxWidth: .infinity, alignment: .center)
      } else {
        ProgressView("Loading…")
          .frame(maxWidth: .infinity, minHeight: 100)
          .padding()
      }
    case .posts:
      ProfilePostsTabView(
        viewModel: viewModel,
        contentMaxWidth: contentMaxWidth,
        hasAttemptedLoad: hasAttemptedLoadPosts,
        navigationPath: $navigationPath
      )
    case .replies:
      ProfileFeedTabView(
        viewModel: viewModel,
        posts: viewModel.boxedReplies,
        emptyKind: .replies,
        isLoadingMore: viewModel.isLoadingMore(for: .replies),
        hasAttemptedLoad: hasAttemptedLoadReplies,
        hasMore: viewModel.hasMoreReplies,
        loadAction: viewModel.loadMoreReplies,
        contentMaxWidth: contentMaxWidth,
        navigationPath: $navigationPath
      )
    case .media:
      ProfileFeedTabView(
        viewModel: viewModel,
        posts: viewModel.boxedPostsWithMedia,
        emptyKind: .media,
        isLoadingMore: viewModel.isLoadingMore(for: .media),
        hasAttemptedLoad: hasAttemptedLoadMedia,
        hasMore: viewModel.hasMoreMedia,
        loadAction: viewModel.loadMoreMediaPosts,
        contentMaxWidth: contentMaxWidth,
        navigationPath: $navigationPath
      )
    case .more:
      MoreView(viewModel: viewModel, path: $navigationPath)
    default:
      EmptyView()
    }
  }
}

private struct ProfilePostsTabView: View {
  let viewModel: ProfileViewModel
  let contentMaxWidth: CGFloat
  let hasAttemptedLoad: Bool
    @Binding var navigationPath: CatbirdNavigationPath

  var body: some View {
    LazyVStack(spacing: 0) {
      if ProfilePostsTabLoading.showsSpinner(
        hasAttempted: hasAttemptedLoad, isLoading: viewModel.isLoading,
        isLoadingMore: viewModel.isLoadingMore(for: .posts), postsEmpty: viewModel.boxedPosts.isEmpty,
        hasPinned: viewModel.pinnedPost != nil
      ) {
        ProgressView("Loading…")
          .frame(maxWidth: .infinity, minHeight: 100)
          .padding()
          .frame(maxWidth: contentMaxWidth, alignment: .center)
          .frame(maxWidth: .infinity, alignment: .center)
      } else if viewModel.boxedPosts.isEmpty && viewModel.pinnedPost == nil {
        ProfileEmptyStateView(
          kind: .posts,
          isCurrentUser: viewModel.isCurrentUser
        )
          .padding(.top, Space.x4l)
        .frame(maxWidth: contentMaxWidth, alignment: .center)
        .frame(maxWidth: .infinity, alignment: .center)
      } else {
        if let pinnedPost = viewModel.pinnedPost {
          VStack(spacing: 0) {
            EnhancedFeedPost(
              boxedPost: pinnedPost,
              path: $navigationPath
            )
            .frame(maxWidth: contentMaxWidth, alignment: .center)
            .frame(maxWidth: .infinity, alignment: .center)

              CatbirdHairline(extent: .fullWidth)
                .padding(.top, Space.sm)
          }
          .onAppear { viewModel.markFirstPostVisible() }
        }

        ProfileBoxedPostsList(
          posts: viewModel.boxedPosts,
          contentMaxWidth: contentMaxWidth,
          isLoadingMore: viewModel.isLoadingMore(for: .posts),
          hasMore: viewModel.hasMorePosts,
          loadMore: viewModel.loadMorePosts,
          path: $navigationPath,
          onRowAppear: viewModel.markFirstPostVisible
        )
      }
    }
  }
}

private struct ProfileFeedTabView: View {
  let viewModel: ProfileViewModel
  let posts: [EquatableBox<AppBskyFeedDefs.FeedViewPost>]
  let emptyKind: ProfileEmptyStateKind
  let isLoadingMore: Bool
  let hasAttemptedLoad: Bool
  let hasMore: Bool
  let loadAction: @MainActor () async -> Void
  let contentMaxWidth: CGFloat
    @Binding var navigationPath: CatbirdNavigationPath

  var body: some View {
    LazyVStack(spacing: 0) {
      if !hasAttemptedLoad || (viewModel.isLoading && posts.isEmpty) {
        ProgressView("Loading…")
          .frame(maxWidth: .infinity, minHeight: 100)
          .padding()
          .frame(maxWidth: contentMaxWidth, alignment: .center)
          .frame(maxWidth: .infinity, alignment: .center)
      } else if posts.isEmpty && hasMore {
          VStack(spacing: Space.md) {
          if isLoadingMore {
            ProgressView()
          } else {
            Text("No recent posts here yet.")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(.secondary)
            Button("Load More") {
              Task { await loadAction() }
            }
            .buttonStyle(.catbird(.tonal, size: .sm))
          }
        }
        .frame(maxWidth: .infinity, minHeight: 160)
          .padding(.top, Space.xxl)
        .frame(maxWidth: contentMaxWidth, alignment: .center)
        .frame(maxWidth: .infinity, alignment: .center)
      } else if posts.isEmpty {
        ProfileEmptyStateView(
          kind: emptyKind,
          isCurrentUser: viewModel.isCurrentUser
        )
          .padding(.top, Space.x4l)
        .frame(maxWidth: contentMaxWidth, alignment: .center)
        .frame(maxWidth: .infinity, alignment: .center)
      } else {
        ProfileBoxedPostsList(
          posts: posts,
          contentMaxWidth: contentMaxWidth,
          isLoadingMore: isLoadingMore,
          hasMore: hasMore,
          loadMore: loadAction,
          path: $navigationPath,
          onRowAppear: viewModel.markFirstPostVisible
        )
      }
    }
  }
}
#endif

struct ProfileBoxedPostsList: View {
  let posts: [EquatableBox<AppBskyFeedDefs.FeedViewPost>]
  let contentMaxWidth: CGFloat
  let isLoadingMore: Bool
  let hasMore: Bool
  let loadMore: @MainActor () async -> Void
  @Binding var path: CatbirdNavigationPath
  /// Called as each row appears; the macOS profile ends its ProfileOpen signpost on the first.
  var onRowAppear: @MainActor () -> Void = {}

  var body: some View {
    let lastPostID = posts.last?.value.id
    Group {
      ForEach(posts, id: \.value.id) { boxedPost in
        VStack(spacing: 0) {
          EnhancedFeedPost(
            boxedPost: boxedPost,
            id: boxedPost.value.id,
            path: $path
          )
          .frame(maxWidth: contentMaxWidth, alignment: .center)
          .frame(maxWidth: .infinity, alignment: .center)

          CatbirdHairline(extent: .fullWidth)
            .padding(.top, Space.sm)
        }
        .contentShape(Rectangle())
        .onAppear {
          onRowAppear()
          if hasMore && boxedPost.value.id == lastPostID && !isLoadingMore {
            Task { await loadMore() }
          }
        }
      }

      if isLoadingMore && hasMore {
        ProgressView()
          .padding()
          .frame(maxWidth: contentMaxWidth, alignment: .center)
          .frame(maxWidth: .infinity, alignment: .center)
      }
    }
  }
}

enum ProfileEmptyStateKind {
  case posts
  case replies
  case media

  var icon: String {
    switch self {
    case .posts: "text.bubble"
    case .replies: "arrowshape.turn.up.left"
    case .media: "photo.on.rectangle"
    }
  }

  var title: LocalizedStringResource {
    switch self {
    case .posts:
      LocalizedStringResource("No Posts", comment: "Empty state heading on a profile's Posts tab.")
    case .replies:
      LocalizedStringResource("No Replies", comment: "Empty state heading on a profile's Replies tab.")
    case .media:
      LocalizedStringResource("No Media Posts", comment: "Empty state heading on a profile's Media tab.")
    }
  }

  func message(isCurrentUser: Bool) -> LocalizedStringResource {
    switch (self, isCurrentUser) {
    case (.posts, true):
      LocalizedStringResource("Share your thoughts! Your posts will appear here.", comment: "Empty state prompt on the signed-in user's own Posts tab.")
    case (.posts, false):
      LocalizedStringResource("This account hasn’t posted yet.", comment: "Empty state message on another user's Posts tab.")
    case (.replies, true):
      LocalizedStringResource("Join conversations by replying to posts.", comment: "Empty state prompt on the signed-in user's own Replies tab.")
    case (.replies, false):
      LocalizedStringResource("This account hasn’t replied to anyone yet.", comment: "Empty state message on another user's Replies tab.")
    case (.media, true):
      LocalizedStringResource("Share photos and videos to see them here.", comment: "Empty state prompt on the signed-in user's own Media tab.")
    case (.media, false):
      LocalizedStringResource("This account hasn’t shared photos or videos yet.", comment: "Empty state message on another user's Media tab.")
    }
  }
}

struct ProfileEmptyStateView: View {
  let kind: ProfileEmptyStateKind
  let isCurrentUser: Bool

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(spacing: Space.xl) {
      Spacer()

      Image(systemName: kind.icon)
        .appFont(size: 56)
        .foregroundStyle(theme.text(.tertiary))
        .catbirdSymbolPulse()

      VStack(spacing: Space.sm) {
        Text(kind.title)
          .appFont(AppTextRole.title2)
          .fontWeight(.semibold)
          .foregroundStyle(.primary)

        Text(kind.message(isCurrentUser: isCurrentUser))
          .appFont(AppTextRole.body)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .padding(.horizontal, Space.x3l)
      }

      Spacer()
    }
    .frame(maxWidth: .infinity, minHeight: 280)
    .background(Color.clear)
  }
}

/// Inline dismissible "Similar accounts" card shown beneath FollowedByView after following
/// an account, replacing the disruptive auto-modal ContextualSuggestedFollowsSheet.
struct InlineSuggestedFollowsCard: View {
  @Environment(\.catbirdTheme) private var theme
  @ScaledMetric(relativeTo: .caption) private var scaledColumnWidth: CGFloat = 156

  let actorHandle: String
  let suggestions: [AppBskyActorDefs.ProfileView]
  @Binding var path: CatbirdNavigationPath
  let onSeeAll: () -> Void
  let onDismiss: () -> Void

  private var columnWidth: CGFloat {
    min(max(scaledColumnWidth, 156), 220)
  }

  static func normalizedBio(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let collapsed = raw
      .components(separatedBy: .whitespacesAndNewlines)
      .filter { !$0.isEmpty }
      .joined(separator: " ")
    return collapsed.isEmpty ? nil : collapsed
  }

  static func displayTitle(for suggestion: AppBskyActorDefs.ProfileView) -> String {
    if let displayName = suggestion.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
       !displayName.isEmpty {
      return displayName
    }
    return suggestion.handle.description
  }

  var body: some View {
    let displayedSuggestions = Array(suggestions.prefix(8))
    let hasAnyBio = displayedSuggestions.contains { Self.normalizedBio($0.description) != nil }
    let lastDID = displayedSuggestions.last?.did

    VStack(alignment: .leading, spacing: 0) {
      headerRow

      CatbirdHairline(extent: .fullWidth)

      ScrollView(.horizontal) {
        HStack(alignment: .top, spacing: 0) {
          ForEach(displayedSuggestions, id: \.did) { suggestion in
            profileColumn(suggestion, hasAnyBio: hasAnyBio)
              .overlay(alignment: .trailing) {
                if suggestion.did != lastDID {
                  CatbirdHairline(axis: .vertical)
                }
              }
          }
        }
        .fixedSize(horizontal: false, vertical: true)
      }
      .scrollIndicators(.hidden)
    }
    .catbirdCard(theme.isDark ? .panel : .embed, radius: .lg)
  }

  private var headerRow: some View {
    HStack(spacing: 0) {
      Text(
        "Similar to @\(actorHandle)",
        comment: "Header for inline suggested follows card after following an account — %1$@ is the handle (without @)."
      )
      .appFont(AppTextRole.footnote.weight(.semibold))
      .foregroundStyle(theme.text(.secondary))
      .lineLimit(1)

      Spacer(minLength: Space.xs)

      if suggestions.count > 4 {
        Button(action: onSeeAll) {
          Text("See All")
            .appFont(AppTextRole.footnote.weight(.semibold))
            .foregroundStyle(theme.accentText)
            .padding(.horizontal, Space.sm)
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }

      CatbirdIconButton(
        systemImage: "xmark",
        label: Text("Dismiss similar accounts", comment: "Accessibility label to dismiss the inline similar accounts card."),
        kind: .quiet,
        size: .sm,
        action: onDismiss
      )
    }
    .padding(.leading, Space.lg)
  }

  private func profileColumn(_ suggestion: AppBskyActorDefs.ProfileView, hasAnyBio: Bool) -> some View {
    let bio = Self.normalizedBio(suggestion.description)

    return VStack(spacing: Space.xs) {
      Button {
        path.append(NavigationDestination.profile(suggestion.did.didString()))
      } label: {
        VStack(spacing: Space.sm) {
          AsyncProfileImage(
            url: URL(string: suggestion.avatar?.uriString() ?? ""),
            displayName: suggestion.displayName,
            handle: suggestion.handle.description,
            size: AvatarSize.lg,
            did: suggestion.did.didString(),
            labels: suggestion.labels
          )

          VStack(spacing: Space.xs) {
            VStack(spacing: Space.hairline) {
              Text(verbatim: Self.displayTitle(for: suggestion))
                .appFont(AppTextRole.caption.weight(.semibold))
                .foregroundStyle(theme.text(.primary))
                .lineLimit(1)

              Text(verbatim: "@\(suggestion.handle)")
                .appFont(AppTextRole.caption2)
                .foregroundStyle(theme.text(.secondary))
                .lineLimit(1)
            }

            if hasAnyBio {
              Text(verbatim: bio ?? " ")
                .appFont(AppTextRole.caption2)
                .foregroundStyle(theme.text(.secondary))
                .multilineTextAlignment(.center)
                .lineLimit(2, reservesSpace: true)
                .frame(maxWidth: .infinity)
                .opacity(bio == nil ? 0 : 1)
                .accessibilityHidden(bio == nil)
            }
          }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      Spacer(minLength: 0)

      EnhancedFollowButton(profile: suggestion)
    }
    .padding(.horizontal, Space.md)
    .padding(.top, Space.md)
    .padding(.bottom, Space.sm)
    .frame(width: columnWidth)
    .frame(maxHeight: .infinity, alignment: .top)
  }
}

#if os(iOS)
/// Tracks the last reported banner-scroll threshold without triggering SwiftUI view updates.
@MainActor
private final class ScrollThresholdTracker {
  var lastReportedScrolledPast: Bool?
}
#endif
