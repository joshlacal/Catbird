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
  @Environment(\.displayScale) private var displayScale

  let topics: [AppBskyUnspeccedDefs.TrendView]
  let isLoading: Bool
  let onSelect: (String) -> Void
  let onSelectTopic: ((AppBskyUnspeccedDefs.TrendView) -> Void)?
  let onSeeAll: () -> Void
  let maxItems: Int
  let clusterTrends: [ClusterTrendItem]
  // periphery:ignore - read on macOS; the Periphery scan builds for iOS.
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

  var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      DiscoverySectionHeader(headerTitle) {
        HStack(spacing: Space.sm) {
          if hasMoreTopics { allTopicsButton }
          #if os(macOS)
            topicOptions.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
          #else
            topicOptions
          #endif
        }
      }

      if showSourceBar {
        ClusterTrendSourceBar(selectedSource: effectiveSource) { source in
          onSelectSource?(source)
        }
        #if os(iOS)
          if !displayItems.isEmpty {
            Text(effectiveSource.trendSourceDescription)
              .appFont(AppTextRole.footnote)
              .foregroundStyle(catbirdTheme.text(.secondary))
              .padding(.horizontal, Space.screenMargin)
          }
        #endif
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

  private var allTopicsButton: some View {
    Button(action: onSeeAll) {
      Label("All Topics", systemImage: "chevron.forward")
        .labelStyle(DisclosureLinkLabelStyle())
        .appFont(AppTextRole.subheadline.weight(.medium))
        .frame(minHeight: ControlHeight.minHitTarget)
    }
  }

  private var topicOptions: some View {
    Menu {
      Button {
        showHideConfirmation = true
      } label: {
        Label("Hide Trending Topics…", systemImage: "eye.slash")
      }
    } label: {
      #if os(macOS)
        CatbirdIconCircleLabel(systemImage: "ellipsis", size: .sm, style: .muted)
      #else
        Image(systemName: "ellipsis")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(catbirdTheme.text(.secondary))
          // Trailing, so the dots line up with the arrows of the rows below.
          .frame(width: ControlHeight.minHitTarget, height: ControlHeight.minHitTarget, alignment: .trailing)
          .contentShape(Rectangle())
      #endif
    }
    .accessibilityLabel("Trending topic options")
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

  private var emptyMessage: LocalizedStringResource {
    #if os(iOS)
      if showSourceBar, !topics.isEmpty || !clusterTrends.isEmpty {
        return effectiveSource.emptyTrendsMessage
      }
    #endif
    return "No trending topics right now. Pull to refresh."
  }

  private var emptyStateView: some View {
    Text(emptyMessage)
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
      TrendingTopicRowLabel(item: item)
    }
    .buttonStyle(TrendingTopicRowButtonStyle())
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
      CommunityTrendNavigation.open(
        trend, displayed: clusterTrends, appState: appState, scene: sceneContext, onSelect: onSelectClusterTrend)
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
          headerActions.fixedSize(horizontal: true, vertical: false)
        }
        VStack(alignment: .leading, spacing: Space.xs) {
          heading
          headerActions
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

  private var headerActions: some View {
    #if os(macOS)
      actions.buttonStyle(.catbird(.tonal, size: .sm))
    #else
      actions
    #endif
  }

  private var heading: some View {
    titleText
      .appFont(AppTextRole.sectionHeading)
      .foregroundStyle(catbirdTheme.text(.primary))
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityAddTraits(.isHeader)
  }
}

extension TrendingTopicsSection {
  private var effectiveSource: TrendingTopicsSource {
    #if os(iOS)
      selectedSource
    #else
      ClusterTrendFilter.effectiveSource(
        requested: selectedSource,
        clusterTrends: clusterTrends,
        isClusterTrendsAvailable: isClusterTrendsAvailable
      )
    #endif
  }

  private var showSourceBar: Bool {
    #if os(iOS)
      onSelectSource != nil
    #else
      isClusterTrendsAvailable && !clusterTrends.isEmpty
    #endif
  }

  private var headerTitle: LocalizedStringResource {
    #if os(iOS)
      return effectiveSource == .communities ? "Community trends" : "Global trends"
    #else
      return effectiveSource == .communities
        ? LocalizedStringResource(
          "Trending in Your Communities", comment: "Discovery section header for localized community trends.")
        : LocalizedStringResource("Trending Topics", comment: "Discovery section header for global trending topics.")
    #endif
  }
}

@MainActor
enum CommunityTrendNavigation {
  static func open(
    _ trend: ClusterTrendItem, displayed: [ClusterTrendItem], appState: AppState, scene: SceneNavigationContext,
    onSelect: ((ClusterTrendItem) -> Void)? = nil
  ) {
    guard !scene.isInvalidated, !appState.isAccountSwitchSuspended, scene.accountDID == appState.userDID else { return }
    guard displayed.contains(trend), TrendingFeedContent.seedCachedClusterTrends(appState: appState).contains(trend),
      let uri = trend.verifiedTrendFeedURI
    else {
      appState.toastManager.show(
        ToastItem(
          message: String(localized: "This topic is unavailable. Pull to refresh in Search."), icon: "arrow.clockwise"))
      return
    }
    if let onSelect {
      onSelect(trend)
    } else {
      appState.seedClusterTrendFeedPlaceholder(for: trend)
      scene.navigationManager.navigate(to: .feed(uri), in: 1)
    }
  }
}
