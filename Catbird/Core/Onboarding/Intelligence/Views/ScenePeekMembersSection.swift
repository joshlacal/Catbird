import Petrel
import PetrelCatbird
import SwiftUI

/// Opt-in member sections inside `ScenePeekSheet`, built 100% on Catbird Design System (`Core/UI/Kit/`)
/// primitives (`CatbirdSectionHeader`, `CatbirdAvatar`, `CatbirdBadge`, `CatbirdChip`, `.catbirdCard`).
struct ScenePeekMembersSection: View {
  let sections: SceneOnboardingViewModel.PeekMemberSections
  let lineupHeading: String
  let profilesByDID: [String: HydratedRecommendedProfile]
  let isAccountSelected: (String) -> Bool
  let onTogglePinAuthor: (String) -> Void
  let onMemberAppear: (String) -> Void

  var body: some View {
    if sections.lineupCount != nil {
      if !sections.lineup.isEmpty {
        memberGroup(
          title: lineupHeading,
          subtitle: String(
            localized: "Accounts are opt-in — tap Select on any account you want to follow.",
            comment: "Caption under the top accounts section inside the group preview sheet."
          ),
          members: sections.lineup,
          identifier: "intel.peek.lineupMembers"
        )
      }
      if !sections.more.isEmpty {
        memberGroup(
          title: String(
            localized: "More in this group",
            comment: "Section heading for additional accounts in the group."
          ),
          subtitle: nil,
          members: sections.more,
          identifier: "intel.peek.moreMembers"
        )
      }
    } else if !sections.more.isEmpty {
      memberGroup(
        title: String(
          localized: "Accounts in this group",
          comment: "Section heading for group members when no split size is reported."
        ),
        subtitle: String(
          localized: "Accounts are opt-in — tap Select on any account you want to follow.",
          comment: "Caption explaining opt-in account selection in group preview."
        ),
        members: sections.more,
        identifier: "intel.peek.members"
      )
    }
  }

  private func memberGroup(
    title: String,
    subtitle: String?,
    members: [BlueCatbirdIntelDefs.CommunityMemberRef],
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
          isPinned: isAccountSelected(didString),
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
  let isPinned: Bool
  let onTogglePin: () -> Void

  @Environment(\.catbirdTheme) private var theme

  private var role: CommunityRole { CommunityRole(rawRole: member.role) }
  private var displayName: String {
    profile?.displayName ?? String(
      localized: "Account",
      comment: "Fallback display name for a group member whose profile is loading."
    )
  }

  var body: some View {
    HStack(alignment: .top, spacing: Space.md) {
      CatbirdAvatar(
        url: profile?.avatarURL,
        displayName: profile?.displayName,
        handle: profile?.handle,
        size: AvatarSize.md,
        did: member.did.didString()
      )

      VStack(alignment: .leading, spacing: Space.xs) {
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(displayName)
            .appFont(AppTextRole.subheadline.weight(.semibold))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)

          if let handle = profile?.handle {
            Text(verbatim: "@\(handle)")
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(1)
          }

          Text(member.whyPicked)
            .appFont(AppTextRole.caption2)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
        }

        CatbirdBadge(Text(role.badgeTitle), tone: .accent)
      }
      .accessibilityElement(children: .combine)

      Spacer(minLength: Space.xs)

      CatbirdChip(
        title: isPinned
          ? Text("Selected", comment: "Button state showing account is selected to follow.")
          : Text("Select", comment: "Button action to select an account to follow."),
        systemImage: isPinned ? "checkmark.circle.fill" : "plus",
        isSelected: isPinned,
        size: .sm,
        action: onTogglePin
      )
      .accessibilityLabel(
        isPinned
          ? Text("Deselect \(displayName)", comment: "Accessibility action to deselect an account — variable is display name.")
          : Text("Select \(displayName)", comment: "Accessibility action to select an account — variable is display name.")
      )
    }
    .padding(Space.md)
    .catbirdCard(.panel)
  }
}
