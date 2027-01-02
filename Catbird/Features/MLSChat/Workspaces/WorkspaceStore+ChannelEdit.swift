import CatbirdMLSCore
import Foundation

extension WorkspaceStore {
  /// Changes a channel's details, posting rule, category or archived state. Returns whether it was saved.
  @discardableResult
  func updateChannel(
    appState: AppState,
    workspace: WorkspaceSummary,
    channel: ChannelRecordDto,
    edit: WorkspaceChannelEdit
  ) async -> Bool {
    isSubmitting = true
    statusBannerError = nil
    defer { isSubmitting = false }

    do {
      try await operations.updateChannel(appState, workspace, channel, edit)
    } catch {
      statusBannerError = UserFacingError.message(
        for: error,
        action: String(localized: "save this channel", comment: "Error action when editing a channel fails.")
      )
      return false
    }
    applyChannelEdit(edit, channel: channel, groupDID: workspace.groupDid)
    await refreshIfPermitted(appState: appState)
    return true
  }

  /// Shows a saved change at once, without waiting for the workspace to be read again.
  func applyChannelEdit(_ edit: WorkspaceChannelEdit, channel: ChannelRecordDto, groupDID: String) {
    guard let workspaceIndex = workspaces.firstIndex(where: { $0.groupDid == groupDID }),
      let channelIndex = workspaces[workspaceIndex].channels.firstIndex(where: {
        $0.rkey == channel.rkey && $0.spaceUri == channel.spaceUri
      })
    else { return }
    var updated = workspaces[workspaceIndex]
    if let name = edit.name.flatMap(WorkspaceChannelEdit.validName) {
      updated.channels[channelIndex].name = name
    }
    if let topic = edit.topic?.trimmingCharacters(in: .whitespacesAndNewlines) {
      updated.channels[channelIndex].topic = topic.isEmpty ? nil : topic
    }
    if let archived = edit.archived {
      updated.channels[channelIndex].archived = archived
    }
    if let postPolicy = edit.postPolicy {
      updated.channels[channelIndex].postPolicy = postPolicy
    }
    if let categoryRkey = edit.categoryRkey {
      updated.channels[channelIndex].categoryRkey = categoryRkey.isEmpty ? nil : categoryRkey
    }
    workspaces[workspaceIndex] = updated
  }
}
