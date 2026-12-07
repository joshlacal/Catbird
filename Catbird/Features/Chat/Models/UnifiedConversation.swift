import CatbirdMLSCore
import Petrel
import SwiftUI

/// Wraps both Bluesky DM and MLS conversation types into a single identifiable type
/// for the unified conversation list.
enum UnifiedConversation: Identifiable {
  case bluesky(ChatBskyConvoDefs.ConvoView)
  case mls(
    conversation: MLSConversationModel,
    participants: [MLSParticipantViewModel],
    unreadCount: Int,
    lastMessage: MLSLastMessagePreview?,
    memberChange: MemberChangeInfo?,
    lastActivityDate: Date
  )

  var id: String {
    switch self {
    case .bluesky(let convo):
      return convo.id
    case .mls(let convo, _, _, _, _, _):
      return convo.conversationID
    }
  }

  var lastActivityDate: Date {
    switch self {
    case .bluesky(let convo):
      switch convo.lastMessage {
      case .chatBskyConvoDefsMessageView(let message):
        return message.sentAt.date
      case .chatBskyConvoDefsDeletedMessageView(let message):
        return message.sentAt.date
      case .chatBskyConvoDefsSystemMessageView(let message):
        return message.sentAt.date
      case .unexpected, .none:
        return .distantPast
      }
    case .mls(_, _, _, _, _, let date):
      return date
    }
  }

  var isUnread: Bool {
    switch self {
    case .bluesky(let convo):
      return convo.unreadCount > 0
    case .mls(_, _, let unreadCount, _, _, _):
      return unreadCount > 0
    }
  }

  var isBluesky: Bool {
    if case .bluesky = self { return true }
    return false
  }

  var isMLS: Bool {
    if case .mls = self { return true }
    return false
  }

  /// Unified inbox search across both Bluesky DMs and encrypted MLS conversations.
  /// Matches conversation title, non-self participant display names and handles,
  /// and (for MLS) the latest message preview.
  func matchesSearch(_ query: String, currentUserDID: String) -> Bool {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return true }
    let normalized = trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
    guard !normalized.isEmpty else { return true }

    switch self {
    case .bluesky(let convo):
      if convo.matchesShareSearch(normalized, currentUserDID: currentUserDID) {
        return true
      }
      if case .chatBskyConvoDefsMessageView(let message) = convo.lastMessage,
         message.text.localizedCaseInsensitiveContains(normalized) {
        return true
      }
      return false

    case .mls(let convo, let participants, _, let lastMessage, _, _):
      if let title = convo.title, title.localizedCaseInsensitiveContains(normalized) {
        return true
      }
      let otherParticipants = participants.filter {
        !MLSCredentialBinding.isSameAccount($0.id, as: currentUserDID)
      }
      let searchableParticipants = otherParticipants.isEmpty ? participants : otherParticipants
      if searchableParticipants.contains(where: { participant in
        (participant.displayName?.localizedCaseInsensitiveContains(normalized) ?? false)
          || participant.handle.localizedCaseInsensitiveContains(normalized)
      }) {
        return true
      }
      if let preview = lastMessage?.text, preview.localizedCaseInsensitiveContains(normalized) {
        return true
      }
      return false
    }
  }

  /// Classifies a conversation id by shape, for deep links that arrive before the
  /// coordinator has merged its lists. MLS ids are hex-encoded MLS group ids
  /// (even-length, 32+ chars) or server-issued UUIDs; Bluesky convo ids are
  /// 13-character TIDs. Anything not unmistakably MLS-shaped routes to Bluesky,
  /// matching the pre-existing fallback behavior for Bluesky deep links.
  static func idLooksLikeMLSConversation(_ id: String) -> Bool {
    if UUID(uuidString: id) != nil { return true }
    guard id.count >= 32, id.count.isMultiple(of: 2) else { return false }
    return id.allSatisfy { $0.isHexDigit }
  }
}
