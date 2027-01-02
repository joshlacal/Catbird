import CatbirdMLSCore
import SwiftUI

/// The people part of Workspace Settings: the member list and how to bring someone in.
struct WorkspacePeopleSection: View {
  @Environment(\.catbirdTheme) private var theme

  @Bindable var store: WorkspaceStore
  let workspace: WorkspaceSummary
  let canManage: Bool

  @State private var showingQRCode = false

  private var invite: (handle: String, url: URL)? {
    guard let handle = GroupSessionPresentation.sanitizedHandle(workspace.handle),
      let url = WorkspaceInviteLink.url(for: handle)
    else { return nil }
    return (handle, url)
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

      if let invite {
        ShareLink(
          item: invite.url,
          message: Text(
            verbatim: Self.inviteText(workspaceName: workspace.displayName, handle: invite.handle))
        ) {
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

        Button {
          showingQRCode = true
        } label: {
          Label {
            Text("Show QR Code", comment: "Row showing a QR code that invites people to the workspace.")
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.primary))
          } icon: {
            Image(systemName: "qrcode")
              .foregroundStyle(theme.accentText)
          }
        }
        .accessibilityIdentifier("workspaces.settings.inviteQR")
        .sheet(isPresented: $showingQRCode) {
          WorkspaceInviteShareSheet(
            workspaceName: workspace.displayName,
            handle: invite.handle,
            url: invite.url
          )
        }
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
        localized:
          "People join with the invite link or workspace handle. If it asks for approval, approve them in Members.",
        comment: "Footer for admins under the workspace People section."
      )
      : String(
        localized:
          "People join with the invite link or workspace handle. An admin may need to approve them.",
        comment: "Footer for members under the workspace People section."
      )
  }

  nonisolated static func inviteText(workspaceName: String, handle: String) -> String {
    String(
      localized:
        "Join \(workspaceName) on Catbird. Without the link: open Messages, tap Workspaces, choose Join and enter \(handle)",
      comment: "Text shared to invite someone to a workspace. The last value is the workspace handle."
    )
  }
}
