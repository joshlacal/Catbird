import CatbirdMLSCore
import Foundation

/// Cuts people removed from a workspace off from its encrypted channels.
///
/// The delivery service does not know workspace membership, so a removed member keeps receiving
/// messages until an admin's or moderator's app removes them from each channel.
extension WorkspaceStore {
  /// Checks every joined channel the viewer may moderate. Runs after workspaces load.
  func removeDepartedMembersFromAllChannels(appState: AppState) async {
    let accountDID = appState.userDID
    for workspace in workspaces {
      for channel in workspace.channels {
        guard appState.userDID == accountDID, boundAccountDID == accountDID else { return }
        guard let context = channelContext(for: channel.conversationId), context.shouldAutoInspectDrift,
          await operations.isLocallyJoinedConversation(appState, channel.conversationId)
        else { continue }
        await removeDepartedMembers(appState: appState, workspace: workspace, channel: channel)
      }
    }
  }

  /// Checks one channel and removes anyone who is no longer allowed in it.
  func removeDepartedMembers(
    appState: AppState,
    workspace: WorkspaceSummary,
    channel: ChannelRecordDto
  ) async {
    guard let report = await inspectDrift(appState: appState, workspace: workspace, channel: channel) else { return }
    let viewerDID = sessionResolution.effectiveMLSActorDID ?? appState.userDID
    guard Self.shouldRemoveAutomatically(report.membersToRemove, viewerDID: viewerDID),
      reconcilingConversationID != channel.conversationId
    else { return }
    await reconcileDrift(appState: appState, workspace: workspace, channel: channel, isAutomatic: true)
  }

  /// A roster that leaves out the admin reading it is wrong, so nobody is removed on its word.
  /// The banner still lets the admin decide.
  nonisolated static func shouldRemoveAutomatically(_ departedDIDs: [String], viewerDID: String) -> Bool {
    !departedDIDs.isEmpty && !departedDIDs.contains(viewerDID)
  }
}
