import CatbirdMLSCore
import SwiftUI

/// The people part of Workspace Settings: the member list and how to bring someone in.
struct WorkspacePeopleSection: View {
  @Environment(\.catbirdTheme) private var theme

  @Bindable var store: WorkspaceStore
  let workspace: WorkspaceSummary
  let canManage: Bool

  private var shareText: String? {
    guard let handle = GroupSessionPresentation.sanitizedHandle(workspace.handle) else { return nil }
    return Self.inviteText(workspaceName: workspace.displayName, handle: handle)
  }

  var body: some View {
    Section {
      NavigationLink {
        WorkspaceMembersView(store: store, workspace: workspace, canManage: canManage)
      } label: {
        Label {
          Text("Members", comment: "Row opening the workspace member list.")
            .appFont(AppTextRole.body)
            .foregroundStyle(theme.text(.primary))
        } icon: {
          Image(systemName: "person.2")
            .foregroundStyle(theme.accentText)
        }
      }
      .accessibilityIdentifier("workspaces.settings.members")

      if let shareText {
        ShareLink(item: shareText) {
          Label {
            Text("Invite People", comment: "Row sharing how to join the workspace.")
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.primary))
          } icon: {
            Image(systemName: "square.and.arrow.up")
              .foregroundStyle(theme.accentText)
          }
        }
        .accessibilityIdentifier("workspaces.settings.invite")
      }
    } header: {
      CatbirdSectionHeader("People")
    } footer: {
      Text(footerText)
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
    }
  }

  private var footerText: String {
    canManage
      ? String(
        localized: "People join with the workspace handle. If it asks for approval, approve them in Members.",
        comment: "Footer for admins under the workspace People section."
      )
      : String(
        localized: "People join with the workspace handle. An admin may need to approve them.",
        comment: "Footer for members under the workspace People section."
      )
  }

  nonisolated static func inviteText(workspaceName: String, handle: String) -> String {
    String(
      localized:
        "Join \(workspaceName) on Catbird: open Messages, tap Workspaces, choose Join and enter \(handle)",
      comment: "Text shared to invite someone to a workspace. The last value is the workspace handle."
    )
  }
}
