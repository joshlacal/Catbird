import CatbirdMLSCore
import SwiftUI

/// The row under the channel list that takes an admin to where channels are added and people
/// are let in. Members who can't manage the workspace don't see it.
struct WorkspaceSidebarAdminRow: View {
  @Environment(\.catbirdTheme) private var theme

  let workspace: WorkspaceSummary
  let onOpen: (WorkspaceSummary) -> Void

  private var canManage: Bool {
    workspace.viewerMlsRole == .admin || workspace.viewerMlsRole == .moderator
  }

  var body: some View {
    if canManage {
      Button {
        onOpen(workspace)
      } label: {
        HStack(spacing: Space.sm) {
          Image(systemName: "plus.circle")
            .catbirdSymbol(.row)
            .accessibilityHidden(true)
          Text("Add Channels and People", comment: "Row under the channel list that opens workspace settings.")
            .appFont(AppTextRole.subheadline)
          Spacer(minLength: Space.xs)
        }
        .foregroundStyle(theme.text(.secondary))
        .padding(.horizontal, Space.md)
        .frame(minHeight: ControlHeight.minHitTarget)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .padding(.horizontal, Space.sm)
      .accessibilityIdentifier("workspaces.sidebar.addChannelsAndPeople")
    }
  }
}
