import SwiftUI

/// What the channel list shows for a workspace that has no channels.
struct WorkspaceNoChannelsView: View {
  let canCreate: Bool
  let onCreate: () -> Void

  var body: some View {
    Group {
      if canCreate {
        CatbirdEmptyState("No channels yet", message: "Add a channel to give people a place to talk.") {
          Button(action: onCreate) {
            Text("Create a Channel", comment: "Button that adds the first channel of a workspace.")
          }
          .buttonStyle(.catbird(.primary, size: .md))
          .accessibilityIdentifier("workspaces.sidebar.createFirstChannel")
        }
      } else {
        CatbirdEmptyState("No channels yet", message: "Channels appear here when an admin adds them.") {
          EmptyView()
        }
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.top, Space.x3l)
  }
}
