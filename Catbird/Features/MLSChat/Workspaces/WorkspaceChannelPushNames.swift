import CatbirdMLSCore
import CatbirdShared

extension ChannelPushNameCache {
  /// Records the channel and workspace names the notification extension titles pushes with.
  static func update(from workspaces: [WorkspaceSummary], accountDID: String) {
    var names: [String: ChannelPushName] = [:]
    for workspace in workspaces {
      for channel in workspace.channels {
        names[channel.conversationId] = ChannelPushName(
          channel: channel.name,
          workspace: workspace.displayName
        )
      }
    }
    replace(names, accountDID: accountDID)
  }
}
