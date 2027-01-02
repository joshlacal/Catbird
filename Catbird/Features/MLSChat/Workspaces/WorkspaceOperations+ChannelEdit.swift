import CatbirdMLSCore
import Foundation

/// A change to a channel. A `nil` field is left as the record has it.
struct WorkspaceChannelEdit: Sendable, Equatable {
  var name: String?
  /// An empty topic removes the topic.
  var topic: String?
  var archived: Bool?
  var postPolicy: ChannelPostPolicy?
  /// An empty key takes the channel out of its category.
  var categoryRkey: String?

  /// The channel name as it is saved, or `nil` when it can't be used. The same rule as creating
  /// a channel: it has to say something.
  static func validName(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  /// How a channel record spells `postPolicy`, as creating a channel writes it.
  static func recordValue(for postPolicy: ChannelPostPolicy) -> String {
    switch postPolicy {
    case .allMembers: "allMembers"
    case .moderatorsAndAdmins: "moderatorsAndAdmins"
    case .adminsOnly: "adminsOnly"
    }
  }

  /// `record` with this change. Every other field stays, including ones the app doesn't know.
  func applied(to record: [String: Any]) throws -> [String: Any] {
    var updated = record
    if let name {
      guard let valid = Self.validName(name) else { throw WorkspaceChannelEditError.emptyName }
      updated["name"] = valid
    }
    if let topic {
      let trimmed = topic.trimmingCharacters(in: .whitespacesAndNewlines)
      updated["topic"] = trimmed.isEmpty ? nil : trimmed
    }
    if let archived, archived || record["archived"] != nil {
      updated["archived"] = archived
    }
    if let postPolicy {
      updated["postPolicy"] = Self.recordValue(for: postPolicy)
    }
    if let categoryRkey {
      updated["categoryRkey"] = categoryRkey.isEmpty ? nil : categoryRkey
    }
    return updated
  }
}

enum WorkspaceChannelEditError: UserFacingLocalizedError, Equatable, Sendable {
  case emptyName
  case postPolicyUnavailable

  var errorDescription: String? {
    switch self {
    case .emptyName:
      String(localized: "Enter a channel name.", comment: "Validation error for an empty channel name.")
    case .postPolicyUnavailable:
      String(
        localized: "Open this channel on this device, then change who can post.",
        comment: "Error when the device has no copy of the channel's settings to change who can post."
      )
    }
  }
}

extension WorkspaceGroupWriter {
  static let channelCollection = "blue.catbird.chat.channel"

  /// Reads a channel's record, changes what `edit` names and writes it back as the group.
  func updateChannel(groupDID: String, space: String, rkey: String, edit: WorkspaceChannelEdit) async throws {
    let records = try await records(groupDID: groupDID, space: space, collection: Self.channelCollection)
    guard let record = records.first(where: { $0.rkey == rkey }) else {
      throw WorkspaceRecordError.channelNotFound
    }
    try await put(
      groupDID: groupDID,
      space: space,
      collection: Self.channelCollection,
      rkey: rkey,
      record: try edit.applied(to: record.fields())
    )
  }
}

extension WorkspaceOperations {
  @MainActor
  static func liveUpdateChannel(
    appState: AppState,
    workspace: WorkspaceSummary,
    channel: ChannelRecordDto,
    edit: WorkspaceChannelEdit
  ) async throws {
    let writer = try groupWriter(appState: appState, workspace: workspace)
    // Members enforce who can post from the channel's encrypted settings, not from the record, so
    // those change first: if they can't, nothing is written.
    if let postPolicy = edit.postPolicy {
      try await liveUpdatePostPolicy(appState: appState, workspace: workspace, channel: channel, to: postPolicy)
    }
    try await writer.updateChannel(
      groupDID: workspace.groupDid,
      space: channel.spaceUri,
      rkey: channel.rkey,
      edit: edit
    )
  }
}
