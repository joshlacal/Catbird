//
//  TrendingTopicsSection.swift
//  Catbird
//
//  Created on 3/9/25.
//

import SwiftUI
import Petrel

/// A section showing trending topics from the Bluesky network
struct TrendingTopicsSection: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
    @Environment(AppState.self) private var appState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale
    @Environment(\.locale) private var locale
    
    let topics: [AppBskyUnspeccedDefs.TrendView]
    let isLoading: Bool
    let onSelect: (String) -> Void
    let onSelectTopic: ((AppBskyUnspeccedDefs.TrendView) -> Void)?
    let onSeeAll: () -> Void
    let maxItems: Int
    let clusterTrends: [ClusterTrendItem]
    let isClusterTrendsAvailable: Bool
    let selectedSource: TrendingTopicsSource
    let onSelectSource: ((TrendingTopicsSource) -> Void)?
    let onSelectClusterTrend: ((ClusterTrendItem) -> Void)?
    @State private var copilotTopic: AppBskyUnspeccedDefs.TrendView?
    @State private var isShowingCopilot = false
    @State private var pendingDedicatedProposal: CopilotProposal?
    @State private var showHideConfirmation = false
    init(
        topics: [AppBskyUnspeccedDefs.TrendView],
        isLoading: Bool = false,
        onSelect: @escaping (String) -> Void,
        onSelectTopic: ((AppBskyUnspeccedDefs.TrendView) -> Void)? = nil,
        onSeeAll: @escaping () -> Void,
        maxItems: Int = 5,
        clusterTrends: [ClusterTrendItem] = [],
        isClusterTrendsAvailable: Bool = false,
        selectedSource: TrendingTopicsSource = .global,
        onSelectSource: ((TrendingTopicsSource) -> Void)? = nil,
        onSelectClusterTrend: ((ClusterTrendItem) -> Void)? = nil
    ) {
        self.topics = topics
        self.isLoading = isLoading
        self.onSelect = onSelect
        self.onSelectTopic = onSelectTopic
        self.onSeeAll = onSeeAll
        self.maxItems = maxItems
        self.clusterTrends = clusterTrends
        self.isClusterTrendsAvailable = isClusterTrendsAvailable
        self.selectedSource = selectedSource
        self.onSelectSource = onSelectSource
        self.onSelectClusterTrend = onSelectClusterTrend
    }

    private var effectiveSource: TrendingTopicsSource {
        ClusterTrendFilter.effectiveSource(
            requested: selectedSource,
            clusterTrends: clusterTrends,
            isClusterTrendsAvailable: isClusterTrendsAvailable
        )
    }

    private var headerTitle: LocalizedStringResource {
        effectiveSource == .communities
            ? LocalizedStringResource("Trending in Your Communities", comment: "Discovery section header for localized community trends.")
            : LocalizedStringResource("Trending Topics", comment: "Discovery section header for global trending topics.")
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DiscoverySectionHeader(headerTitle) {
                HStack(spacing: DesignTokens.Spacing.sm) {
                    if effectiveSource == .global && topics.count > maxItems {
                        Button(action: onSeeAll) {
                            Label("All Topics", systemImage: "chevron.forward")
                                .labelStyle(DisclosureLinkLabelStyle())
                                .appFont(size: Typography.Size.subheadline, weight: .medium, relativeTo: .subheadline)
                                .frame(minHeight: 44)
                        }
                    }
                    Menu {
                        Button { showHideConfirmation = true } label: {
                            Label("Hide Trending Topics…", systemImage: "eye.slash")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .appFont(AppTextRole.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Trending topic options")
                }
            }

            if isClusterTrendsAvailable && !clusterTrends.isEmpty {
                ClusterTrendSourceBar(selectedSource: effectiveSource) { source in
                    onSelectSource?(source)
                }
            }

            if effectiveSource == .communities {
                ClusterTrendsListView(
                    trends: clusterTrends,
                    maxItems: maxItems,
                    onSelect: { trend in
                        if let onSelectClusterTrend {
                            onSelectClusterTrend(trend)
                        } else if let uri = appState.seedClusterTrendFeedPlaceholder(for: trend) {
                            sceneContext.navigationManager.navigate(to: .feed(uri), in: 1)
                        } else {
                            onSelect(trend.resolvedDisplayName)
                        }
                    }
                )
            } else if topics.isEmpty && isLoading {
                loadingView
            } else if topics.isEmpty {
                emptyStateView
            } else {
                topicsListView
            }
        }
        .task(id: appState.topicPreviewPrefetchIdentity(links: topics.map(\.link))) {
            appState.prefetchTopicPreviews(trends: topics, displayScale: displayScale, owner: .search)
        }
        .onDisappear { appState.cancelTopicPreviewPrefetch(owner: .search) }
        .sheet(isPresented: $isShowingCopilot) {
            if let topic = copilotTopic {
                let context = CopilotContext.topic(
                    name: topic.displayName,
                    description: TrendingTopicPresentation.description(for: topic),
                    link: topic.link
                )
                CatbirdCopilotSheet(
                    context: context,
                    onDedicatedAction: { proposal in
                        pendingDedicatedProposal = proposal
                    }
                )
                .catbirdSheetChrome(detents: [.medium, .large], prefersLiquidGlass: true)
            }
        }
        .onChange(of: isShowingCopilot) { wasShowing, isShowing in
            if wasShowing && !isShowing, let proposal = pendingDedicatedProposal {
                pendingDedicatedProposal = nil
                if case .preparePostDraft(let text) = proposal {
                    sceneContext.presentPostComposer(initialText: text)
                }
            }
        }
        .confirmationDialog(
            "Hide Trending Topics?",
            isPresented: $showHideConfirmation,
            titleVisibility: .visible
        ) {
            Button("Hide", role: .destructive) {
                appState.appSettings.showTrendingTopics = false
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This hides trending topics for this account in Feeds and Search. You can turn them back on in Settings › Feeds & Discovery › Discovery.")
        }
    }
    
    private var loadingView: some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            ProgressView()
            Text("Loading trending topics…")
                .appFont(AppTextRole.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, DesignTokens.Spacing.base)
    }

    private var emptyStateView: some View {
        Text("No trending topics right now. Pull to refresh.")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, DesignTokens.Spacing.base)
    }

    private var topicsListView: some View {
        VStack(spacing: 0) {
            ForEach(Array(topics.prefix(maxItems).enumerated()), id: \.element.stableRowIdentity) { index, topic in
                if index > 0 { Divider() }
                topicRow(topic: topic)
            }
        }
        .background(Color.dynamicBackground(appState.themeManager, currentScheme: colorScheme))
    }

    // Extract the row view to a separate function
    private func topicRow(topic: AppBskyUnspeccedDefs.TrendView) -> some View {
        Button {
            if let onSelectTopic {
                onSelectTopic(topic)
            } else if let uri = appState.seedTrendingFeedPlaceholder(for: topic) {
                sceneContext.navigationManager.navigate(to: .feed(uri), in: 1)
            } else if topic.link.starts(with: "http"), let fullURL = URL(string: topic.link) {
                _ = sceneContext.urlHandler.handle(fullURL, tabIndex: 1)
            } else if let url = URL(string: "https://bsky.app\(topic.link)") {
                _ = sceneContext.urlHandler.handle(url, tabIndex: 1)
            } else {
                onSelect(topic.displayName.isEmpty ? topic.topic : topic.displayName)
            }
        } label: {
            topicLabel(topic)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Open posts about this topic")
        .contentShape(Rectangle())
        .contextMenu {
            if CopilotAvailability.isAvailable {
                Button {
                    copilotTopic = topic
                    isShowingCopilot = true
                } label: {
                    Label("Ask Catbird", systemImage: "sparkles")
                }
            }
        }
    }
    
    /// The leading column holds the category mark (top) and media stack (bottom); title,
    /// description, metadata and "who is chatting" avatars share one leading text edge beside it.
    @ViewBuilder
    private func topicLabel(_ topic: AppBskyUnspeccedDefs.TrendView) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                    topicMedia(topic)
                    topicText(topic)
                }
            } else {
                HStack(alignment: .top, spacing: DesignTokens.Spacing.base) {
                    topicMedia(topic)
                    topicText(topic)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.forward")
                        .appFont(AppTextRole.caption)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                        .padding(.top, DesignTokens.Spacing.xs)
                }
            }
        }
        .padding(.vertical, DesignTokens.Spacing.base)
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
    }

    private func topicMedia(_ topic: AppBskyUnspeccedDefs.TrendView) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.base) {
            TrendingTopicCategoryMark(category: topic.category, diameter: 40)
            TrendingTopicArtwork(link: topic.link, actors: topic.actors, showParticipants: false)
        }
    }

    private func topicText(_ topic: AppBskyUnspeccedDefs.TrendView) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            TrendingTopicHeading(title: topic.displayName, category: topic.category, showsMark: false)
            if topic.status == "hot" {
                Label("Trending", systemImage: "flame.fill")
                    .appFont(AppTextRole.caption)
                    .foregroundStyle(.orange)
            }
            topicDetails(topic)
            TrendingTopicParticipants(link: topic.link, actors: topic.actors)
        }
    }

    private func topicDetails(_ topic: AppBskyUnspeccedDefs.TrendView) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            if let description = TrendingTopicPresentation.description(for: topic) {
                Text(description)
                    .appFont(AppTextRole.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DesignTokens.Spacing.base) { topicMetadata(topic) }
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) { topicMetadata(topic) }
            }
            .appFont(AppTextRole.caption)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func topicMetadata(_ topic: AppBskyUnspeccedDefs.TrendView) -> some View {
        Text(formatPostCount(topic.postCount)).fixedSize()
        Text(formatTimeSince(topic.startedAt.date)).fixedSize()
    }

    private func formatPostCount(_ count: Int) -> String {
        if count >= 1_000 {
            let compact = count >= 1_000_000
                ? String(format: "%.1fM", Double(count) / 1_000_000.0)
                : String(format: "%.1fK", Double(count) / 1_000.0)
            var resource = LocalizedStringResource(
                "\(compact) posts",
                comment: "Compact post count (e.g. 1.2K) for a trending topic."
            )
            resource.locale = locale
            return String(localized: resource)
        } else {
            var resource = LocalizedStringResource(
                "\(count) posts",
                comment: "Post count for a trending topic."
            )
            resource.locale = locale
            return String(localized: resource)
        }
    }
    
    private func formatTimeSince(_ date: Date) -> String {
        TrendStartedLabel.text(since: date)
    }
    

}

private extension AppBskyUnspeccedDefs.TrendView {
    var stableRowIdentity: String {
        link.isEmpty ? topic : link
    }
}

/// "See all" links in discovery headings: title first, disclosure chevron trailing.
struct DisclosureLinkLabelStyle: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 4) {
      configuration.title
      configuration.icon
        .imageScale(.small)
        .accessibilityHidden(true)
    }
  }
}

/// A common discovery heading with a second row when the title and actions need more room.
struct DiscoverySectionHeader<Actions: View>: View {
  @Environment(\.fontManager) private var fontManager
  private let titleText: Text
  private let subtitleText: Text?
  @ViewBuilder let actions: Actions

  init(_ title: LocalizedStringResource, subtitle: LocalizedStringResource? = nil, @ViewBuilder actions: () -> Actions) {
    self.titleText = Text(title)
    self.subtitleText = subtitle.map { Text($0) }
    self.actions = actions()
  }

  @_disfavoredOverload
  init(_ title: String, subtitle: String? = nil, @ViewBuilder actions: () -> Actions) {
    self.titleText = Text(verbatim: title)
    self.subtitleText = subtitle.map { Text(verbatim: $0) }
    self.actions = actions()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .center, spacing: DesignTokens.Spacing.base) {
          heading.fixedSize(horizontal: true, vertical: false)
          Spacer(minLength: 0)
          actions.fixedSize(horizontal: true, vertical: false)
        }
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
          heading
          actions
        }
      }
      if let subtitleText {
        subtitleText
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 16)
  }

  private var heading: some View {
    titleText
      .appFont(fontManager.scaledCustomFont(size: 17, weight: .bold, width: 120, relativeTo: .headline))
      .foregroundStyle(.primary)
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityAddTraits(.isHeader)
  }
}
