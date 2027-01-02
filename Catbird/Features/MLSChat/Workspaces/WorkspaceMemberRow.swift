import SwiftUI

/// One person in the member list, with what the viewer may do about them.
struct WorkspaceMemberRow: View {
  let member: WorkspaceMemberItem
  let isBusy: Bool
  let canRemove: Bool
  let roleChoices: [WorkspaceAssignableRole]
  let onChooseRole: (WorkspaceAssignableRole) -> Void
  let onRemove: () -> Void

  var body: some View {
    WorkspacePersonRow(handle: member.handle, did: member.did) {
      accessories
    }
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      if canRemove {
        Button(role: .destructive, action: onRemove) {
          Label {
            Text("Remove", comment: "Swipe action removing a workspace member.")
          } icon: {
            Image(systemName: "person.badge.minus")
          }
        }
      }
    }
    .contextMenu {
      WorkspaceMemberRoleButtons(choices: roleChoices, onChoose: onChooseRole)
      if canRemove {
        Button(role: .destructive, action: onRemove) {
          Label {
            Text("Remove from Workspace", comment: "Menu action removing a workspace member.")
          } icon: {
            Image(systemName: "person.badge.minus")
          }
        }
      }
    }
    .accessibilityIdentifier("workspaces.members.row.\(member.did)")
  }

  @ViewBuilder
  private var accessories: some View {
    if member.isAdmin {
      CatbirdBadge(
        Text(verbatim: WorkspaceMembersView.roleLabel(member.roles)),
        systemImage: "crown.fill",
        tone: .accent
      )
    }
    if isBusy {
      BirdSpinner(size: AvatarSize.xs)
    } else {
      if !roleChoices.isEmpty {
        WorkspaceMemberRoleMenu(choices: roleChoices, onChoose: onChooseRole)
          .accessibilityIdentifier("workspaces.members.role.\(member.did)")
      }
      if canRemove {
        CatbirdIconButton(
          systemImage: "person.badge.minus",
          label: Text("Remove from Workspace", comment: "Button removing a workspace member."),
          style: .quiet,
          action: onRemove
        )
        .accessibilityIdentifier("workspaces.members.remove.\(member.did)")
      }
    }
  }
}
