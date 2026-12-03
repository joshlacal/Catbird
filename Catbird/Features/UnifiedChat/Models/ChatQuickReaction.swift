import Foundation

/// The reaction a double-tap toggles, and what the current user has already reacted with.
enum ChatQuickReaction {
  /// Double-tapping a bubble toggles this reaction.
  static let doubleTapEmoji = "❤️"

  /// The emoji a double-tap on `message` would toggle, or nil when it cannot take reactions.
  static func doubleTapReaction<Message: UnifiedChatMessage>(for message: Message) -> String? {
    guard message.canReact, !message.isTombstone, !message.isSystemMessage else { return nil }
    return doubleTapEmoji
  }

  /// Emoji the current user has already reacted with on `message`.
  static func reactedEmojis<Message: UnifiedChatMessage>(on message: Message) -> Set<String> {
    Set(message.reactions.filter(\.isFromCurrentUser).map(\.emoji))
  }

  /// Picking an emoji the user already reacted with removes it; any other emoji is added.
  static func picksRemove<Message: UnifiedChatMessage>(_ emoji: String, on message: Message) -> Bool {
    reactedEmojis(on: message).contains(emoji)
  }
}
