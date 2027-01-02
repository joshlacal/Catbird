import Foundation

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
