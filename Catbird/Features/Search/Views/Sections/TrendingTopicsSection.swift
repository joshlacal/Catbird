//
//  TrendingTopicsSection.swift
//  Catbird
//
//  Created on 3/9/25.
//

import SwiftUI
import Petrel

/// A section showing trending topics from the Bluesky network and localized communities
struct TrendingTopicsSection: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var catbirdTheme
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

  @State private var copilotItem: TrendingTopicDisplayItem?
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

  private var displayItems: [TrendingTopicDisplayItem] {
    switch effectiveSource {
    case .communities:
      return clusterTrends.map { .community($0) }
    case .global:
      return topics.map { .global($0) }
    }
  }

  private var hasMoreTopics: Bool {
    displayItems.count > maxItems
  }

  private var previewPrefetchIdentity: String {
    let links = displayItems.map(\.previewKey)
    return "\(effectiveSource.rawValue)|" + appState.topicPreviewPrefetchIdentity(links: links)
  }

  private var headerTitle: LocalizedStringResource {
    effectiveSource == .communities
      ? LocalizedStringResource("Trending in Your Communities", comment: "Discovery section header for localized community trends.")
      : LocalizedStringResource("Trending Topics", comment: "Discovery section header for global trending topics.")
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      DiscoverySectionHeader(headerTitle) {
        HStack(spacing: Space.sm) {
          if hasMoreTopics {
            Button(action: onSeeAll) {
              Label("All Topics", systemImage: "chevron.forward")
                .labelStyle(DisclosureLinkLabelStyle())
                .appFont(size: Typography.Size.subheadline, weight: .medium, relativeTo: .subheadline)
                .frame(minHeight: ControlHeight.minHitTarget)
            }
          }
          Menu {
            Button { showHideConfirmation = true } label: {
              Label("Hide Trending Topics…", systemImage: "eye.slash")
            }
          } label: {
            Image(systemName: "ellipsis")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(catbirdTheme.text(.secondary))
              // Trailing, so the dots line up with the arrows of the rows below.
              .frame(width: ControlHeight.minHitTarget, height: ControlHeight.minHitTarget, alignment: .trailing)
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

      if displayItems.isEmpty && isLoading {
        loadingView
      } else if displayItems.isEmpty {
        emptyStateView
      } else {
        topicsListView
      }
    }
    .task(id: previewPrefetchIdentity) {
      switch effectiveSource {
      case .communities:
        appState.prefetchTopicPreviews(clusterTrends: clusterTrends, displayScale: displayScale, owner: .search)
      case .global:
        appState.prefetchTopicPreviews(trends: topics, displayScale: displayScale, owner: .search)
      }
    }
    .onDisappear { appState.cancelTopicPreviewPrefetch(owner: .search) }
    .sheet(isPresented: $isShowingCopilot) {
      if let item = copilotItem {
        CatbirdCopilotSheet(
          context: item.copilotContext,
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
    HStack(spacing: Space.sm) {
      ProgressView()
      Text("Loading trending topics…")
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(catbirdTheme.text(.secondary))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Space.screenMargin)
    .padding(.vertical, Space.md)
  }

  private var emptyStateView: some View {
    Text("No trending topics right now. Pull to refresh.")
      .appFont(AppTextRole.subheadline)
      .foregroundStyle(catbirdTheme.text(.secondary))
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.md)
  }

  private var topicsListView: some View {
    VStack(spacing: 0) {
      ForEach(Array(displayItems.prefix(maxItems).enumerated()), id: \.element.id) { index, item in
        if index > 0 {
          CatbirdHairline(extent: .contentInset())
        }
        topicRow(item: item)
      }
    }
    .background(catbirdTheme.surface(.canvas))
  }

  private func topicRow(item: TrendingTopicDisplayItem) -> some View {
    Button {
      handleSelection(item)
    } label: {
      topicLabel(item)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityHint(item.accessibilityHintText)
    .contentShape(Rectangle())
    .contextMenu {
      if CopilotAvailability.isAvailable {
        Button {
          copilotItem = item
          isShowingCopilot = true
        } label: {
          Label("Ask Catbird", systemImage: "sparkles")
        }
      }
    }
  }

  private func handleSelection(_ item: TrendingTopicDisplayItem) {
    switch item {
    case .community(let trend):
      if let onSelectClusterTrend {
        onSelectClusterTrend(trend)
      } else if let uri = appState.seedClusterTrendFeedPlaceholder(for: trend) {
        sceneContext.navigationManager.navigate(to: .feed(uri), in: 1)
      } else {
        onSelect(trend.resolvedDisplayName)
      }
    case .global(let topic):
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
    }
  }

  /// The leading column holds the category mark (top) and media stack (bottom); title,
  /// description, metadata and "who is chatting" avatars share one leading text edge beside it.
  @ViewBuilder
  private func topicLabel(_ item: TrendingTopicDisplayItem) -> some View {
    Group {
      if dynamicTypeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: Space.sm) {
          topicMedia(item)
          topicText(item)
        }
      } else {
        HStack(alignment: .top, spacing: Space.md) {
          topicMedia(item)
          topicText(item)
            .frame(maxWidth: .infinity, alignment: .leading)
          Image(systemName: "chevron.forward")
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.text(.tertiary))
            .accessibilityHidden(true)
            .padding(.top, Space.xs)
        }
      }
    }
    .padding(.vertical, Space.md)
    .padding(.horizontal, Space.screenMargin)
    .contentShape(Rectangle())
  }

  private func topicMedia(_ item: TrendingTopicDisplayItem) -> some View {
    VStack(alignment: .leading, spacing: Space.md) {
      TrendingTopicCategoryMark(category: item.category, diameter: AvatarSize.md)
      TrendingTopicArtwork(link: item.previewKey, actors: item.seedActors, showParticipants: false)
    }
  }

  private func topicText(_ item: TrendingTopicDisplayItem) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      TrendingTopicHeading(
        title: item.title,
        category: item.category,
        eyebrowOverride: item.eyebrowText,
        showsMark: false
      )
      if item.isHot {
        Label("Trending", systemImage: "flame.fill")
          .appFont(AppTextRole.caption)
          .foregroundStyle(catbirdTheme.semantic(.warning))
      }
      topicDetails(item)
      TrendingTopicParticipants(link: item.previewKey, actors: item.seedActors)
    }
  }

  private func topicDetails(_ item: TrendingTopicDisplayItem) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      if let description = item.description {
        Text(description)
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .lineLimit(nil)
          .fixedSize(horizontal: false, vertical: true)
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Space.md) { topicMetadata(item) }
        VStack(alignment: .leading, spacing: Space.xs) { topicMetadata(item) }
      }
      .appFont(AppTextRole.caption)
      .foregroundStyle(catbirdTheme.text(.secondary))
    }
  }

  @ViewBuilder
  private func topicMetadata(_ item: TrendingTopicDisplayItem) -> some View {
    if item.isCommunity {
      Text(verbatim: ClusterTrendVelocityFormatter.postsLabel(count: item.postCount, locale: locale))
        .fixedSize()
      if let authors = item.authorsCount {
        Text(verbatim: ClusterTrendVelocityFormatter.authorsLabel(count: authors, locale: locale))
          .fixedSize()
      }
      if let lift = item.lift,
         let liftText = ClusterTrendVelocityFormatter.liftBadgeText(lift: lift, locale: locale) {
        Label {
          Text(verbatim: liftText)
        } icon: {
          Image(systemName: "arrow.up.right")
            .accessibilityHidden(true)
        }
        .foregroundStyle(catbirdTheme.accentText)
        .fixedSize()
      }
    } else {
      Text(formatPostCount(item.postCount)).fixedSize()
      if let startedAt = item.startedAt {
        Text(formatTimeSince(startedAt)).fixedSize()
      }
    }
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

/// "See all" links in discovery headings: title first, disclosure chevron trailing.
struct DisclosureLinkLabelStyle: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: Space.xs) {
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
  @Environment(\.catbirdTheme) private var catbirdTheme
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
    VStack(alignment: .leading, spacing: Space.xs) {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .center, spacing: Space.md) {
          heading.fixedSize(horizontal: true, vertical: false)
          Spacer(minLength: 0)
          actions.fixedSize(horizontal: true, vertical: false)
        }
        VStack(alignment: .leading, spacing: Space.xs) {
          heading
          actions
        }
      }
      if let subtitleText {
        subtitleText
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Space.screenMargin)
  }

  private var heading: some View {
    titleText
      .appFont(fontManager.scaledCustomFont(size: 17, weight: .bold, width: 120, relativeTo: .headline))
      .foregroundStyle(catbirdTheme.text(.primary))
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityAddTraits(.isHeader)
  }
}
