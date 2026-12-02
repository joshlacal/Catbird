import Petrel
import PetrelCatbird
import SwiftUI

/// Member sections inside `ScenePeekSheet`, built 100% on Catbird Design System (`Core/UI/Kit/`)
/// primitives (`CatbirdSectionHeader`, `CatbirdAvatar`, `CatbirdBadge`, `CatbirdChip`, `.catbirdCard`).
struct ScenePeekMembersSection: View {
  let sections: SceneOnboardingViewModel.PeekMemberSections
  let isScenePicked: Bool
  let lineupHeading: String
  let profilesByDID: [String: HydratedRecommendedProfile]
  let isAuthorPinned: (String) -> Bool
  let onTogglePinAuthor: (String) -> Void
  let onMemberAppear: (String) -> Void

  var body: some View {
    if sections.lineupCount != nil {
      if !sections.lineup.isEmpty {
        memberGroup(
          title: lineupHeading,
          subtitle: String(
            localized: "Top voices from this scene considered for your setup.",
            comment: "Caption under the lineup accounts section inside the scene peek sheet."
          ),
          members: sections.lineup,
          inLineup: isScenePicked,
          identifier: "intel.peek.lineupMembers"
        )
      }
      if !sections.more.isEmpty {
        memberGroup(
          title: String(
            localized: "More from this scene",
            comment: "Section heading for additional community members beyond the default lineup."
          ),
          subtitle: String(
            localized: "Pin anyone here to include them too.",
            comment: "Caption explaining how to pin additional scene members."
          ),
          members: sections.more,
          inLineup: false,
          identifier: "intel.peek.moreMembers"
        )
      }
    } else if !sections.more.isEmpty {
      memberGroup(
        title: String(
          localized: "Representative Voices by Role",
          comment: "Section heading for scene members when no fixed lineup count is reported."
        ),
        subtitle: nil,
        members: sections.more,
        inLineup: false,
        identifier: "intel.peek.members"
      )
    }
  }

  private func memberGroup(
    title: String,
    subtitle: String?,
    members: [BlueCatbirdIntelDefs.CommunityMemberRef],
    inLineup: Bool,
    identifier: String
  ) -> some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdSectionHeader(
        title: Text(verbatim: title),
        subtitle: subtitle.map { Text(verbatim: $0) }
      )

      ForEach(members, id: \.did) { member in
        let didString = member.did.didString()
        ScenePeekMemberRow(
          member: member,
          profile: profilesByDID[didString],
          inLineup: inLineup,
          isPinned: isAuthorPinned(didString),
          onTogglePin: { onTogglePinAuthor(didString) }
        )
        .onAppear { onMemberAppear(didString) }
      }
    }
    .accessibilityIdentifier(identifier)
  }
}

struct ScenePeekMemberRow: View {
  let member: BlueCatbirdIntelDefs.CommunityMemberRef
  let profile: HydratedRecommendedProfile?
  let inLineup: Bool
  let isPinned: Bool
  let onTogglePin: () -> Void

  @Environment(\.catbirdTheme) private var theme

  private var role: CommunityRole { CommunityRole(rawRole: member.role) }
  private var tierLabel: String? { SceneOnboardingViewModel.tierLabel(member.tier) }
  private var displayName: String {
    profile?.displayName ?? String(
      localized: "Community Creator",
      comment: "Fallback display name for a community member whose profile is loading."
    )
  }

  var body: some View {
    HStack(spacing: Space.md) {
      CatbirdAvatar(
        url: profile?.avatarURL,
        displayName: profile?.displayName,
        handle: profile?.handle,
        size: AvatarSize.md,
        did: member.did.didString()
      )

      VStack(alignment: .leading, spacing: Space.hairline) {
        HStack(spacing: Space.xs) {
          Text(displayName)
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
          CatbirdBadge(Text(role.badgeTitle), tone: .accent)
            .fixedSize()
          if let tierLabel {
            CatbirdBadge(Text(tierLabel), tone: .neutral)
              .fixedSize()
          }
        }
        if let handle = profile?.handle {
          Text(verbatim: "@\(handle)")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
        }
        Text(member.whyPicked)
          .appFont(AppTextRole.caption2)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)
      }
      .accessibilityElement(children: .combine)

      Spacer(minLength: Space.xs)

      trailingAccessory
    }
    .padding(Space.md)
    .catbirdCard(.panel)
  }

  @ViewBuilder
  private var trailingAccessory: some View {
    if inLineup {
      Image(systemName: "checkmark.circle.fill")
        .appFont(AppTextRole.title3)
        .foregroundStyle(theme.accentChrome)
        .accessibilityLabel(
          Text("In your lineup", comment: "Accessibility label indicating member is already included in the starting lineup.")
        )
    } else {
      CatbirdChip(
        title: isPinned
          ? Text("Pinned", comment: "Button state showing creator is pinned into the starting lineup.")
          : Text("Pin", comment: "Button action to pin a creator into the starting lineup."),
        systemImage: isPinned ? "pin.fill" : "pin",
        isSelected: isPinned,
        size: .sm,
        action: onTogglePin
      )
      .accessibilityLabel(
        isPinned
          ? Text("Unpin \(displayName)", comment: "Accessibility action to unpin a creator — variable is display name.")
          : Text("Pin \(displayName)", comment: "Accessibility action to pin a creator — variable is display name.")
      )
    }
  }
}
