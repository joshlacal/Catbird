//
//  ClusterTrendingTopicsView.swift
//  Catbird
//
//  Localized "Trending in Your Communities" source bar and trend list,
//  built strictly on CatbirdTokens, CatbirdTheme, AppTextRole, and Kit primitives.
//

import SwiftUI
import Petrel

// MARK: - Velocity Formatting

enum ClusterTrendVelocityFormatter {
  static func compactCount(_ count: Int) -> String {
    if count >= 1_000_000 {
      return String(format: "%.1fM", Double(count) / 1_000_000.0)
    } else if count >= 1_000 {
      return String(format: "%.1fK", Double(count) / 1_000.0)
    } else {
      return "\(max(0, count))"
    }
  }

  static func postsLabel(count: Int, locale: Locale = .current) -> String {
    let formatted = compactCount(count)
    var resource = LocalizedStringResource(
      "\(formatted) posts",
      comment: "Post velocity count for a localized community trend."
    )
    resource.locale = locale
    return String(localized: resource)
  }

  static func authorsLabel(count: Int, locale: Locale = .current) -> String {
    let formatted = compactCount(count)
    var resource = LocalizedStringResource(
      "\(formatted) people",
      comment: "Unique author velocity count for a localized community trend."
    )
    resource.locale = locale
    return String(localized: resource)
  }

  static func liftBadgeText(lift: Double, locale: Locale = .current) -> String? {
    guard lift >= 2.0 else { return nil }
    let multiplier = String(format: "%.1f", lift)
    var resource = LocalizedStringResource(
      "\(multiplier)× usual",
      comment: "Velocity multiplier showing how much faster a community trend is growing compared to baseline."
    )
    resource.locale = locale
    return String(localized: resource)
  }
}

// MARK: - Source Switcher Bar

struct ClusterTrendSourceBar: View {
  let selectedSource: TrendingTopicsSource
  let onSelect: (TrendingTopicsSource) -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.sm) {
        CatbirdChip(
          title: LocalizedStringKey("Your Communities"),
          systemImage: "sparkles",
          isSelected: selectedSource == .communities,
          size: .sm
        ) {
          Motion.withAnimation(.instant, reduceMotion: reduceMotion) {
            onSelect(.communities)
          }
        }
        CatbirdChip(
          title: LocalizedStringKey("Global"),
          systemImage: "globe",
          isSelected: selectedSource == .global,
          size: .sm
        ) {
          Motion.withAnimation(.instant, reduceMotion: reduceMotion) {
            onSelect(.global)
          }
        }
      }
      .padding(.horizontal, Space.screenMargin)
    }
  }
}

// MARK: - Localized Cluster Trends List

struct ClusterTrendsListView: View {
  let trends: [ClusterTrendItem]
  let maxItems: Int
  let onSelect: (ClusterTrendItem) -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    VStack(spacing: 0) {
      ForEach(Array(trends.prefix(maxItems).enumerated()), id: \.element.id) { index, trend in
        if index > 0 {
          CatbirdHairline(extent: .contentInset())
        }
        ClusterTrendRow(trend: trend, onSelect: onSelect)
      }
    }
    .background(catbirdTheme.surface(.canvas))
  }
}

// MARK: - Single Cluster Trend Row

private struct ClusterTrendRow: View {
  let trend: ClusterTrendItem
  let onSelect: (ClusterTrendItem) -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.locale) private var locale

  private var badgeTone: CatbirdTone {
    switch trend.trendScope {
    case .community:
      return .accent
    case .sceneRollup, .scene:
      return .info
    case .unknown:
      return .neutral
    }
  }

  private var badgeSymbol: String {
    switch trend.trendScope {
    case .community:
      return "person.2.fill"
    case .sceneRollup, .scene:
      return "sparkles"
    case .unknown:
      return "tag.fill"
    }
  }

  var body: some View {
    Button {
      onSelect(trend)
    } label: {
      HStack(alignment: .top, spacing: Space.md) {
        VStack(alignment: .leading, spacing: Space.sm) {
          badgeHeader
          Text(verbatim: trend.resolvedDisplayName)
            .appFont(AppTextRole.headline)
            .foregroundStyle(catbirdTheme.text(.primary))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)

          if let description = TrendingTopicPresentation.description(for: trend) {
            Text(verbatim: description)
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(catbirdTheme.text(.secondary))
              .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
              .multilineTextAlignment(.leading)
              .fixedSize(horizontal: false, vertical: true)
          }

          velocityRow
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        Image(systemName: "chevron.forward")
          .appFont(AppTextRole.caption)
          .foregroundStyle(catbirdTheme.text(.tertiary))
          .padding(.top, Space.xs)
          .accessibilityHidden(true)
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.md)
      .frame(minHeight: ControlHeight.minHitTarget, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .combine)
    .accessibilityHint(
      Text(
        "Open posts trending in \(trend.resolvedCommunityBadge)",
        comment: "Accessibility hint for a localized community trending topic row."
      )
    )
  }

  @ViewBuilder
  private var badgeHeader: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Space.xs) {
        communityBadge
        alsoTrendingBadge
      }
      VStack(alignment: .leading, spacing: Space.xs) {
        communityBadge
        alsoTrendingBadge
      }
    }
  }

  private var communityBadge: some View {
    CatbirdBadge(
      Text(verbatim: trend.resolvedCommunityBadge),
      systemImage: badgeSymbol,
      tone: badgeTone
    )
  }

  @ViewBuilder
  private var alsoTrendingBadge: some View {
    if !trend.alsoTrendingInCommunityIds.isEmpty {
      let extraCount = trend.alsoTrendingInCommunityIds.count
      CatbirdBadge(
        Text(
          "+\(extraCount) more",
          comment: "Badge indicating a trend is also active in additional communities."
        ),
        tone: .neutral
      )
    }
  }

  private var velocityRow: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: Space.sm) {
        velocityItems
      }
      VStack(alignment: .leading, spacing: Space.xs) {
        velocityItems
      }
    }
    .appFont(AppTextRole.caption)
    .foregroundStyle(catbirdTheme.text(.secondary))
  }

  @ViewBuilder
  private var velocityItems: some View {
    Text(verbatim: ClusterTrendVelocityFormatter.postsLabel(count: trend.metrics.posts6h, locale: locale))
      .fixedSize()
    Text(verbatim: ClusterTrendVelocityFormatter.authorsLabel(count: trend.metrics.authors6h, locale: locale))
      .fixedSize()
    if let liftText = ClusterTrendVelocityFormatter.liftBadgeText(lift: trend.metrics.lift, locale: locale) {
      Label {
        Text(verbatim: liftText)
      } icon: {
        Image(systemName: "arrow.up.right")
          .accessibilityHidden(true)
      }
      .foregroundStyle(catbirdTheme.accentText)
      .fixedSize()
    }
  }
}
