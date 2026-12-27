#if os(iOS)
  import Petrel
  import SwiftUI

  // MARK: - SwiftUI Slot Views

  struct ProfileHeaderSlotView: View {
    let profile: AppBskyActorDefs.ProfileViewDetailed
    let viewModel: ProfileViewModel
    let appState: AppState
    let bridgeState: ProfileUIKitBridgeState
    let headerGeometry: FlexibleHeaderGeometry
    @Binding var navigationPath: CatbirdNavigationPath
    let onEditProfile: @MainActor () -> Void
    let onRequestUnblock: @MainActor () -> Void
    let onShowAllSuggestedFollows: @MainActor () -> Void
    let onSelectPostsTab: @MainActor () -> Void

    var body: some View {
      let maxWidth = bridgeState.contentMaxWidth > 0 ? bridgeState.contentMaxWidth : .infinity
      let isEditingBinding = Binding<Bool>(
        get: { bridgeState.isEditingProfile },
        set: { newValue in
          if newValue { onEditProfile() }
        }
      )

      VStack(spacing: 0) {
        ProfileBannerHeader(
          bannerURL: profile.banner.flatMap { URL(string: $0.uriString()) },
          did: profile.did.didString(),
          labels: profile.labels
        )
        .frame(maxWidth: maxWidth, alignment: .center)
        .frame(maxWidth: .infinity, alignment: .center)

        ProfileHeader(
          profile: profile,
          viewModel: viewModel,
          appState: appState,
          isEditingProfile: isEditingBinding,
          path: $navigationPath,
          screenWidth: bridgeState.contentMaxWidth,
          hideAvatar: false,
          requestUnblock: onRequestUnblock,
          onSuggestedFollowsLoaded: { loaded in
            bridgeState.inlineSuggestedFollows = loaded
          },
          onSelectPostsTab: onSelectPostsTab
        )
        .padding(.horizontal, Space.screenMargin)
        .frame(maxWidth: maxWidth, alignment: .center)
        .frame(maxWidth: .infinity, alignment: .center)

        ProfileBlockRelationshipView(
          viewer: profile.viewer,
          navigationPath: $navigationPath,
          requestUnblock: onRequestUnblock
        )
        .padding(.horizontal, Space.screenMargin)
        .padding(.top, Space.sm)
        .frame(maxWidth: maxWidth, alignment: .center)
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
          .frame(maxWidth: maxWidth, alignment: .center)
          .frame(maxWidth: .infinity, alignment: .center)
        }

        if !viewModel.isCurrentUser && !bridgeState.inlineSuggestedFollows.isEmpty {
          InlineSuggestedFollowsCard(
            actorHandle: profile.handle.description,
            suggestions: bridgeState.inlineSuggestedFollows,
            path: $navigationPath,
            onSeeAll: onShowAllSuggestedFollows,
            onDismiss: { bridgeState.inlineSuggestedFollows = [] }
          )
          .padding(.horizontal, Space.screenMargin)
          .padding(.top, Space.sm)
          .frame(maxWidth: maxWidth, alignment: .center)
          .frame(maxWidth: .infinity, alignment: .center)
        }
      }
      .padding(.bottom, Space.xs)
      .frame(maxWidth: .infinity, alignment: .center)
      .environment(headerGeometry)
    }
  }

  struct ProfileTabPickerSlotView: View {
    @Bindable var viewModel: ProfileViewModel
    let bridgeState: ProfileUIKitBridgeState
    @Binding var navigationPath: CatbirdNavigationPath

    var body: some View {
      let maxWidth = bridgeState.contentMaxWidth > 0 ? bridgeState.contentMaxWidth : .infinity
      ProfileTabSelector(
        path: $navigationPath,
        selectedTab: $viewModel.selectedProfileTab,
        isLabeler: viewModel.isLabeler
      )
      .padding(.top, Space.sm)
      .padding(.bottom, Space.sm)
      .padding(.horizontal, Space.screenMargin)
      .frame(maxWidth: maxWidth, alignment: .center)
      .frame(maxWidth: .infinity, alignment: .center)
    }
  }

  struct ProfileEmptySlotView: View {
    let viewModel: ProfileViewModel
    let bridgeState: ProfileUIKitBridgeState
    @Binding var navigationPath: CatbirdNavigationPath

    var body: some View {
      let maxWidth = bridgeState.contentMaxWidth > 0 ? bridgeState.contentMaxWidth : .infinity
      Group {
        switch viewModel.selectedProfileTab {
        case .labelerInfo:
          if let labelerDetails = viewModel.labelerDetails {
            LabelerInfoTab(labelerDetails: labelerDetails)
              .frame(maxWidth: maxWidth, alignment: .center)
              .frame(maxWidth: .infinity, alignment: .center)
          } else {
            ProgressView("Loading…")
              .frame(maxWidth: .infinity, minHeight: 100)
              .padding(Space.lg)
          }
        case .more:
          MoreView(viewModel: viewModel, path: $navigationPath)
            .frame(maxWidth: maxWidth, alignment: .center)
            .frame(maxWidth: .infinity, alignment: .center)
        case .posts:
          if ProfilePostsTabLoading.showsSpinner(
            hasAttempted: bridgeState.hasAttemptedLoadPosts,
            isLoading: viewModel.isLoading,
            isLoadingMore: viewModel.isLoadingMore(for: .posts),
            postsEmpty: viewModel.boxedPosts.isEmpty,
            hasPinned: viewModel.pinnedPost != nil
          ) {
            ProgressView("Loading…")
              .frame(maxWidth: .infinity, minHeight: 100)
              .padding(Space.lg)
              .frame(maxWidth: maxWidth, alignment: .center)
              .frame(maxWidth: .infinity, alignment: .center)
          } else if viewModel.boxedPosts.isEmpty && viewModel.pinnedPost == nil {
            ProfileEmptyStateView(kind: .posts, isCurrentUser: viewModel.isCurrentUser)
              .padding(.top, Space.x4l)
              .frame(maxWidth: maxWidth, alignment: .center)
              .frame(maxWidth: .infinity, alignment: .center)
          }
        case .replies:
          if !bridgeState.hasAttemptedLoadReplies || (viewModel.isLoading && viewModel.boxedReplies.isEmpty) {
            ProgressView("Loading…")
              .frame(maxWidth: .infinity, minHeight: 100)
              .padding(Space.lg)
              .frame(maxWidth: maxWidth, alignment: .center)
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
            .frame(maxWidth: maxWidth, alignment: .center)
            .frame(maxWidth: .infinity, alignment: .center)
          } else if viewModel.boxedReplies.isEmpty {
            ProfileEmptyStateView(kind: .replies, isCurrentUser: viewModel.isCurrentUser)
              .padding(.top, Space.x4l)
              .frame(maxWidth: maxWidth, alignment: .center)
              .frame(maxWidth: .infinity, alignment: .center)
          }
        case .media:
          if !bridgeState.hasAttemptedLoadMedia || (viewModel.isLoading && viewModel.boxedPostsWithMedia.isEmpty) {
            ProgressView("Loading…")
              .frame(maxWidth: .infinity, minHeight: 100)
              .padding(Space.lg)
              .frame(maxWidth: maxWidth, alignment: .center)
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
            .frame(maxWidth: maxWidth, alignment: .center)
            .frame(maxWidth: .infinity, alignment: .center)
          } else if viewModel.boxedPostsWithMedia.isEmpty {
            ProfileEmptyStateView(kind: .media, isCurrentUser: viewModel.isCurrentUser)
              .padding(.top, Space.x4l)
              .frame(maxWidth: maxWidth, alignment: .center)
              .frame(maxWidth: .infinity, alignment: .center)
          }
        default:
          EmptyView()
        }
      }
    }
  }

  struct ProfilePostRowHostView: View {
    let boxedPost: EquatableBox<AppBskyFeedDefs.FeedViewPost>
    let viewModel: ProfileViewModel
    let appState: AppState
    @Binding var path: CatbirdNavigationPath
    @Environment(\.catbirdTheme) private var theme

    var body: some View {
      VStack(spacing: 0) {
        EnhancedFeedPost(
          boxedPost: boxedPost,
          id: boxedPost.value.id,
          path: $path
        )
        .catbirdMeasure(.feed)

        CatbirdHairline(extent: .fullWidth)
          .padding(.top, Space.sm)
      }
      .onAppear {
        viewModel.markFirstPostVisible()
      }
    }
  }
#endif
