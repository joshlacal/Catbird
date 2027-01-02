import Foundation

/// The names a push notification needs to present a message as coming from a workspace channel.
public struct ChannelPushName: Codable, Equatable, Sendable {
  public let channel: String
  public let workspace: String

  public init(channel: String, workspace: String) {
    self.channel = channel
    self.workspace = workspace
  }
}

/// Channel and workspace names by conversation, per account, in the App Group, where the
/// notification extension can read them. It holds names only, never message content or keys.
public enum ChannelPushNameCache {
  private static let keyPrefix = "blue.catbird.channelPushNames."

  public static var sharedDefaults: UserDefaults? {
    UserDefaults(suiteName: AppGroupConstants.suiteName)
  }

  static func key(accountDID: String) -> String {
    let root = accountDID.split(separator: "#", maxSplits: 1).first.map(String.init) ?? ""
    return keyPrefix + root.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  /// Replaces everything known for one account.
  public static func replace(
    _ namesByConversationID: [String: ChannelPushName],
    accountDID: String,
    defaults: UserDefaults? = sharedDefaults
  ) {
    let lowercased = Dictionary(
      namesByConversationID.map { ($0.key.lowercased(), $0.value) },
      uniquingKeysWith: { first, _ in first }
    )
    guard let data = try? JSONEncoder().encode(lowercased) else { return }
    defaults?.set(data, forKey: key(accountDID: accountDID))
  }

  public static func remove(accountDID: String, defaults: UserDefaults? = sharedDefaults) {
    defaults?.removeObject(forKey: key(accountDID: accountDID))
  }

  public static func name(
    conversationID: String,
    accountDID: String?,
    defaults: UserDefaults? = sharedDefaults
  ) -> ChannelPushName? {
    guard let accountDID,
      let data = defaults?.data(forKey: key(accountDID: accountDID)),
      let names = try? JSONDecoder().decode([String: ChannelPushName].self, from: data)
    else {
      return nil
    }
    return names[conversationID.lowercased()]
  }
}

/// The title lines of a message notification.
public struct ChatPushHeading: Equatable, Sendable {
  public let title: String
  public let subtitle: String?
  /// The conversation name given to the system's communication notification.
  public let groupName: String?

  /// A direct message is titled by its sender and a group by its name, with the sender below.
  /// A workspace channel is titled `#channel`, with the sender and workspace below.
  /// `senderName` is `nil` when who sent it is unknown.
  public static func make(
    senderName: String?,
    groupTitle: String?,
    channel: ChannelPushName?
  ) -> ChatPushHeading {
    if let channel {
      let title = "#\(channel.channel)"
      return ChatPushHeading(
        title: title,
        subtitle: [senderName, channel.workspace]
          .compactMap { $0 }
          .filter { !$0.isEmpty }
          .joined(separator: " · "),
        groupName: channel.workspace.isEmpty ? title : "\(title) · \(channel.workspace)"
      )
    }
    if let groupTitle {
      return ChatPushHeading(title: groupTitle, subtitle: senderName, groupName: groupTitle)
    }
    return ChatPushHeading(title: senderName ?? "Catbird", subtitle: nil, groupName: nil)
  }
}
