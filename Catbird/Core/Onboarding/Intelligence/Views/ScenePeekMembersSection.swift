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
  let onOpenProfile: (String) -> Void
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
          onTogglePin: { onTogglePinAuthor(didString) },
          onOpenProfile: { onOpenProfile(didString) }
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
  let onOpenProfile: () -> Void

  @Environment(\.catbirdTheme) private var theme

  private var role: CommunityRole { CommunityRole(rawRole: member.role) }
  private var displayName: String {
    profile?.displayName ?? String(
      localized: "Account",
      comment: "Fallback display name for a group member whose profile is loading."
    )
  }
  private var bio: String? {
    guard let bio = profile?.bio, !bio.isEmpty else { return nil }
    return bio
  }

  var body: some View {
    HStack(alignment: .top, spacing: Space.md) {
      Button(action: onOpenProfile) {
        identity
      }
      .buttonStyle(.plain)
      .accessibilityHint(
        Text("Opens profile. Touch and hold to preview.", comment: "Accessibility hint on an account row in the group preview sheet.")
      )
      .accessibilityIdentifier("intel.peek.member.open")
      .contextMenu {
        Button(action: onOpenProfile) {
          Label {
            Text("View Profile", comment: "Context menu action on a group member that opens their profile.")
          } icon: {
            Image(systemName: "person.crop.circle")
          }
        }
        Button(action: onTogglePin) {
          if isPinned {
            Label {
              Text("Deselect", comment: "Context menu action that deselects an account in the group preview.")
            } icon: {
              Image(systemName: "minus.circle")
            }
          } else {
            Label {
              Text("Select", comment: "Context menu action that selects an account in the group preview.")
            } icon: {
              Image(systemName: "plus.circle")
            }
          }
        }
      } preview: {
        ScenePeekProfilePreview(member: member, profile: profile, displayName: displayName)
          .environment(\.catbirdTheme, theme)
      }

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

  private var identity: some View {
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
        }

        if let bio {
          Text(verbatim: bio)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.primary))
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
        }

        Text(member.whyPicked)
          .appFont(AppTextRole.caption2)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)

        CatbirdBadge(Text(role.badgeTitle), tone: .accent)
      }
      .accessibilityElement(children: .combine)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
  }
}
