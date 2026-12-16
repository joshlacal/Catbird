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
                // SRCH-015: Saved Searches Section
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

    var body: some View {
        TrendingTopicsSection(
            topics: viewModel.trendingTopics,
            isLoading: viewModel.isTrendingTopicsLoading || !viewModel.hasLoadedTrendingTopics,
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
            selectedSource: viewModel.selectedTrendSource,
            onSelectSource: { source in
                viewModel.selectedTrendSource = source
            }
        )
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
    var onOpenAtmosphere: (() -> Void)? = nil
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
                    tool("Atmosphere", detail: "Discover articles, photos, streams, and apps", icon: "globe", action: onOpenAtmosphere)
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
            .padding(.horizontal, 16)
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
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale
    @Environment(\.locale) private var locale
    @State private var selectedCategory: String?
    @State private var showContributors: Bool = false
    @State private var viewMode: ViewMode = .list
    @ScaledMetric(relativeTo: .footnote) private var topicSummaryMinimumWidth: CGFloat = 140
    
    enum ViewMode {
        case list, grid
}

// Local summary line helper to avoid cross-file visibility constraints
private struct InlineTopicSummaryLine: View {
    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme
    let topic: AppBskyUnspeccedDefs.TrendView
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let description = TrendingTopicPresentation.description(for: topic) {
                Text(description)
                    .appFont(AppTextRole.footnote)
                    .foregroundColor(Color.dynamicText(appState.themeManager, style: .secondary, currentScheme: colorScheme))
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 6)
    }
}

    let topics: [AppBskyUnspeccedDefs.TrendView]
    let onSelect: (AppBskyUnspeccedDefs.TrendView) -> Void
    
    // Get unique categories from topics
    private var categories: [String] {
        var uniqueCategories = Set<String>()
        topics.forEach { topic in
            if let category = topic.category {
                uniqueCategories.insert(category)
            }
        }
        return Array(uniqueCategories).sorted()
    }
    
    // Filter topics by selected category
    private var filteredTopics: [AppBskyUnspeccedDefs.TrendView] {
        if let selectedCategory = selectedCategory {
            return topics.filter { $0.category == selectedCategory }
        } else {
            return topics
        }
    }
    
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    // Categories filter
                    categoriesFilterView
                    
                    if filteredTopics.isEmpty {
                        emptyStateView
                    } else {
                        if viewMode == .list {
                            topicsListView
                        } else {
                            topicsGridView
                        }
                    }
                }
                .padding(.vertical, 16)
            }
            .background(Color.dynamicGroupedBackground(appState.themeManager, currentScheme: colorScheme))
            .navigationTitle("Trending Topics")
            #if os(iOS)
            .toolbarTitleDisplayMode(.large)
            #endif
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button(action: { viewMode = .list }) {
                            Label("List View", systemImage: "list.bullet")
                        }
                        Button(action: { viewMode = .grid }) {
                            Label("Grid View", systemImage: "square.grid.2x2")
                        }
                        
                        Divider()
                        
                        Button(action: { showContributors.toggle() }) {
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
        .task(id: appState.topicPreviewPrefetchIdentity(links: filteredTopics.map(\.link))) {
            appState.prefetchTopicPreviews(trends: filteredTopics, displayScale: displayScale, owner: .search)
        }
        .onDisappear { appState.cancelTopicPreviewPrefetch(owner: .search) }
    }
    
    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(.system(size: 48))
                .foregroundColor(.secondary)
            
            Text("No topics found")
                .appFont(AppTextRole.headline)
                .foregroundColor(.primary)
            
            Text("Try adjusting your filters or check back later")
                .appFont(AppTextRole.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 60)
        .padding(.horizontal, 32)
    }
    
    // Categories horizontal scroll view
    private var categoriesFilterView: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                categoryFilterButton(nil)
                
                ForEach(categories, id: \.self) { category in
                    categoryFilterButton(category)
                }
            }
            .padding(.horizontal, 16)
        }
    }
    
    private func categoryFilterButton(_ category: String?) -> some View {
        CatbirdChip(
            title: Text(
                category.map { TrendingTopicCategoryStyle.name(for: $0) }
                    ?? String(localized: "All", comment: "Filter chip to show trending topics from all categories")
            ),
            isSelected: selectedCategory == category,
            size: .md
        ) {
            Motion.withAnimation(.instant, reduceMotion: reduceMotion) {
                selectedCategory = category
            }
        }
    }
    
    private var topicsListView: some View {
        LazyVStack(spacing: 16) {
            ForEach(filteredTopics, id: \.link) { topic in
                topicCard(topic: topic)
                    .padding(.horizontal, 16)
            }
        }
    }
    
    private var topicsGridView: some View {
        LazyVGrid(columns: [
            GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 280 : 180), spacing: 12)
        ], spacing: 16) {
            ForEach(filteredTopics, id: \.link) { topic in
                compactTopicCard(topic: topic)
            }
        }
        .padding(.horizontal, 16)
    }
    
    private func topicCard(topic: AppBskyUnspeccedDefs.TrendView) -> some View {
        Button {
            onSelect(topic)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    TrendingTopicHeading(title: topic.displayName, category: topic.category)
                    if topic.status == "hot" {
                        trendingLabel
                    }
                }
                largeTopicPreview(topic)
                largeTopicMetadata(topic)
                
                // Contributors section (conditionally shown)
                if showContributors && !appState.topicPreview(for: topic.link).contributorProfiles.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Color.dynamicSeparator(appState.themeManager, currentScheme: colorScheme)
                            .frame(height: 1)
                        
                        Text("Topic Participants")
                            .appFont(AppTextRole.subheadline.weight(.medium))
                            .foregroundColor(Color.dynamicText(appState.themeManager, style: .primary, currentScheme: colorScheme))
                        
                        topicContributors(topic: topic)
                    }
                }
            }
            .padding(20)
            .background(Color.elevatedBackground(appState.themeManager, elevation: .low, currentScheme: colorScheme))
      .catbirdClip(.lg)
            .shadow(color: Color.dynamicShadow(appState.themeManager, currentScheme: colorScheme), radius: 8, y: 4)
        }
        .buttonStyle(.plain)
    }

    private func compactTopicCard(topic: AppBskyUnspeccedDefs.TrendView) -> some View {
        Button {
            onSelect(topic)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                TrendingTopicHeading(title: topic.displayName, category: topic.category, size: 20)
                if topic.status == "hot" {
                    trendingLabel
                }
                TrendingTopicArtwork(link: topic.link, actors: topic.actors)
                InlineTopicSummaryLine(topic: topic)
                
                VStack(alignment: .leading, spacing: 4) {
                    Text(formatPostCount(topic.postCount))
                        .appFont(AppTextRole.subheadline.weight(.medium))
                        .foregroundColor(Color.dynamicText(appState.themeManager, style: .primary, currentScheme: colorScheme))
                    
                    Text(formatTimeSince(topic.startedAt.date))
                        .appFont(AppTextRole.caption)
                        .foregroundColor(Color.dynamicText(appState.themeManager, style: .secondary, currentScheme: colorScheme))
                }
                
                Spacer(minLength: 0)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: 120)
            .background(Color.elevatedBackground(appState.themeManager, elevation: .low, currentScheme: colorScheme))
      .catbirdClip(.md)
            .shadow(color: Color.dynamicShadow(appState.themeManager, currentScheme: colorScheme), radius: 4, y: 2)
        }
        .buttonStyle(.plain)
    }
    
    private func topicContributors(topic: AppBskyUnspeccedDefs.TrendView) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(appState.topicPreview(for: topic.link).contributorProfiles, id: \.did) { actor in
                    contributorView(actor: actor)
                }
            }
            .padding(.horizontal, 2)
        }
    }
    
    private func contributorView(actor: AppBskyActorDefs.ProfileViewBasic) -> some View {
        Button {
            dismiss()
            sceneContext.navigationManager.navigate(to: .profile(actor.did.didString()))
        } label: {
            HStack(spacing: 8) {
                AsyncProfileImage(url: actor.finalAvatarURL(), size: 32, did: actor.did.didString(), labels: actor.labels)
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(actor.displayName ?? "@\(actor.handle)")
                        .appFont(AppTextRole.caption.weight(.medium))
                        .lineLimit(1)
                        .foregroundColor(Color.dynamicText(appState.themeManager, style: .primary, currentScheme: colorScheme))
                    
                    Text(verbatim: "@\(actor.handle)")
                        .appFont(AppTextRole.caption2)
                        .foregroundColor(Color.dynamicText(appState.themeManager, style: .secondary, currentScheme: colorScheme))
                        .lineLimit(1)
                }
                
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.dynamicSecondaryBackground(appState.themeManager, currentScheme: colorScheme))
      .catbirdClip(.sm)
        }
    }
    
    // Helper functions
    private var trendingLabel: some View {
        Label("Trending", systemImage: "flame.fill")
            .appFont(AppTextRole.caption)
            .foregroundStyle(.orange)
    }
    
    private func formatPostCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            let formatted = Double(count) / 1_000_000.0
            return String(format: "%.1fM", formatted)
        } else if count >= 1_000 {
            let formatted = Double(count) / 1_000.0
            return String(format: "%.1fK", formatted)
        } else {
            return "\(count)"
        }
    }
    
    private func formatTimeSince(_ date: Date) -> String {
        TrendStartedLabel.text(since: date)
    }
}

private extension AllTrendingTopicsView {
  @ViewBuilder
  func largeTopicPreview(_ topic: AppBskyUnspeccedDefs.TrendView) -> some View {
    if dynamicTypeSize.isAccessibilitySize {
      VStack(alignment: .leading, spacing: 12) {
        TrendingTopicArtwork(link: topic.link, actors: topic.actors, showParticipants: false)
        InlineTopicSummaryLine(topic: topic)
      }
    } else {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .top, spacing: 16) {
          TrendingTopicArtwork(link: topic.link, actors: topic.actors, showParticipants: false)
          InlineTopicSummaryLine(topic: topic)
            .frame(minWidth: topicSummaryMinimumWidth, idealWidth: topicSummaryMinimumWidth,
                   maxWidth: .infinity, alignment: .leading)
        }
        VStack(alignment: .leading, spacing: 12) {
          TrendingTopicArtwork(link: topic.link, actors: topic.actors, showParticipants: false)
          InlineTopicSummaryLine(topic: topic)
        }
      }
    }
  }

  func largeTopicMetadata(_ topic: AppBskyUnspeccedDefs.TrendView) -> some View {
    HStack(alignment: .center, spacing: 12) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 16) {
          TrendingTopicParticipants(link: topic.link, actors: topic.actors)
          largeTopicStatistics(topic)
        }
        .fixedSize(horizontal: true, vertical: false)

        VStack(alignment: .leading, spacing: 12) {
          TrendingTopicParticipants(link: topic.link, actors: topic.actors)
          ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) { largeTopicStatistics(topic) }
              .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 12) { largeTopicStatistics(topic) }
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      Image(systemName: "arrow.up.right")
        .appFont(AppTextRole.subheadline)
        .foregroundColor(.accentColor)
        .accessibilityHidden(true)
    }
  }

  @ViewBuilder
  func largeTopicStatistics(_ topic: AppBskyUnspeccedDefs.TrendView) -> some View {
    largeTopicStatistic(
      value: formatPostCount(topic.postCount),
      title: LocalizedStringResource("Posts", comment: "Label under the post count statistic for a trending topic")
    )
    largeTopicStatistic(
      value: formatTimeSince(topic.startedAt.date),
      title: LocalizedStringResource("Trending", comment: "Label under the elapsed time statistic for a trending topic")
    )
  }

  func largeTopicStatistic(value: String, title: LocalizedStringResource) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(value)
        .appFont(AppTextRole.subheadline.weight(.semibold))
        .foregroundColor(Color.dynamicText(appState.themeManager, style: .primary, currentScheme: colorScheme))
      Text(title)
        .appFont(AppTextRole.caption)
        .foregroundColor(Color.dynamicText(appState.themeManager, style: .secondary, currentScheme: colorScheme))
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
