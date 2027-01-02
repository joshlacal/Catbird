import CatbirdMLSCore
import SwiftUI

/// The notices above the channel list: a failed action, an unreachable host, acting as the group.
struct WorkspaceSidebarBanners: View {
  @Bindable var store: WorkspaceStore
  let workspace: WorkspaceSummary

  var body: some View {
    if let errorText = store.statusBannerError {
      CatbirdNotice(
        tone: .danger,
        message: Text(verbatim: errorText),
        onDismiss: { store.statusBannerError = nil }
      )
      .padding(.horizontal, Space.md)
      .padding(.top, Space.sm)
    }

    if let outageReason = store.hostOutageByGroupDID[workspace.groupDid] {
      CatbirdNotice(
        tone: .warning,
        title: Text("Workspace host unreachable", comment: "Outage banner title in workspace sidebar."),
        message: Text(verbatim: outageReason)
      )
      .padding(.horizontal, Space.md)
      .padding(.top, Space.sm)
    }

    if let actingBanner = store.sessionResolution.actingAsBannerLabel,
      store.sessionResolution.actingGroupDID == workspace.groupDid
    {
      CatbirdNotice(
        tone: .info,
        message: Text(
          "\(actingBanner). Encrypted messages use \(store.sessionResolution.memberDisplayLabel).",
          comment: "Banner clarifying that acting as a group routes MLS to the approving member."
        )
      )
      .padding(.horizontal, Space.md)
      .padding(.top, Space.xs)
    }
  }
}
