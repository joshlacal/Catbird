import SwiftUI

/// Workspaces the person asked to join and is still waiting on. The app keeps checking, and the
/// workspace shows up on its own once an admin approves.
struct WorkspacePendingJoinsSection: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme

  let store: WorkspaceStore

  var body: some View {
    if !store.pendingJoinIdentifiers.isEmpty {
      Section {
        ForEach(store.pendingJoinIdentifiers, id: \.self) { identifier in
          row(identifier)
        }
      } header: {
        CatbirdSectionHeader("Waiting for Approval")
      } footer: {
        Text(
          "An admin of the workspace has to approve you. It appears in your workspaces once they do.",
          comment: "Footer under workspaces the person asked to join."
        )
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
        .task { await keepChecking() }
      }
    }
  }

  /// Keeps asking while the person is looking at the wait, so an approval shows up without
  /// closing the sheet. The store spaces the requests out.
  private func keepChecking() async {
    while !Task.isCancelled, !store.pendingJoinIdentifiers.isEmpty {
      await store.retryPendingJoins(appState: appState)
      try? await Task.sleep(for: .seconds(15))
    }
  }

  private func row(_ identifier: String) -> some View {
    HStack(spacing: Space.md) {
      Image(systemName: "hourglass")
        .catbirdSymbol(.row)
        .foregroundStyle(theme.text(.secondary))
        .accessibilityHidden(true)
      Text(verbatim: identifier)
        .appFont(AppTextRole.body)
        .foregroundStyle(theme.text(.primary))
        .lineLimit(1)
        .truncationMode(.middle)
      Spacer(minLength: Space.xs)
      Button {
        store.forgetPendingJoin(identifier, accountDID: appState.userDID)
      } label: {
        Text("Forget", comment: "Stops tracking a pending request to join a workspace.")
      }
      .buttonStyle(.catbird(.quiet, size: .sm))
    }
    .frame(minHeight: ControlHeight.minHitTarget)
  }
}
