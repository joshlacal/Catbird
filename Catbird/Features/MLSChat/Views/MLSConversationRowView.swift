import CatbirdMLSCore
import SwiftUI

// MARK: - MLS Conversation Row View

struct MLSConversationRowView: View {
  let conversation: MLSConversationModel
  let participants: [MLSParticipantViewModel]
  let recentMemberChange: MemberChangeInfo?
  let unreadCount: Int
  var lastMessage: MLSLastMessagePreview? = nil
  var isPinned: Bool = false
  var isManuallyUnread: Bool = false

  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme

  private var hasUnread: Bool { unreadCount > 0 || isManuallyUnread }

  private var lastMessageSenderName: String {
    guard let lastMessage else { return "" }
    let did = lastMessage.senderDID
    if did.caseInsensitiveCompare(appState.userDID) == .orderedSame {
      return String(localized: "You")
    }
    if let participant = participants.first(where: { $0.id.caseInsensitiveCompare(did) == .orderedSame }) {
      if let name = participant.displayName, !name.isEmpty { return name }
      if !participant.handle.isEmpty { return participant.handle }
    }
    return ""
  }

  private var previewText: String {
    if let lastMessage {
      if lastMessageSenderName.isEmpty { return lastMessage.text }
      return String(
        localized: "\(lastMessageSenderName): \(lastMessage.text)",
        comment: "Conversation row preview with sender prefix. %1$@ is the sender's name, %2$@ is the message preview."
      )
    }
    if let change = recentMemberChange { return change.text }
    if conversation.joinMethod == .externalCommit {
      return String(localized: "This device joined", comment: "Encrypted conversation row preview after this device joined by itself")
    }
    return String(localized: "No messages yet", comment: "Placeholder when a conversation has no messages")
  }

  private var draftText: String? {
    ChatComposerDraftStore.shared.text(
      for: ChatComposerDraftKey(accountDID: appState.userDID, conversationID: conversation.conversationID)
    )
  }

  private var hasFailedSend: Bool {
    ChatPendingSendStore.shared.hasFailedSend(
      for: ChatPendingSendKey(accountDID: appState.userDID, conversationID: conversation.conversationID)
    )
  }

  var body: some View {
    ChatConversationRowLayout(
      title: conversationTitle,
      isEncrypted: true,
      isMuted: conversation.isMuted,
      unreadCount: unreadCount,
      isPinned: isPinned,
      isManuallyUnread: isManuallyUnread,
      date: conversation.lastMessageAt,
      draftText: draftText,
      hasFailedSend: hasFailedSend,
      previewAccessibilityText: previewText
    ) {
      MLSGroupAvatarView(
        participants: participants,
        size: AvatarSize.lg,
        groupAvatarData: conversation.avatarImageData,
        currentUserDID: appState.userDID
      )
    } titleAccessory: {
      if appState.mlsSyncIncompleteConversationIDs.contains(conversation.conversationID) {
        Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.semantic(.warning))
          .accessibilityLabel(Text("Couldn’t update. Catbird will try again.", comment: "VoiceOver for the sync warning on an encrypted conversation row"))
          .accessibilityIdentifier("mls-sync-incomplete-row")
      }
      if !hasUnread, conversation.unacknowledgedMemberChanges > 0 {
        CatbirdBadge(
          Text(conversation.unacknowledgedMemberChanges, format: .number),
          systemImage: "person.2",
          tone: .accent
        )
        .accessibilityLabel(
          Text(
            "\(conversation.unacknowledgedMemberChanges) member changes",
            comment: "Accessibility label for unacknowledged group membership changes badge. %lld is the number of changes."
          )
        )
      }
    } preview: {
      if lastMessage == nil, let change = recentMemberChange {
        Label(change.text, systemImage: change.icon)
      } else {
        Text(previewText)
      }
    }
    .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
  }

  private var conversationTitle: String {
    // One-on-one chats follow the other person's current profile; groups keep their title.
    MLSConversationDisplayTitle.resolve(
      storedTitle: conversation.title,
      participants: participants,
      currentUserDID: appState.userDID
    ) ?? String(localized: "Secure Chat", comment: "Fallback title for an unnamed encrypted chat")
  }
}

// MARK: - Supporting Models

struct MemberChangeInfo {
  let text: String
  let icon: String
  let color: Color

  static func from(
    event: MLSMembershipEventModel,
    profiles: [String: MLSProfileEnricher.ProfileData]
  ) -> MemberChangeInfo {
    let name = profiles[event.memberDID]?.displayName ??
               profiles[event.memberDID]?.handle ??
               String(localized: "Someone")

    switch event.eventType {
    case .joined:
      return MemberChangeInfo(
        text: String(localized: "\(name) joined", comment: "Conversation row preview when a member joins. %@ is the member's name."),
        icon: "person.badge.plus",
        color: .green
      )
    case .left, .removed, .kicked:
      return MemberChangeInfo(
        text: String(localized: "\(name) left"),
        icon: "person.badge.minus",
        color: .orange
      )
    case .roleChanged:
      return MemberChangeInfo(
        text: String(localized: "\(name) role changed", comment: "Conversation row preview when a member's admin role changes. %@ is the member's name."),
        icon: "star.circle",
        color: .purple
      )
    case .deviceAdded:
      return MemberChangeInfo(
        text: String(localized: "\(name) added device", comment: "Conversation row preview when a member adds a device. %@ is the member's name."),
        icon: "laptopcomputer.and.iphone",
        color: Color.accentColor
      )
    case .deviceRemoved:
      return MemberChangeInfo(
        text: String(localized: "\(name) removed device", comment: "Conversation row preview when a member removes a device. %@ is the member's name."),
        icon: "iphone.slash",
        color: .orange
      )
    }
  }
}
