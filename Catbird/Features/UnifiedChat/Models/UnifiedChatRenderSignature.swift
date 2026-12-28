import Foundation

/// Helpers for detecting when a chat message needs its cell re-rendered.
enum UnifiedChatRenderSignature {
  static func messageSignature<Message: UnifiedChatMessage>(for message: Message) -> String {
    message.renderSignature
  }

  static func makeSignature<Message: UnifiedChatMessage>(for message: Message) -> String {
    let reactionsSignature = reactionsSignature(for: message.reactions)
    let profileSignature = message.senderDisplayName ?? ""
    let avatarSignature = message.senderAvatarURL?.absoluteString ?? ""
    let embedSignature = message.embed.map { String($0.hashValue) } ?? ""
    let replySignature: String = {
      guard let reply = message.replyContext else { return "" }
      return [
        reply.referencedMessageID ?? "",
        reply.senderDisplayName ?? "",
        reply.previewText,
        reply.isTappable ? "tappable" : "static"
      ].joined(separator: ":")
    }()

    let systemSignature: String = {
      if message.isSystemGroup {
        return "group:\(message.isExpanded ? "expanded" : "collapsed"):\(message.systemGroupEvents?.count ?? 0)"
      }
      if let event = message.systemEvent {
        return "system:\(String(describing: event.kind)):\(event.messageText)"
      }
      return ""
    }()

    // Minute bucket: the bubble renders sentAt with .time (hour:minute), and a
    // pending send's local timestamp is replaced by the server timestamp on
    // confirmation — the cell must re-render when the displayed time changes.
    let minuteSignature = String(Int(message.sentAt.timeIntervalSince1970 / 60))

    return [
      message.text,
      message.senderID,
      message.isFromCurrentUser ? "outgoing" : "incoming",
      reactionsSignature,
      String(describing: message.sendState),
      profileSignature,
      avatarSignature,
      embedSignature,
      minuteSignature,
      message.isEdited ? "edited" : "original",
      message.editedAt.map { String($0.timeIntervalSince1970) } ?? "",
      message.isTombstone ? "tombstone" : "live",
      message.canEdit ? "editable" : "not-editable",
      message.canUnsend ? "unsendable" : "not-unsendable",
      message.isCollapsedByLocalBlock ? "local-block" : "",
      replySignature,
      systemSignature,
    ].joined(separator: "|")
  }

  /// Everything outside the message itself that changes how its row looks: its
  /// place in a run (which neighbours and run-breakers decide), whether it owns
  /// the status line, whether names and avatars show, and whether its exact
  /// time is revealed. A row whose signature changes is reconfigured.
  static func rowSignature(
    messageSignature: String,
    position: UnifiedMessageGroupPosition,
    ownsStatusLine: Bool,
    isGroupConversation: Bool,
    isTimeExpanded: Bool,
    canRetryFailedSends: Bool = true
  ) -> String {
    let base = [
      messageSignature,
      String(describing: position),
      ownsStatusLine ? "status" : "",
      isGroupConversation ? "group" : "direct",
      isTimeExpanded ? "time" : "",
    ].joined(separator: "|")
    return canRetryFailedSends ? base : "\(base)|noRetry"
  }

  static func reactionsSignature(for reactions: [UnifiedReaction]) -> String {
    guard !reactions.isEmpty else { return "" }
    let grouped = Dictionary(grouping: reactions, by: { $0.emoji })
    return grouped.keys.sorted().map { emoji in
      let reactionsForEmoji = grouped[emoji] ?? []
      let count = reactionsForEmoji.count
      let userReacted = reactionsForEmoji.contains { $0.isFromCurrentUser } ? "1" : "0"
      return "\(emoji)=\(count),\(userReacted)"
    }
    .joined(separator: ";")
  }
}
