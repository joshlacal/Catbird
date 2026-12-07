import Petrel
import PetrelCatbird
import SwiftUI

/// Modal sheet for inspecting a group's accounts, sample posts, and related groups,
/// built 100% with Catbird Design System (`Core/UI/Kit/`) primitives and `CatbirdSheetChrome`.
struct ScenePeekSheet: View {
  let state: SceneOnboardingViewModel.PeekSheetState
  let selectionWeight: Int
  let memberSections: SceneOnboardingViewModel.PeekMemberSections?
  let lineupHeading: (Int) -> String
  let profilesByDID: [String: HydratedRecommendedProfile]
  let isAccountSelected: (String) -> Bool
  let onTogglePick: () -> Void
  let onToggleBoost: () -> Void
  let onTogglePinAuthor: (String) -> Void
  let onOpenNeighbor: (BlueCatbirdIntelDefs.CommunitySummary) -> Void
  let onMemberAppear: (String) -> Void
  let onClose: () -> Void

  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  @Environment(\.catbirdTheme) private var theme
  /// Profiles opened from account rows push here, so the sheet (and every selection in it)
  /// stays put underneath and Back returns to the preview.
  @State private var path = NavigationPath()

  private var isPicked: Bool { selectionWeight >= 1 }
  private var isBoosted: Bool { selectionWeight >= 2 }

  var body: some View {
    NavigationStack(path: $path) {
      ScrollView(.vertical) {
        LazyVStack(alignment: .leading, spacing: Space.xl) {
          headerCard

          if state.isLoading {
            VStack(spacing: Space.md) {
              BirdSpinner(mood: .thinking)
              Text("Loading sample posts and accounts…")
                .appFont(AppTextRole.subheadline)
                .foregroundStyle(theme.text(.secondary))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Space.x4l)
          } else {
            membersSection
            samplePostsSection
            if !state.neighbors.isEmpty {
              neighborsSection
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Space.screenMargin)
      }
      .background(theme.surface(.canvas))
      .navigationTitle("Group Preview")
      .modifier(PeekInlineToolbarTitleModifier())
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done", action: onClose)
            .accessibilityIdentifier("intel.peek.done")
        }
      }
      .navigationDestination(for: NavigationDestination.self) { destination in
        NavigationHandler.viewForDestination(
          destination,
          path: $path,
          appState: appState,
          selectedTab: tabRoutingBinding
        )
      }
    }
    .accessibilityIdentifier("intel.peek.sheet")
  }

  private var tabRoutingBinding: Binding<Int> {
    Binding(
      get: { sceneContext?.navigationManager.currentTabIndex ?? 0 },
      set: { newTab in
        onClose()
        sceneContext?.navigationManager.updateCurrentTab(newTab)
        sceneContext?.navigationManager.tabSelection?(newTab)
      }
    )
  }

  private var headerCard: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      HStack(spacing: Space.sm) {
        CatbirdBadge(
          Text(verbatim: state.community.sceneTitle),
          systemImage: state.community.symbolName,
          tone: .accent
        )

        Spacer()

        Text("\(state.community.eligibleCount) accounts", comment: "Count of accounts in group preview header.")
          .appFont(AppTextRole.caption.monospaced())
          .foregroundStyle(theme.text(.secondary))
      }

      Text(state.community.title)
        .appFont(AppTextRole.title3.weight(.bold))
        .foregroundStyle(theme.text(.primary))

      Text(state.community.description)
        .appFont(AppTextRole.subheadline)
        .foregroundStyle(theme.text(.secondary))

      if let alreadyFollowing = SceneOnboardingViewModel.alreadyFollowingLine(
        count: state.community.alreadyFollowingCount
      ) {
        Label(alreadyFollowing, systemImage: "person.crop.circle.badge.checkmark")
          .appFont(AppTextRole.footnote.weight(.medium))
          .foregroundStyle(theme.text(.secondary))
          .accessibilityIdentifier("intel.peek.alreadyFollowing")
      }

      HStack(spacing: Space.sm) {
        Button(action: onTogglePick) {
          if isPicked {
            Label {
              Text("Group Selected", comment: "Button state showing group is selected in onboarding.")
            } icon: {
              Image(systemName: "checkmark.circle.fill")
            }
          } else {
            Label {
              Text("Select Group", comment: "Button action to select group in onboarding.")
            } icon: {
              Image(systemName: "plus.circle.fill")
            }
          }
        }
        .buttonStyle(.catbird(isPicked ? .tonal : .primary, size: .md))
        .accessibilityIdentifier("intel.peek.togglePick")

        Button(action: onToggleBoost) {
          if isBoosted {
            Label {
              Text("Priority 2×", comment: "Button state showing group is 2x-weighted.")
            } icon: {
              Image(systemName: "heart.fill")
            }
          } else {
            Label {
              Text("Prioritize 2×", comment: "Button action to 2x-weight group.")
            } icon: {
              Image(systemName: "heart")
            }
          }
        }
        .buttonStyle(.catbird(isBoosted ? .tonal : .outline, size: .md))
        .accessibilityIdentifier("intel.peek.toggleBoost")
      }
    }
    .padding(Space.lg)
    .catbirdGlass(.regular, in: Radius.xl.shape)
  }

  @ViewBuilder
  private var samplePostsSection: some View {
    VStack(alignment: .leading, spacing: Space.md) {
      CatbirdSectionHeader(
        "Recent Public Posts",
        subtitle: "Tap Select Account to opt into following an author"
      )

      if state.posts.isEmpty {
        CatbirdNotice(
          tone: .info,
          message: Text("No recent sample posts cached right now — browse accounts in this group above.")
        )
      } else {
        ForEach(state.posts) { post in
          HydratedPostCardView(
            post: post,
            isPinned: isAccountSelected(post.authorDID),
            onTogglePin: { onTogglePinAuthor(post.authorDID) }
          )
        }
      }
    }
  }

  @ViewBuilder
  private var membersSection: some View {
    if let memberSections {
      ScenePeekMembersSection(
        sections: memberSections,
        lineupHeading: lineupHeading(memberSections.lineup.count),
        profilesByDID: profilesByDID,
        isAccountSelected: isAccountSelected,
        onTogglePinAuthor: onTogglePinAuthor,
        onOpenProfile: { did in path.append(NavigationDestination.profile(did)) },
        onMemberAppear: onMemberAppear
      )
    }
  }

  private var neighborsSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader("Related Groups")

      ScrollView(.horizontal) {
        HStack(spacing: Space.sm) {
          ForEach(state.neighbors, id: \.communityId) { neighbor in
            CatbirdChip(
              title: Text(verbatim: neighbor.title),
              systemImage: neighbor.symbolName,
              size: .sm,
              action: { onOpenNeighbor(neighbor) }
            )
          }
        }
      }
      .scrollIndicators(.hidden)
    }
  }
}

private struct PeekInlineToolbarTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
    content.toolbarTitleDisplayMode(.inline)
    #else
    content
    #endif
  }
}

// MARK: - Shared Hydrated Post Card

struct HydratedPostCardView: View {
  let post: HydratedSamplePost
  let isPinned: Bool
  let onTogglePin: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        if let commTitle = post.communityTitle {
          CatbirdBadge(Text(verbatim: commTitle), systemImage: "sparkles", tone: .accent)
        }
        if let role = post.authorRole {
          CatbirdBadge(Text(role.badgeTitle), tone: .neutral)
        }
        Spacer()
        CatbirdChip(
          title: isPinned
            ? Text("Selected", comment: "Button state showing post author is selected to follow.")
            : Text("Select Account", comment: "Button action to select post author to follow."),
          systemImage: isPinned ? "checkmark.circle.fill" : "plus",
          isSelected: isPinned,
          size: .sm,
          action: onTogglePin
        )
      }
      .padding(.horizontal, Space.md)

      CompactPostCard(
        avatarURL: post.authorAvatarURL,
        displayName: post.authorDisplayName,
        handle: post.authorHandle,
        text: post.text,
        imageURL: post.imageThumbURLs.first,
        did: post.authorDID,
        lineLimit: 5,
        showsChrome: false,
        footer: {
          HStack(spacing: Space.lg) {
            Label {
              Text(post.replyCount, format: .number)
            } icon: {
              Image(systemName: "bubble.left")
            }
            Label {
              Text(post.repostCount, format: .number)
            } icon: {
              Image(systemName: "arrow.2.squarepath")
            }
            Label {
              Text(post.likeCount, format: .number)
            } icon: {
              Image(systemName: "heart")
            }
          }
          .appFont(AppTextRole.caption2.monospaced())
          .foregroundStyle(theme.text(.secondary))
        }
      )
    }
    .padding(.top, Space.md)
    .frame(maxWidth: .infinity, alignment: .leading)
    .catbirdCard(.embed, radius: .lg)
  }
}
