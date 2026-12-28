//
//  DiscoveryView.swift
//  Catbird
//
//  Created on 3/9/25.
//

import SwiftUI
import Petrel

/// Main discovery view shown when search is idle
struct DiscoveryView: View {
    var viewModel: RefinedSearchViewModel
  @Binding var path: CatbirdNavigationPath
    @Binding var showAllTrendingTopics: Bool
    @Binding var showAllSavedSearches: Bool
    @Binding var showSuggestedProfiles: Bool
    @Binding var showAddFeedSheet: Bool
    let onQueryLoaded: (String) -> Void
    var onSelectTopic: ((AppBskyUnspeccedDefs.TrendView) -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppState.self) private var appState
    @Environment(\.displayScale) private var displayScale
    @State private var showInterestPicker = false
    @State private var showInviteFriends = false
  @State private var showAtmosphere = false
  @State private var packRefreshID = 0
    @State private var showInviteScanner = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.x3l) {
        CommunitySearchLanding(path: $path)
                if !viewModel.savedSearches.isEmpty {
                    SavedSearchesSection(
                        savedSearches: viewModel.savedSearches,
                        onSelect: { savedSearch in
                            if let client = appState.atProtoClient {
                                viewModel.loadAndApplySavedSearch(
                                    savedSearch,
                                    client: client,
                                    onQueryLoaded: onQueryLoaded
                                )
                            }
                        },
                        onDelete: { savedSearch in
                            viewModel.deleteSavedSearch(savedSearch.id)
                        },
                        onShowAll: {
                            showAllSavedSearches = true
                        }
                    )
                }
                // Live Events Banner (G52) — uses service-owned slot so Undo survives hiding
                LiveEventBannerSlot(style: .wide)
                    .padding(.horizontal, Space.screenMargin)
                // Explore interests NUX card (G07)
                if viewModel.showExploreInterestsCard {
                    ExploreInterestsCard(
                        userInterests: viewModel.userInterests,
                        onEditInterests: {
                            showInterestPicker = true
                        },
                        onDismiss: {
                            Task {
                                await viewModel.dismissExploreInterestsCard()
                            }
                        }
                    )
                }
                // Trending topics (G06)
                if let client = appState.atProtoClient,
                   appState.appSettings.showTrendingTopics {
                    DiscoveryTrendingTopicsContainer(
                        viewModel: viewModel,
                        client: client,
                        showAllTrendingTopics: $showAllTrendingTopics,
                        onSelectTopic: onSelectTopic
                    )
                }
                
                // Trending videos (G03)
                if appState.atProtoClient != nil,
                   appState.appSettings.showTrendingVideos {
                    DiscoveryTrendingVideosContainer(
                        viewModel: viewModel,
                        path: $path
                    )
                }
                
                // Suggested Accounts with Interest Tabs (G04)
                if let client = appState.atProtoClient {
                    DiscoverySuggestedProfilesContainer(
                        viewModel: viewModel,
                        client: client,
                        path: $path
                    )
                }
        SuggestedStarterPacksSection(refreshID: packRefreshID) { uri in
          path.append(NavigationDestination.starterPack(uri))
        }
                // SRCH-007: Quick Actions Section
                quickActionsSection
                
            }
            .mainContentFrame()
            .padding(.top, Space.lg)
            .padding(.bottom, Space.xxl)
        }
        .background(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
        .scrollDismissesKeyboard(.immediately)
        .refreshable {
            guard let client = appState.atProtoClient else { return }
      packRefreshID += 1
            await viewModel.refreshDiscoveryContent(client: client, displayScale: displayScale)
            await appState.liveEventService.fetchLiveEvents(force: true)
        }
        .sheet(isPresented: $showInterestPicker) {
            InterestPickerSheet(
                currentInterests: viewModel.userInterests,
                onSave: { updatedInterests in
                    await viewModel.updateInterests(updatedInterests)
                }
            )
        }
    .sheet(isPresented: $showAtmosphere) {
      AtmosphereView()
    }
        .sheet(isPresented: $showInviteFriends) {
            InviteFriendsView()
        }
        .sheet(isPresented: $showInviteScanner) {
            InviteScannerView(onScannedProfile: { handleOrDID in
                path.append(NavigationDestination.profile(handleOrDID))
            })
        }
    }
    
    private var quickActionsSection: some View {
        DiscoveryToolsSection(
            onFindFriends: { showSuggestedProfiles = true },
            onInviteFriends: { showInviteFriends = true },
            onScanQR: { showInviteScanner = true },
            onExploreFeeds: { showAddFeedSheet = true },
            onOpenTopics: { showAllTrendingTopics = true },
      showsTopics: appState.appSettings.showTrendingTopics,
      onOpenAtmosphere: appState.atProtoClient != nil && appState.ageAccess.allows(.generalContent)
        ? { showAtmosphere = true } : nil
        )
    }
}

private struct DiscoveryTrendingTopicsContainer: View {
    let viewModel: RefinedSearchViewModel
    let client: ATProtoClient
    @Binding var showAllTrendingTopics: Bool
    let onSelectTopic: ((AppBskyUnspeccedDefs.TrendView) -> Void)?

  // An account with read-only settings can still switch lists for this visit.
  @State private var pendingSource: TrendingTopicsSource?

  private var source: TrendingTopicsSource {
    pendingSource ?? viewModel.selectedTrendSource
  }

  private var isLoading: Bool {
    #if os(iOS)
      if source == .communities {
        return viewModel.isClusterTrendsLoading || !viewModel.hasLoadedClusterTrends
      }
    #endif
    return viewModel.isTrendingTopicsLoading || !viewModel.hasLoadedTrendingTopics
  }

  var body: some View {
        TrendingTopicsSection(
            topics: viewModel.trendingTopics,
      isLoading: isLoading,
            onSelect: { term in
                viewModel.searchQuery = term
                viewModel.commitSearch(client: client)
            },
            onSelectTopic: onSelectTopic,
            onSeeAll: {
                showAllTrendingTopics = true
            },
            maxItems: 5,
            clusterTrends: viewModel.clusterTrends,
            isClusterTrendsAvailable: viewModel.isClusterTrendsAvailable,
      selectedSource: source,
            onSelectSource: { source in
                viewModel.selectedTrendSource = source
        #if os(iOS)
          pendingSource = source
        #endif
            }
        )
    .onChange(of: viewModel.selectedTrendSource) { pendingSource = nil }
    .onChange(of: showAllTrendingTopics) { pendingSource = nil }
    }
}

private struct DiscoveryTrendingVideosContainer: View {
    let viewModel: RefinedSearchViewModel
  @Binding var path: CatbirdNavigationPath

    var body: some View {
        TrendingVideosSection(
            videos: viewModel.trendingVideos,
            isLoading: viewModel.isTrendingVideosLoading,
            onSelectPost: { post in
                path.append(NavigationDestination.videoFeedStartingAt(post))
            },
            onSeeAll: {
                path.append(NavigationDestination.videoFeed)
            },
            onNavigateVideo: { destination in
                path.append(destination)
            }
        )
    }
}

private struct DiscoverySuggestedProfilesContainer: View {
  @Environment(AppState.self) private var appState
    let viewModel: RefinedSearchViewModel
    let client: ATProtoClient
  @Binding var path: CatbirdNavigationPath

    var body: some View {
        SuggestedProfilesSection(
      profiles: DiscoverySuggestions.visiblePeople(
        viewModel.suggestedProfiles, account: appState.userDID, policy: appState.moderationPolicy
      ),
            selectedCategory: viewModel.selectedSuggestedCategory,
            userInterests: viewModel.userInterests,
            isLoading: viewModel.isSuggestedProfilesLoading,
            onSelectCategory: { category in
                Task {
                    await viewModel.fetchSuggestedUsers(category: category, client: client)
                }
            },
            onSelectProfile: { profile in
                path.append(NavigationDestination.profile(profile.did.didString()))
            },
            onRefresh: {
                Task {
                    await viewModel.refreshSuggestedProfiles(client: client)
                }
            }
        )
    }
}

/// The tools are navigation shortcuts rather than search queries.
struct DiscoveryToolsSection: View {
    let onFindFriends: () -> Void
    let onInviteFriends: () -> Void
    let onScanQR: () -> Void
    let onExploreFeeds: () -> Void
    let onOpenTopics: () -> Void
    var showsTopics: Bool = true
  var onOpenAtmosphere: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            DiscoverySectionHeader("Explore More", subtitle: "People, feeds, and ways to connect.") {}
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 280 : 250), spacing: Space.md)],
                alignment: .leading,
                spacing: 0
            ) {
                tool("Find Friends", detail: "Discover people to follow", icon: "person.2", action: onFindFriends)
                tool("Invite Friends", detail: "Share your invite card", icon: "person.badge.plus", action: onInviteFriends)
                tool("Scan QR", detail: "Open a profile from its code", icon: "qrcode.viewfinder", action: onScanQR)
                tool("Custom Feeds", detail: "Explore curated feeds", icon: "rectangle.on.rectangle.angled", action: onExploreFeeds)
        if let onOpenAtmosphere {
          tool(
            "Atmosphere", detail: "Discover articles, photos, streams, and apps", icon: "globe",
            action: onOpenAtmosphere)
        }
                if showsTopics {
                    tool("All Trending Topics", detail: "Browse the latest conversations", icon: "chart.line.uptrend.xyaxis", action: onOpenTopics)
                }
            }
        }
    }

    private func tool(_ title: LocalizedStringResource, detail: LocalizedStringResource, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: Space.md) {
                Image(systemName: icon)
                    .appFont(AppTextRole.title3)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(title)
                        .appFont(size: Typography.Size.body, weight: .medium, relativeTo: .body)
                        .foregroundStyle(.primary)
                    Text(detail)
                        .appFont(AppTextRole.subheadline)
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .appFont(AppTextRole.caption)
                    .foregroundStyle(.tertiary)
            }
            .multilineTextAlignment(.leading)
      .padding(.horizontal, Space.screenMargin)
            .padding(.vertical, Space.md)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                VStack(spacing: 0) { Divider() }
            }
        }
        .buttonStyle(.plain)
    }
}

/// Full screen trending topics view
struct AllTrendingTopicsView: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.dismiss) private var dismiss
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.displayScale) private var displayScale
  @Environment(\.locale) private var locale
  @State private var activeSource: TrendingTopicsSource
  @State private var selectedFilterKey: String?
  @State private var showContributors: Bool = false
  @State private var viewMode: ViewMode = .list
  @ScaledMetric(relativeTo: .footnote) private var topicSummaryMinimumWidth: CGFloat = 140

  enum ViewMode {
    case list, grid
  }

  private struct InlineTopicSummaryLine: View {
    @Environment(\.catbirdTheme) private var catbirdTheme
    let description: String?
    var body: some View {
      VStack(alignment: .leading, spacing: 0) {
        if let description {
          Text(description)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(.top, Space.xs)
    }
  }

  // UIKit presents the sheet once. Read live arrays while it is open so
  // newly loaded results and moderation invalidations reach it too.
  private let liveModel: RefinedSearchViewModel?
  private let initialTopics: [AppBskyUnspeccedDefs.TrendView]
  private let initialClusterTrends: [ClusterTrendItem]
  var topics: [AppBskyUnspeccedDefs.TrendView] { liveModel?.trendingTopics ?? initialTopics }
  var clusterTrends: [ClusterTrendItem] { liveModel?.clusterTrends ?? initialClusterTrends }
  let onSelect: (AppBskyUnspeccedDefs.TrendView) -> Void
  let onSelectClusterTrend: ((ClusterTrendItem) -> Void)?
  let onSelectSource: ((TrendingTopicsSource) -> Void)?

  init(
    liveModel: RefinedSearchViewModel? = nil,
    topics: [AppBskyUnspeccedDefs.TrendView] = [],
    clusterTrends: [ClusterTrendItem] = [],
    selectedSource: TrendingTopicsSource = .global,
    onSelect: @escaping (AppBskyUnspeccedDefs.TrendView) -> Void,
    onSelectClusterTrend: ((ClusterTrendItem) -> Void)? = nil,
    onSelectSource: ((TrendingTopicsSource) -> Void)? = nil
  ) {
    self.liveModel = liveModel
    self.initialTopics = topics
    self.initialClusterTrends = clusterTrends
    self.onSelect = onSelect
    self.onSelectClusterTrend = onSelectClusterTrend
    self.onSelectSource = onSelectSource
    _activeSource = State(initialValue: liveModel?.selectedTrendSource ?? selectedSource)
  }

  private var hasCommunities: Bool { !clusterTrends.isEmpty }
  private var hasGlobal: Bool { !topics.isEmpty }
  private var showSourceBar: Bool {
    #if os(iOS)
      true
    #else
      hasCommunities && hasGlobal
    #endif
  }

  private var effectiveSource: TrendingTopicsSource {
    #if os(iOS)
      activeSource
    #else
      if activeSource == .communities && hasCommunities { return .communities }
      if activeSource == .global && hasGlobal { return .global }
      if hasCommunities { return .communities }
      return .global
    #endif
  }

  private var sourceItems: [TrendingTopicDisplayItem] {
    switch effectiveSource {
    case .communities:
      return clusterTrends.map { .community($0) }
    case .global:
      return topics.map { .global($0) }
    }
  }

  private var filterChips: [(key: String, title: String)] {
    var seen = Set<String>()
    var chips: [(key: String, title: String)] = []
    for item in sourceItems {
      guard let key = item.filterChipKey, !key.isEmpty, seen.insert(key).inserted else { continue }
      chips.append((key: key, title: item.filterChipTitle ?? key))
    }
    if effectiveSource == .global {
      chips.sort { $0.key < $1.key }
    }
    return chips
  }

  private var filteredItems: [TrendingTopicDisplayItem] {
    guard let selectedFilterKey,
          filterChips.contains(where: { $0.key == selectedFilterKey }) else {
      return sourceItems
    }
    return sourceItems.filter { $0.filterChipKey == selectedFilterKey }
  }

  private var previewPrefetchIdentity: String {
    let links = filteredItems.map(\.previewKey)
    return "\(effectiveSource.rawValue)|" + appState.topicPreviewPrefetchIdentity(links: links)
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: Space.xl) {
          if showSourceBar {
            ClusterTrendSourceBar(selectedSource: effectiveSource) { source in
              Motion.withAnimation(.instant, reduceMotion: reduceMotion) {
                activeSource = source
                selectedFilterKey = nil
              }
              onSelectSource?(source)
            }
          }

          #if os(iOS)
            if !sourceItems.isEmpty {
              Text(effectiveSource.trendSourceDescription)
                .appFont(AppTextRole.footnote)
                .foregroundStyle(catbirdTheme.text(.secondary))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Space.screenMargin)
            }
          #endif
          if !filterChips.isEmpty {
            filterBarView
          }

          if filteredItems.isEmpty {
            emptyStateView
          } else if viewMode == .list {
            topicsListView
          } else {
            topicsGridView
          }
        }
        .padding(.vertical, Space.lg)
      }
      .background(catbirdTheme.surface(.grouped))
      .navigationTitle("Trending Topics")
      #if os(iOS)
      .toolbarTitleDisplayMode(.large)
      #endif
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          Menu {
            Button { viewMode = .list } label: {
              Label("List View", systemImage: "list.bullet")
            }
            Button { viewMode = .grid } label: {
              Label("Grid View", systemImage: "square.grid.2x2")
            }

            Divider()

            Button { showContributors.toggle() } label: {
              if showContributors {
                Label("Hide Contributors", systemImage: "eye.slash")
              } else {
                Label("Show Contributors", systemImage: "eye")
              }
            }
          } label: {
            Image(systemName: "ellipsis")
          }
          .accessibilityLabel("View options")
        }

        ToolbarItem(placement: .cancellationAction) {
          Button("Close") {
            dismiss()
          }
        }
      }
    }
    .onChange(of: liveModel?.selectedTrendSource) { _, source in
      guard let source, source != activeSource else { return }
      activeSource = source
      selectedFilterKey = nil
    }
    .task(id: previewPrefetchIdentity) {
      switch effectiveSource {
      case .communities:
        appState.prefetchTopicPreviews(
          clusterTrends: filteredItems.compactMap(\.clusterTrend),
          displayScale: displayScale,
          owner: .search
        )
      case .global:
        appState.prefetchTopicPreviews(
          trends: filteredItems.compactMap(\.globalTrend),
          displayScale: displayScale,
          owner: .search
        )
      }
    }
    .onDisappear { appState.cancelTopicPreviewPrefetch(owner: .search) }
  }

  @ViewBuilder
  private var emptyStateView: some View {
    #if os(iOS)
      if liveModel?.isLoadingTrends(from: effectiveSource) == true {
        ProgressView("Loading trending topics…")
      } else {
        let message: LocalizedStringResource =
          hasGlobal || hasCommunities
          ? effectiveSource.emptyTrendsMessage
          : "No trending topics right now. Close this list and pull to refresh in Search."
        Text(message)
          .appFont(AppTextRole.body)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .multilineTextAlignment(.center)
          .padding(.horizontal, Space.screenMargin)
      }
    #else
    VStack(spacing: Space.md) {
      Image(systemName: "chart.line.uptrend.xyaxis")
        .appFont(AppTextRole.largeTitle)
        .foregroundStyle(catbirdTheme.text(.secondary))

      Text("No topics found")
        .appFont(AppTextRole.headline)
        .foregroundStyle(catbirdTheme.text(.primary))

      Text("Try adjusting your filters or check back later")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .multilineTextAlignment(.center)
    }
    .padding(.top, Space.x6l)
    .padding(.horizontal, Space.x3l)
    #endif
  }

  private var filterBarView: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.md) {
        filterChipButton(key: nil, title: String(localized: "All", comment: "Filter chip to show trending topics from all categories"))

        ForEach(filterChips, id: \.key) { chip in
          filterChipButton(key: chip.key, title: chip.title)
        }
      }
      .padding(.horizontal, Space.screenMargin)
    }
  }

  private func filterChipButton(key: String?, title: String) -> some View {
    // Bluesky's categories have their own symbol and hue; a community's name stands for itself.
    let category = effectiveSource == .global ? key : nil
    return CatbirdChip(
      title: Text(verbatim: title),
      systemImage: category.map { TrendingTopicCategoryStyle.symbol(for: $0) },
      hue: category.map { TrendingTopicCategoryStyle.hue(for: $0) },
      isSelected: selectedFilterKey == key,
      size: .md
    ) {
      Motion.withAnimation(.instant, reduceMotion: reduceMotion) {
        selectedFilterKey = key
      }
    }
  }

  private var topicsListView: some View {
    LazyVStack(spacing: Space.lg) {
      ForEach(filteredItems) { item in
        topicCard(item: item)
          .padding(.horizontal, Space.screenMargin)
      }
    }
  }

  private var topicsGridView: some View {
    LazyVGrid(columns: [
      GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 280 : 180), spacing: Space.md)
    ], spacing: Space.lg) {
      ForEach(filteredItems) { item in
        compactTopicCard(item: item)
      }
    }
    .padding(.horizontal, Space.screenMargin)
  }

  private func handleSelection(_ item: TrendingTopicDisplayItem) {
    #if os(iOS)
      // A tap can race a moderation invalidation while the sheet is open.
      guard !appState.isAccountSwitchSuspended, sourceItems.contains(item) else { return }
    #endif
    switch item {
    case .global(let topic):
      onSelect(topic)
      dismiss()
    case .community(let trend):
      if let onSelectClusterTrend {
        onSelectClusterTrend(trend)
        dismiss()
      } else if let uri = appState.seedClusterTrendFeedPlaceholder(for: trend) {
        dismiss()
        sceneContext.navigationManager.navigate(to: .feed(uri), in: 1)
      }
    }
  }

  private func topicCard(item: TrendingTopicDisplayItem) -> some View {
    Button {
      handleSelection(item)
    } label: {
      VStack(alignment: .leading, spacing: Space.lg) {
        VStack(alignment: .leading, spacing: Space.sm) {
          TrendingTopicHeading(
            title: item.title,
            category: item.category,
            eyebrowOverride: item.eyebrowText
          )
          if item.isHot {
            TrendingTopicHotLabel()
          }
        }
        largeTopicPreview(item)
        largeTopicMetadata(item)

        if showContributors && !appState.topicPreview(for: item.previewKey).contributorProfiles.isEmpty {
          VStack(alignment: .leading, spacing: Space.md) {
            CatbirdHairline()

            Text("Topic Participants")
              .appFont(AppTextRole.subheadline.weight(.medium))
              .foregroundStyle(catbirdTheme.text(.primary))

            topicContributors(previewKey: item.previewKey)
          }
        }
      }
      .padding(Space.xl)
      .background(catbirdTheme.surface(.card))
      .catbirdClip(.lg)
      .catbirdElevation(.raised)
    }
    .buttonStyle(.plain)
  }

  private func compactTopicCard(item: TrendingTopicDisplayItem) -> some View {
    Button {
      handleSelection(item)
    } label: {
      VStack(alignment: .leading, spacing: Space.md) {
        TrendingTopicHeading(
          title: item.title,
          category: item.category,
          eyebrowOverride: item.eyebrowText,
          size: 20
        )
        if item.isHot {
          TrendingTopicHotLabel()
        }
        TrendingTopicArtwork(link: item.previewKey, actors: item.seedActors)
        InlineTopicSummaryLine(description: item.description)

        if let count = item.postCount {
          VStack(alignment: .leading, spacing: Space.xs) {
            Text(verbatim: ClusterTrendVelocityFormatter.postsLabel(count: count, locale: locale))
              .appFont(AppTextRole.subheadline.weight(.medium))
              .foregroundStyle(catbirdTheme.text(.primary))

            if let authors = item.authorsCount {
              Text(verbatim: ClusterTrendVelocityFormatter.authorsLabel(count: authors, locale: locale))
                .appFont(AppTextRole.caption)
                .foregroundStyle(catbirdTheme.text(.secondary))
            } else if let startedAt = item.startedAt {
              Text(formatTimeSince(startedAt))
                .appFont(AppTextRole.caption)
                .foregroundStyle(catbirdTheme.text(.secondary))
            }
          }
        }

        Spacer(minLength: 0)
      }
      .padding(Space.lg)
      .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
      .background(catbirdTheme.surface(.card))
      .catbirdClip(.md)
      .catbirdElevation(.raised)
    }
    .buttonStyle(TrendingTopicRowButtonStyle())
  }

  private func topicContributors(previewKey: String) -> some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.md) {
        ForEach(appState.topicPreview(for: previewKey).contributorProfiles, id: \.did) { actor in
          contributorView(actor: actor)
        }
      }
      .padding(.horizontal, Space.hairline)
    }
  }

  private func contributorView(actor: AppBskyActorDefs.ProfileViewBasic) -> some View {
    Button {
      dismiss()
      sceneContext.navigationManager.navigate(to: .profile(actor.did.didString()))
    } label: {
      HStack(spacing: Space.sm) {
        AsyncProfileImage(
          url: actor.finalAvatarURL(),
          displayName: actor.displayName,
          handle: actor.handle.description,
          size: AvatarSize.sm,
          did: actor.did.didString(),
          labels: actor.labels
        )

        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(actor.displayName ?? "@\(actor.handle)")
            .appFont(AppTextRole.caption.weight(.medium))
            .lineLimit(1)
            .foregroundStyle(catbirdTheme.text(.primary))

          Text(verbatim: "@\(actor.handle)")
            .appFont(AppTextRole.caption2)
            .foregroundStyle(catbirdTheme.text(.secondary))
            .lineLimit(1)
        }

        Spacer(minLength: 0)
      }
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.sm)
      .background(catbirdTheme.surface(.elevated))
      .catbirdClip(.sm)
    }
  }

  private func formatCompactCount(_ count: Int) -> String {
    ClusterTrendVelocityFormatter.compactCount(count)
  }

  private func formatTimeSince(_ date: Date) -> String {
    TrendStartedLabel.text(since: date)
  }
}

private extension AllTrendingTopicsView {
  @ViewBuilder
  func largeTopicPreview(_ item: TrendingTopicDisplayItem) -> some View {
    if dynamicTypeSize.isAccessibilitySize {
      VStack(alignment: .leading, spacing: Space.md) {
        TrendingTopicArtwork(link: item.previewKey, actors: item.seedActors, showParticipants: false)
        InlineTopicSummaryLine(description: item.description)
      }
    } else {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .top, spacing: Space.lg) {
          TrendingTopicArtwork(link: item.previewKey, actors: item.seedActors, showParticipants: false)
          InlineTopicSummaryLine(description: item.description)
            .frame(minWidth: topicSummaryMinimumWidth, idealWidth: topicSummaryMinimumWidth,
                   maxWidth: .infinity, alignment: .leading)
        }
        VStack(alignment: .leading, spacing: Space.md) {
          TrendingTopicArtwork(link: item.previewKey, actors: item.seedActors, showParticipants: false)
          InlineTopicSummaryLine(description: item.description)
        }
      }
    }
  }

  func largeTopicMetadata(_ item: TrendingTopicDisplayItem) -> some View {
    HStack(alignment: .center, spacing: Space.md) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Space.lg) {
          TrendingTopicParticipants(link: item.previewKey, actors: item.seedActors)
          largeTopicStatistics(item)
        }
        .fixedSize(horizontal: true, vertical: false)

        VStack(alignment: .leading, spacing: Space.md) {
          TrendingTopicParticipants(link: item.previewKey, actors: item.seedActors)
          ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: Space.lg) { largeTopicStatistics(item) }
              .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: Space.md) { largeTopicStatistics(item) }
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      Image(systemName: "arrow.up.right")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(catbirdTheme.accentText)
        .accessibilityHidden(true)
    }
  }

  @ViewBuilder
  func largeTopicStatistics(_ item: TrendingTopicDisplayItem) -> some View {
    if let count = item.postCount {
      largeTopicStatistic(
        value: formatCompactCount(count),
        title: LocalizedStringResource("Posts", comment: "Label under the post count statistic for a trending topic")
      )
      if let authors = item.authorsCount {
        largeTopicStatistic(
          value: formatCompactCount(authors),
          title: LocalizedStringResource("People", comment: "Label under the author count statistic for a community trend")
        )
      } else if let startedAt = item.startedAt {
        largeTopicStatistic(
          value: formatTimeSince(startedAt),
          title: LocalizedStringResource("Trending", comment: "Time since a global topic started trending")
        )
      }
      if let lift = item.lift, lift >= 2.0 {
        largeTopicStatistic(
          value: String(format: "%.1f×", lift),
          title: LocalizedStringResource("Usual", comment: "Label under the velocity multiplier statistic for a community trend")
        )
      }
    }
  }

  func largeTopicStatistic(value: String, title: LocalizedStringResource) -> some View {
    VStack(alignment: .leading, spacing: Space.hairline) {
      Text(value)
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .foregroundStyle(catbirdTheme.text(.primary))
      Text(title)
        .appFont(AppTextRole.caption)
        .foregroundStyle(catbirdTheme.text(.secondary))
    }
    .fixedSize(horizontal: false, vertical: true)
    .accessibilityElement(children: .combine)
  }
}

#if DEBUG
#Preview("DiscoveryView") {
  AsyncPreviewContent { appState in
    NavigationStack {
      DiscoveryView(
        viewModel: RefinedSearchViewModel(appState: appState),
          path: .constant(CatbirdNavigationPath()),
        showAllTrendingTopics: .constant(false),
        showAllSavedSearches: .constant(false),
        showSuggestedProfiles: .constant(false),
        showAddFeedSheet: .constant(false),
        onQueryLoaded: { _ in }
      )
    }
  }
}
#endif
