//
//  SuggestedProfilesSection.swift
//  Catbird
//
//  Explore Suggested Accounts with Interest Tabs (G04).
//

import NukeUI
import OSLog
import Petrel
import SwiftUI

/// A section displaying suggested profiles categorized by interest tabs (G04).
public struct SuggestedProfilesSection: View {
  public let profiles: [AppBskyActorDefs.ProfileView]
  public let selectedCategory: String?
  public let userInterests: [String]
  public let isLoading: Bool
  public let onSelectCategory: (String?) -> Void
  public let onSelectProfile: (AppBskyActorDefs.ProfileView) -> Void
  public let onRefresh: () -> Void

  @Environment(AppState.self) private var appState
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  /// Bluesky interest ids, as `getSuggestedUsers` expects them.
  public static let standardCategories: [String] = [
    "art",
    "gaming",
    "sports",
    "music",
    "politics",
    "photography",
    "science",
    "news",
    "tech",
  ]

  public init(
    profiles: [AppBskyActorDefs.ProfileView],
    selectedCategory: String? = nil,
    userInterests: [String] = [],
    isLoading: Bool = false,
    onSelectCategory: @escaping (String?) -> Void,
    onSelectProfile: @escaping (AppBskyActorDefs.ProfileView) -> Void,
    onRefresh: @escaping () -> Void
  ) {
    self.profiles = profiles
    self.selectedCategory = selectedCategory
    self.userInterests = userInterests
    self.isLoading = isLoading
    self.onSelectCategory = onSelectCategory
    self.onSelectProfile = onSelectProfile
    self.onRefresh = onRefresh
  }

  /// Category tabs with "For You" first, followed by user interests boosted, then standard categories.
  private var allCategories: [String?] {
    var categories: [String?] = [nil]  // nil represents "For You"

    var seen = Set<String>()

    // Boosted user interests
    for interest in userInterests {
      let id = BlueskyInterest.normalize(interest)?.rawValue
        ?? interest.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if !id.isEmpty && !seen.contains(id) {
        categories.append(id)
        seen.insert(id)
      }
    }

    // Standard categories
    for cat in Self.standardCategories {
      if !seen.contains(cat.lowercased()) {
        categories.append(cat)
        seen.insert(cat.lowercased())
      }
    }

    return categories
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      headerView
      categoryTabBar
      contentArea
    }
  }

  private var headerView: some View {
    DiscoverySectionHeader("Suggested Accounts", subtitle: "Find your people, one interest at a time.") {
      Button(action: onRefresh) {
        Image(systemName: "arrow.clockwise")
          .appFont(AppTextRole.subheadline)
          .frame(width: 44, height: 44)
          .contentShape(Rectangle())
      }
      .disabled(isLoading)
      .accessibilityLabel("Refresh suggested accounts")
    }
  }

  private var categoryTabBar: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.sm) {
        ForEach(allCategories, id: \.self) { category in
          categoryPill(category)
        }
      }
      .padding(.horizontal)
    }
  }

  private func categoryPill(_ category: String?) -> some View {
    let isSelected = (selectedCategory?.lowercased() == category?.lowercased())
    let title = category.map { BlueskyInterest(rawValue: $0)?.displayName ?? $0.localizedCapitalized }
      ?? String(localized: "For You", comment: "Suggested accounts category tab for personalized recommendations")

    return CatbirdChip(title: Text(title), isSelected: isSelected) {
      onSelectCategory(category)
    }
  }

  @ViewBuilder
  private var contentArea: some View {
    if isLoading && profiles.isEmpty {
      VStack(spacing: Space.md) {
        ProgressView()
          .scaleEffect(1.1)
        Text("Loading accounts…")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, Space.xxl)
      .background(Color.dynamicSecondaryBackground(appState.themeManager, currentScheme: colorScheme))
      .catbirdClip(.md)
      .padding(.horizontal)
    } else if profiles.isEmpty {
      VStack(spacing: Space.sm) {
        Image(systemName: "person.slash")
          .appFont(size: 28, weight: .regular, relativeTo: .title)
          .foregroundStyle(.secondary)
        Text("No suggestions right now")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(.secondary)
        Button("Try Again", action: onRefresh)
          .buttonStyle(.catbird(.tonal, size: .sm))
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, Space.xl)
      .background(Color.dynamicSecondaryBackground(appState.themeManager, currentScheme: colorScheme))
      .catbirdClip(.md)
      .padding(.horizontal)
    } else {
      VStack(spacing: 0) {
        ForEach(Array(profiles.prefix(5).enumerated()), id: \.element.did) { index, profile in
          if index > 0 { Divider() }
          profileCard(profile: profile)
        }
      }
    }
  }

  private func profileCard(profile: AppBskyActorDefs.ProfileView) -> some View {
    let layout = dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.md))
      : AnyLayout(HStackLayout(alignment: .center, spacing: Space.md))

    return layout {
      Button { onSelectProfile(profile) } label: {
        HStack(alignment: .top, spacing: Space.md) {
          AsyncProfileImage(
            url: URL(string: profile.avatar?.uriString() ?? ""),
            displayName: profile.displayName,
            handle: profile.handle.description,
            size: 48,
            did: profile.did.didString(),
            labels: profile.labels
          )
          VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
              Text(profile.displayName ?? profile.handle.description)
                .appFont(size: Typography.Size.body, weight: .semibold, relativeTo: .body)
                .foregroundStyle(.primary)
                .lineLimit(2)
              if let badgeKind = VerificationBadge.kind(for: profile.verification, did: profile.did) {
                VerificationBadgeView(kind: badgeKind).appFont(AppTextRole.caption)
              }
            }
            Text(verbatim: "@\(profile.handle)")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
            if let description = profile.description, !description.isEmpty {
              Text(description)
                .appFont(AppTextRole.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .multilineTextAlignment(.leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityHint("Open profile")

      // Keep Follow outside the profile-navigation button so each action has its own hit target.
      EnhancedFollowButton(profile: profile)
    }
    .padding(.horizontal, Space.lg)
    .padding(.vertical, Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
