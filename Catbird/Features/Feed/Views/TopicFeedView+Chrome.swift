import SwiftUI

// MARK: - Topic Context Header & Tab Bar

struct TopicHeaderContext: Equatable {
  let category: String?
  let eyebrow: String?
  let postCount: Int?

  @MainActor
  static func resolve(for topic: String, appState: AppState) -> TopicHeaderContext? {
    let normalized = topic.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !normalized.isEmpty else { return nil }

    if let trends = appState.trendingTopicMediaStore.cachedTrends(for: appState.userDID)?.trends,
      let match = trends.first(where: {
        $0.topic.lowercased() == normalized || $0.displayName.lowercased() == normalized
      })
    {
      let eyebrow = match.category.map(TrendingTopicCategoryStyle.name(for:))
      let count = match.postCount > 0 ? match.postCount : nil
      if match.category != nil || count != nil {
        return TopicHeaderContext(category: match.category, eyebrow: eyebrow, postCount: count)
      }
    }

    if let clusters = appState.trendingTopicMediaStore.cachedClusterTrends(for: appState.userDID)?.trends,
      let match = clusters.first(where: {
        $0.resolvedDisplayName.lowercased() == normalized || $0.trendId.lowercased() == normalized
      })
    {
      let count = match.metrics.posts6h > 0 ? match.metrics.posts6h : nil
      let badge = match.resolvedCommunityBadge.trimmingCharacters(in: .whitespacesAndNewlines)
      let eyebrow = badge.isEmpty ? match.category.map(TrendingTopicCategoryStyle.name(for:)) : badge
      if match.category != nil || eyebrow != nil || count != nil {
        return TopicHeaderContext(
          category: match.category,
          eyebrow: eyebrow,
          postCount: count
        )
      }
    }
    return nil
  }
}

struct TopicContextHeaderView: View {
  let context: TopicHeaderContext
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(spacing: Space.sm) {
      if context.category != nil || context.eyebrow != nil {
        TrendingTopicCategoryMark(category: context.category, diameter: AvatarSize.xs)
        if let eyebrow = context.eyebrow {
          Text(eyebrow)
            .appFont(AppTextRole.caption.weight(.semibold))
            .foregroundStyle(theme.hue(TrendingTopicCategoryStyle.hue(for: context.category)).ink)
            .lineLimit(1)
        }
      }
      Spacer(minLength: Space.sm)
      if let count = context.postCount {
        let compact = count.formatted(.number.notation(.compactName))
        Text(
          String(
            localized: "\(compact) posts",
            comment: "Compact tabular post count in the topic feed context header"
          )
        )
        .appFont(AppTextRole.caption)
        .monospacedDigit()
        .foregroundStyle(theme.text(.secondary))
        .lineLimit(1)
      }
    }
    .padding(.horizontal, Space.screenMargin)
    .padding(.top, Space.sm)
    .padding(.bottom, Space.xs)
    .accessibilityElement(children: .combine)
  }
}

struct TopicFeedTabBar: View {
  @Binding var selectedTab: TopicFeedView.Tab
  let reduceMotion: Bool
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        ForEach(TopicFeedView.Tab.allCases) { tab in
          let isSelected = selectedTab == tab
          Button {
            guard selectedTab != tab else { return }
            PlatformHaptics.selection()
            Motion.withAnimation(Motion.instant, reduceMotion: reduceMotion) {
              selectedTab = tab
            }
          } label: {
            VStack(spacing: 0) {
              Text(tab.localizedTitle)
                .appFont(
                  isSelected
                    ? AppTextRole.subheadline.weight(.semibold)
                    : AppTextRole.subheadline.weight(.medium)
                )
                .foregroundStyle(isSelected ? theme.text(.primary) : theme.text(.secondary))
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget)
              Rectangle()
                .fill(isSelected ? theme.accentChrome : Color.clear)
                .frame(height: Space.hairline)
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        }
      }
      .padding(.horizontal, Space.screenMargin)
      .catbirdAnimation(Motion.instant, value: selectedTab)

      CatbirdHairline(extent: .fullWidth)
    }
  }
}

struct TopicFeedPager<TopContent: View, LatestContent: View>: View {
  @Binding var selectedTab: TopicFeedView.Tab
  @ViewBuilder let topContent: () -> TopContent
  @ViewBuilder let latestContent: () -> LatestContent

  var body: some View {
    #if os(iOS)
      TabView(selection: $selectedTab) {
        topContent()
          .tag(TopicFeedView.Tab.top)
        latestContent()
          .tag(TopicFeedView.Tab.latest)
      }
      .tabViewStyle(.page(indexDisplayMode: .never))
    #else
      Group {
        switch selectedTab {
        case .top:
          topContent()
        case .latest:
          latestContent()
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    #endif
  }
}

struct TopicFeedInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.toolbarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
