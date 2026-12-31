import SwiftUI
import Petrel

// MARK: - Conversation Row

struct ConversationRow: View {
  let convo: ChatBskyConvoDefs.ConvoView
  let currentUserDID: String  // Current user's DID to identify the other member
  var isPinned: Bool = false
  var isManuallyUnread: Bool = false

  @Environment(AppState.self) private var appState

  private var displayLabel: String {
    convo.displayTitle(currentUserDID: currentUserDID)
  }

  private var groupAvatarParticipants: [MLSParticipantViewModel] {
    convo.displayMembersExcludingCurrentUser(currentUserDID: currentUserDID).map { member in
      MLSParticipantViewModel(
        id: member.did.didString(),
        handle: member.handle.description,
        displayName: member.displayName,
        avatarURL: member.finalAvatarURL()
      )
    }
  }
  
  private var previewAccessibilityText: String {
    guard let lastMessage = convo.lastMessage else {
      return String(localized: "No messages yet", comment: "Placeholder when a conversation has no messages")
    }
    return LastMessagePreview.previewText(
      for: lastMessage,
      currentUserDID: currentUserDID,
      groupMembers: convo.isGroupConversation ? convo.members : []
    )
  }

  private var draftText: String? {
    ChatComposerDraftStore.shared.text(
      for: ChatComposerDraftKey(accountDID: currentUserDID, conversationID: convo.id)
    )
  }

  private var hasFailedSend: Bool {
    ChatPendingSendStore.shared.hasFailedSend(
      for: ChatPendingSendKey(accountDID: currentUserDID, conversationID: convo.id)
    )
  }

  var body: some View {
    ChatConversationRowLayout(
      title: displayLabel,
      isEncrypted: false,
      isMuted: convo.muted,
      unreadCount: convo.unreadCount,
      isPinned: isPinned,
      isManuallyUnread: isManuallyUnread,
      date: lastMessageDate(convo.lastMessage),
      draftText: draftText,
      hasFailedSend: hasFailedSend,
      previewAccessibilityText: previewAccessibilityText
    ) {
      avatarView
    } titleAccessory: {
      if let directMember = convo.directDisplayMember(currentUserDID: currentUserDID),
         !convo.isGroupConversation,
         let badgeKind = VerificationBadge.kind(for: directMember.verification, did: directMember.did) {
        VerificationBadgeView(kind: badgeKind)
          .appFont(AppTextRole.caption)
      }
    } preview: {
      if let lastMessage = convo.lastMessage {
        LastMessagePreview(
          lastMessage: lastMessage,
          groupMembers: convo.isGroupConversation ? convo.members : []
        )
      } else {
        Text("No messages yet", comment: "Placeholder when a conversation has no messages")
      }
    }
    .accessibilityHint(Text("Double tap to open conversation", comment: "VoiceOver hint on a conversation row"))
  }

  @ViewBuilder
  private var avatarView: some View {
    if convo.isGroupConversation {
      MLSGroupAvatarView(
        participants: groupAvatarParticipants,
        size: AvatarSize.lg
      )
    } else {
      ChatProfileAvatarView(
        profile: convo.directDisplayMember(currentUserDID: currentUserDID),
        size: AvatarSize.lg
      )
    }
  }

  // Helper to extract date from the last message union type
  private func lastMessageDate(_ lastMessage: ChatBskyConvoDefs.ConvoViewLastMessageUnion?) -> Date? {
    guard let message = lastMessage else { return nil }
    switch message {
    case .chatBskyConvoDefsMessageView(let msg):
      return msg.sentAt.date
    case .chatBskyConvoDefsDeletedMessageView:
      // Deleted messages might not have a useful timestamp for display,
      // or you might want to show when it was deleted if available.
      // For now, returning nil.
      return nil
    case .chatBskyConvoDefsSystemMessageView(let systemMessage):
      return systemMessage.sentAt.date
    case .unexpected:
      return nil
    }
  }
}

// MARK: - Last Message Preview Helper View

struct LastMessagePreview: View {
  @Environment(AppState.self) private var appState
  let lastMessage: ChatBskyConvoDefs.ConvoViewLastMessageUnion
  var groupMembers: [ChatBskyActorDefs.ProfileViewBasic] = []

  private static func senderFirstName(
    for messageView: ChatBskyConvoDefs.MessageView,
    groupMembers: [ChatBskyActorDefs.ProfileViewBasic]
  ) -> String? {
    let senderDID = messageView.sender.did.didString()
    guard let sender = groupMembers.first(where: { $0.did.didString() == senderDID }) else {
      return nil
    }
    let name = sender.chatDisplayName
    let firstName = name.split(separator: " ").first.map(String.init) ?? name
    return firstName.isEmpty ? nil : firstName
  }

  /// Plain-text preview of a conversation's last message, shared by the row
  /// and its VoiceOver label.
  static func previewText(
    for lastMessage: ChatBskyConvoDefs.ConvoViewLastMessageUnion,
    currentUserDID: String,
    groupMembers: [ChatBskyActorDefs.ProfileViewBasic]
  ) -> String {
    switch lastMessage {
    case .chatBskyConvoDefsMessageView(let messageView):
      let isSelf = messageView.sender.did.didString() == currentUserDID
      let firstName = isSelf ? nil : senderFirstName(for: messageView, groupMembers: groupMembers)

      guard messageView.text.isEmpty, let embed = messageView.embed else {
        if isSelf {
          return String(
            localized: "You: \(messageView.text)",
            comment: "Last message preview when sent by current user (%@ = message text)"
          )
        }
        if let firstName {
          return String(
            localized: "\(firstName): \(messageView.text)",
            comment: "Last message preview in a group chat (%1$@ = sender name, %2$@ = message text)"
          )
        }
        return messageView.text
      }
      switch embed {
      case .chatBskyEmbedJoinLinkView:
        if isSelf {
          return String(
            localized: "You: Sent a group invite",
            comment: "Last message preview when the current user sent a group invite"
          )
        }
        if let firstName {
          return String(
            localized: "\(firstName): Sent a group invite",
            comment: "Last message preview in a group when a member sent a group invite (%@ = sender name)"
          )
        }
        return String(
          localized: "Sent a group invite",
          comment: "Last message preview when a group invite was sent"
        )
      default:
        if isSelf {
          return String(
            localized: "You: Shared a post",
            comment: "Last message preview when the current user shared a post"
          )
        }
        if let firstName {
          return String(
            localized: "\(firstName): Shared a post",
            comment: "Last message preview in a group when a member shared a post (%@ = sender name)"
          )
        }
        return String(
          localized: "Shared a post",
          comment: "Last message preview when a post was shared"
        )
      }
    case .chatBskyConvoDefsDeletedMessageView:
      return String(localized: "Message deleted", comment: "Last message preview when the message was deleted")
    case .chatBskyConvoDefsSystemMessageView(let systemMessage):
      let profiles = Dictionary(
        groupMembers.map { ($0.did.didString(), $0) },
        uniquingKeysWith: { first, _ in first }
      )
      let event = BlueskyMessageAdapter.parseSystemEvent(systemMessageView: systemMessage, relatedProfiles: profiles)
      return event.messageText.isEmpty
        ? String(localized: "Group updated", comment: "Fallback last message preview for a group system event")
        : event.messageText
    case .unexpected:
      return String(localized: "Unsupported message", comment: "Last message preview for an unsupported message type")
    }
  }

  var body: some View {
    switch lastMessage {
    case .chatBskyConvoDefsMessageView:
      Text(Self.previewText(for: lastMessage, currentUserDID: appState.userDID, groupMembers: groupMembers))
    case .chatBskyConvoDefsDeletedMessageView, .chatBskyConvoDefsSystemMessageView, .unexpected:
      Text(Self.previewText(for: lastMessage, currentUserDID: appState.userDID, groupMembers: groupMembers))
        .italic()
    }
  }
}
