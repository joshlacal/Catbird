import CatbirdMLSCore
import Foundation

extension WorkspaceChannelEdit {
  /// The channel's current binding out of its group metadata, with `postPolicy` in place of the
  /// old rule. `nil` when the rule is already that. Everything else stays: members refuse a binding
  /// whose history settings differ.
  static func binding(
    changingPostPolicyTo postPolicy: ChannelPostPolicy,
    inMetadata json: String,
    groupDID: String,
    channelRkey: String
  ) throws -> WorkspaceBinding? {
    guard let metadata = try? JSONDecoder().decode(WorkspaceStoredChannelMetadata.self, from: Data(json.utf8)),
      let stored = metadata.binding,
      stored.groupDid == groupDID, stored.channelRkey == channelRkey,
      let history = historyPolicy(recordValue: stored.historyPolicy)
    else { throw WorkspaceChannelEditError.postPolicyUnavailable }
    guard stored.postPolicy != recordValue(for: postPolicy) else { return nil }
    return WorkspaceBinding(
      groupDid: stored.groupDid,
      channelSpaceUri: stored.channelSpaceUri,
      channelRkey: stored.channelRkey,
      channelMode: stored.channelMode,
      historyPolicy: history,
      postPolicy: postPolicy,
      predecessorConversationId: stored.predecessorConversationId,
      historyRollingDays: stored.historyRollingDays
    )
  }

  private static func historyPolicy(recordValue: String) -> ChannelHistoryPolicy? {
    switch recordValue {
    case "shared": .shared
    case "fromJoin": .fromJoin
    default: nil
    }
  }
}

private struct WorkspaceStoredChannelMetadata: Decodable {
  let binding: WorkspaceStoredChannelBinding?

  enum CodingKeys: String, CodingKey {
    case binding = "workspace_binding"
  }
}

private struct WorkspaceStoredChannelBinding: Decodable {
  let groupDid: String
  let channelSpaceUri: String
  let channelRkey: String
  let channelMode: String
  let historyPolicy: String
  let postPolicy: String
  let predecessorConversationId: String?
  let historyRollingDays: UInt32?
}

extension WorkspaceOperations {
  /// Commits the new posting rule to the channel's encrypted settings.
  @MainActor
  static func liveUpdatePostPolicy(
    appState: AppState,
    workspace: WorkspaceSummary,
    channel: ChannelRecordDto,
    to postPolicy: ChannelPostPolicy
  ) async throws {
    let coordinator = try await requireCoordinator(for: appState)
    guard let metadata = try await coordinator.getGroupMetadata(conversationId: channel.conversationId) else {
      throw WorkspaceChannelEditError.postPolicyUnavailable
    }
    guard
      let binding = try WorkspaceChannelEdit.binding(
        changingPostPolicyTo: postPolicy,
        inMetadata: metadata.metadataJson,
        groupDID: workspace.groupDid,
        channelRkey: channel.rkey
      )
    else { return }
    _ = try await coordinator.updateChannelWorkspaceBinding(
      conversationId: channel.conversationId,
      binding: binding
    )
  }
}
