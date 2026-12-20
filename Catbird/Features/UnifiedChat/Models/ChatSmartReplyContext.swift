import Foundation

// MARK: - Smart Reply Conversation

/// The chat whose recent messages the keyboard may read to suggest a reply.
/// A composer without one gives the keyboard nothing.
struct ChatSmartReplyConversation: Equatable, Sendable {
  /// Stable identifier of the conversation (not the MLS group ID, which changes on reset).
  let threadID: String
  /// Identifiers of the person using Catbird in this conversation.
  let selfIDs: Set<String>
}

// MARK: - Snapshot

/// The recent text of a chat, trimmed to what the keyboard needs to suggest a
/// reply. Rebuilt whenever the transcript changes and compared, so the keyboard
/// hears about a change only when something it reads has changed.
struct ChatSmartReplySnapshot: Equatable, Sendable {
  struct Entry: Equatable, Sendable {
    let id: String
    let text: String
    let senderID: String
    let sentAt: Date
    let isFromSelf: Bool
    /// The message this one answers, when it is a reply.
    let replyToID: String?
  }

  let threadID: String
  let selfIDs: Set<String>
  /// Everyone who wrote in the included messages other than the person using Catbird.
  let otherParticipantIDs: Set<String>
  /// Display names by participant identifier, for the people who have one.
  let participantNames: [String: String]
  /// Oldest first.
  let entries: [Entry]

  /// Who a new reply goes to: the last person other than the user who wrote,
  /// or everyone else when the user wrote every included message.
  var replyRecipientIDs: Set<String> {
    if let lastOther = entries.last(where: { !$0.isFromSelf }) {
      return [lastOther.senderID]
    }
    return otherParticipantIDs
  }

  /// Who received an entry: everyone in the snapshot except its sender.
  func recipientIDs(of entry: Entry) -> Set<String> {
    selfIDs.union(otherParticipantIDs).subtracting([entry.senderID])
  }
}

// MARK: - Builder

enum ChatSmartReplyContextBuilder {
  /// Smart Reply looks at the latest exchange; older messages add cost, not suggestions.
  static let maximumEntries = 20
  /// Longer messages are cut to this many characters.
  static let maximumEntryLength = 1_000

  /// Builds the snapshot from a transcript in display order (oldest first).
  /// Only readable text goes in: system notices, deleted messages, failed sends,
  /// messages that could not be read and attachments without a caption stay out.
  static func snapshot<Message: UnifiedChatMessage>(
    for conversation: ChatSmartReplyConversation,
    messages: [Message]
  ) -> ChatSmartReplySnapshot {
    var selfIDs = conversation.selfIDs
    var newestFirst: [ChatSmartReplySnapshot.Entry] = []
    var names: [String: String] = [:]

    for message in messages.reversed() {
      guard newestFirst.count < maximumEntries else { break }
      guard let text = suggestionText(for: message) else { continue }
      let isFromSelf = message.isFromCurrentUser || selfIDs.contains(message.senderID)
      if isFromSelf { selfIDs.insert(message.senderID) }
      if names[message.senderID] == nil, let name = displayName(for: message) {
        names[message.senderID] = name
      }
      newestFirst.append(ChatSmartReplySnapshot.Entry(
        id: message.id,
        text: text,
        senderID: message.senderID,
        sentAt: message.sentAt,
        isFromSelf: isFromSelf,
        replyToID: message.replyContext?.referencedMessageID
      ))
    }

    let entries = Array(newestFirst.reversed())
    let others = Set(entries.lazy.filter { !$0.isFromSelf }.map(\.senderID)).subtracting(selfIDs)
    return ChatSmartReplySnapshot(
      threadID: conversation.threadID,
      selfIDs: selfIDs,
      otherParticipantIDs: others,
      participantNames: names,
      entries: entries
    )
  }

  /// The text a message contributes, or nil when it contributes none.
  static func suggestionText<Message: UnifiedChatMessage>(for message: Message) -> String? {
    guard !message.isSystemMessage,
          !message.isSystemGroup,
          !message.isTombstone,
          message.hasReadableContent else { return nil }
    if case .failed = message.sendState { return nil }
    let trimmed = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    guard trimmed.count > maximumEntryLength else { return trimmed }
    return String(trimmed.prefix(maximumEntryLength))
  }

  private static func displayName<Message: UnifiedChatMessage>(for message: Message) -> String? {
    guard let name = message.senderDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines),
          !name.isEmpty else { return nil }
    return name
  }
}

// MARK: - Encrypted Chat Preference

/// Whether the keyboard may read encrypted chats to suggest replies. Off until
/// the person turns it on: the keyboard's Apple Intelligence sees the decrypted
/// text, which leaves Catbird's end-to-end encryption. Kept per account on this device.
enum ChatSmartReplyPreference {
  static let encryptedChatsKey = "chat.smartReply.encryptedChats"
  static let encryptedChatsDefault = false

  /// Smart Reply exists on iPhone and iPad from iOS 18.4.
  static var isAvailable: Bool {
    #if os(iOS)
      if #available(iOS 18.4, *) { return true }
    #endif
    return false
  }

  static func scopedEncryptedChatsKey(for accountDID: String) -> String? {
    guard !accountDID.isEmpty else { return nil }
    return AppSettingsModel.scopedKey(encryptedChatsKey, accountDID: accountDID)
  }

  static func allowsEncryptedChats(
    for accountDID: String,
    in defaults: UserDefaults = .standard
  ) -> Bool {
    guard let key = scopedEncryptedChatsKey(for: accountDID) else {
      return encryptedChatsDefault
    }
    return defaults.object(forKey: key) as? Bool ?? encryptedChatsDefault
  }

  static func setAllowsEncryptedChats(
    _ allowed: Bool,
    for accountDID: String,
    in defaults: UserDefaults = .standard
  ) {
    guard let key = scopedEncryptedChatsKey(for: accountDID) else { return }
    defaults.set(allowed, forKey: key)
  }

  static func clear(for accountDID: String, in defaults: UserDefaults = .standard) {
    guard let key = scopedEncryptedChatsKey(for: accountDID) else { return }
    defaults.removeObject(forKey: key)
  }

  /// Removes the legacy unscoped global key without migrating it to any account.
  static func removeLegacyGlobalPreference(in defaults: UserDefaults = .standard) {
    defaults.removeObject(forKey: encryptedChatsKey)
  }
}
