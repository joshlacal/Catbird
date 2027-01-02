import SwiftUI

extension WorkspaceAssignableRole {
  var makeTitle: Text {
    switch self {
    case .admin: Text("Make Admin", comment: "Menu action giving a workspace member the admin role.")
    case .moderator:
      Text("Make Moderator", comment: "Menu action giving a workspace member the moderator role.")
    case .member: Text("Make Member", comment: "Menu action making someone an ordinary workspace member.")
    }
  }

  var symbol: String {
    switch self {
    case .admin: "crown"
    case .moderator: "shield"
    case .member: "person"
    }
  }
}

/// The role entries of a member's menu.
struct WorkspaceMemberRoleButtons: View {
  let choices: [WorkspaceAssignableRole]
  let onChoose: (WorkspaceAssignableRole) -> Void

  var body: some View {
    ForEach(choices) { role in
      Button {
        onChoose(role)
      } label: {
        Label {
          role.makeTitle
        } icon: {
          Image(systemName: role.symbol)
        }
      }
    }
  }
}

/// The button on a member row that opens the role menu.
struct WorkspaceMemberRoleMenu: View {
  @Environment(\.catbirdTheme) private var theme

  let choices: [WorkspaceAssignableRole]
  let onChoose: (WorkspaceAssignableRole) -> Void

  var body: some View {
    Menu {
      WorkspaceMemberRoleButtons(choices: choices, onChoose: onChoose)
    } label: {
      Image(systemName: "ellipsis.circle")
        .catbirdSymbol(.row)
        .foregroundStyle(theme.text(.secondary))
        .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
        .contentShape(.rect)
    }
    .accessibilityLabel(Text("Change Role", comment: "Button opening the role menu of a workspace member."))
  }
}

/// A role an admin picked for someone, not yet saved.
struct WorkspaceRoleChange: Identifiable {
  let member: WorkspaceMemberItem
  let role: WorkspaceAssignableRole
  var id: String { "\(member.did)/\(role.rawValue)" }
}

/// Asks before an admin gives up their own role.
private struct WorkspaceOwnRoleConfirmation: ViewModifier {
  @Binding var change: WorkspaceRoleChange?
  let onConfirm: (WorkspaceRoleChange) -> Void

  func body(content: Content) -> some View {
    content.confirmationDialog(
      Text("Change Your Own Role?", comment: "Title confirming an admin changing their own role."),
      isPresented: Binding(
        get: { change != nil },
        set: { if !$0 { change = nil } }
      ),
      titleVisibility: .visible,
      presenting: change
    ) { pending in
      Button(role: .destructive) {
        onConfirm(pending)
      } label: {
        pending.role.makeTitle
      }
    } message: { _ in
      Text(
        "You stop being an admin. Another admin would have to give the role back.",
        comment: "Explains an admin giving up their own role."
      )
    }
  }
}

extension View {
  func workspaceOwnRoleConfirmation(
    _ change: Binding<WorkspaceRoleChange?>,
    onConfirm: @escaping (WorkspaceRoleChange) -> Void
  ) -> some View {
    modifier(WorkspaceOwnRoleConfirmation(change: change, onConfirm: onConfirm))
  }
}
