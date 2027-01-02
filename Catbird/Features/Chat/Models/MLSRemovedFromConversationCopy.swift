import CatbirdMLSCore
import SwiftUI

/// Wording shown to someone who was removed from an encrypted conversation. A workspace channel
/// is called a channel; everything else is a group.
enum MLSRemovedFromConversationCopy {
  static func composer(isChannel: Bool) -> String {
    if isChannel {
      return String(
        localized: "You’re no longer in this channel",
        comment: "Composer state bar copy when the local user has been removed from a workspace channel"
      )
    }
    return String(
      localized: "You’re no longer in this group",
      comment: "Composer state bar copy when the local user has been removed from an encrypted group"
    )
  }

  static func bannerTitle(isChannel: Bool) -> String {
    if isChannel {
      return String(
        localized: "You Were Removed From This Channel",
        comment: "Banner title when the local user has been removed from a workspace channel"
      )
    }
    return String(
      localized: "You Were Removed From This Group",
      comment: "Banner title when the local user has been removed from an encrypted group"
    )
  }
}

/// Wording that differs between a workspace channel and an encrypted group.
enum MLSChannelCopy {
  /// People in a channel's roster, counting each account once however many devices it has.
  /// `nil` while the roster has not loaded.
  static func rosterCount(memberDIDs: [String]) -> Int? {
    let accounts = Set(
      memberDIDs.map { did in
        let root = MLSCredentialBinding.credentialRootDID(did)
        return (root.isEmpty ? did : root).lowercased()
      }
    )
    return accounts.isEmpty ? nil : accounts.count
  }

  static func membersLabel(rosterDIDs: [String]) -> Text {
    guard let count = rosterCount(memberDIDs: rosterDIDs) else {
      return Text("Channel Members", comment: "Opens a workspace channel's member list")
    }
    return Text(
      "Channel Members (\(count))",
      comment: "Opens a workspace channel's member list. %lld is how many people are in the channel."
    )
  }

  static func leaveTitle(isChannel: Bool) -> String {
    if isChannel {
      return String(
        localized: "Leave This Channel?",
        comment: "Title of the confirmation before leaving a workspace channel"
      )
    }
    return String(
      localized: "Leave Encrypted Conversation?",
      comment: "Alert title confirming leaving an encrypted conversation"
    )
  }

  static func leaveMessage(isChannel: Bool) -> String {
    if isChannel {
      return String(
        localized: "You will stop receiving new messages in this channel on this account.",
        comment: "Body of the confirmation before leaving a workspace channel"
      )
    }
    return String(
      localized: "You will stop receiving new encrypted messages in this conversation on this account.",
      comment: "Alert body confirming leaving an encrypted conversation"
    )
  }

  static func waitingForMembersMessage(isChannel: Bool) -> Text {
    if isChannel {
      return Text(
        "Messages can be sent once at least one other person joins this channel.",
        comment: "Banner body explaining why sending is paused until someone else joins a channel"
      )
    }
    return Text(
      "Messages can be sent once at least one other person joins this encrypted group.",
      comment: "Banner body explaining why sending is paused until another member joins"
    )
  }
}
