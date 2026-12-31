#if os(macOS)
import CatbirdMLSCore
import Petrel
import SwiftUI

// MARK: - macOS Unified Conversation Row

/// Displays a single conversation row in the macOS sidebar, handling both Bluesky DM
/// and MLS encrypted conversation types with Mac-native density and CatbirdTheme tokens.
struct MacOSUnifiedConversationRow: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  let item: UnifiedConversation
  let currentUserDID: String
    var isPinned: Bool = false
    var isManuallyUnread: Bool = false

  var body: some View {
    switch item {
    case .bluesky(let convo):
      blueskyRow(convo)
    case .mls(let convo, let participants, let unreadCount, let lastMessage, let memberChange, _):
      mlsRow(
        convo,
        participants: participants,
        unreadCount: unreadCount,
        lastMessage: lastMessage,
        memberChange: memberChange
      )
    }
  }

  // MARK: - Bluesky DM Row

    @ViewBuilder
    private func blueskyRow(_ convo: ChatBskyConvoDefs.ConvoView) -> some View {
      let otherMembers = convo.members.filter { $0.did.description != currentUserDID }
      let primaryMember = otherMembers.first
      let hasUnread = convo.unreadCount > 0 || isManuallyUnread

      HStack(spacing: Space.md) {
        CatbirdAvatar(
          url: primaryMember?.avatar.flatMap { URL(string: $0.description) },
          displayName: primaryMember?.displayName,
          handle: primaryMember?.handle.description,
          size: AvatarSize.md,
          did: primaryMember?.did.didString()
        )

        VStack(alignment: .leading, spacing: Space.hairline) {
          blueskyTitleRow(convo: convo, otherMembers: otherMembers, hasUnread: hasUnread)
          blueskyPreviewRow(convo: convo)
        }
      }
      .padding(.vertical, Space.xs)
      .contentShape(Rectangle())
    }

    @ViewBuilder
    private func blueskyTitleRow(
      convo: ChatBskyConvoDefs.ConvoView,
      otherMembers: [ChatBskyActorDefs.ProfileViewBasic],
      hasUnread: Bool
    ) -> some View {
      HStack(spacing: Space.xs) {
        Text(displayName(for: otherMembers))
          .appFont(AppTextRole.body.weight(hasUnread ? .semibold : .regular))
          .foregroundStyle(theme.text(.primary))
          .lineLimit(1)
          .truncationMode(.tail)

        if let badgeKind = verifiedBadgeKind(for: otherMembers) {
          VerificationBadgeView(kind: badgeKind)
            .appFont(AppTextRole.caption)
        }

        if convo.muted {
          Image(systemName: "speaker.slash.fill")
            .catbirdSymbol(.inline)
            .foregroundStyle(theme.text(.tertiary))
            .accessibilityLabel(Text("Muted", comment: "Accessibility label for muted conversation icon."))
        }

        Spacer(minLength: Space.xs)

        if isPinned {
          pinIndicator
        }

        if let lastMessage = convo.lastMessage,
          case .chatBskyConvoDefsMessageView(let msg) = lastMessage
        {
          Text(msg.sentAt.date, style: .relative)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.tertiary))
            .lineLimit(1)
        }
      }
    }

    @ViewBuilder
    private func blueskyPreviewRow(convo: ChatBskyConvoDefs.ConvoView) -> some View {
      HStack(spacing: Space.sm) {
        if ChatPendingSendStore.shared.hasFailedSend(
          for: ChatPendingSendKey(accountDID: currentUserDID, conversationID: convo.id)
        ) {
          notDeliveredLabel
        } else if let lastMessage = convo.lastMessage {
          Text(lastMessageText(lastMessage))
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
            .truncationMode(.tail)
        }

        Spacer(minLength: Space.xs)

        if convo.unreadCount > 0 {
          unreadPill(count: convo.unreadCount)
        } else if isManuallyUnread {
          manualUnreadDot(isMuted: convo.muted)
        }
      }
    }

    // MARK: - MLS Row

    @ViewBuilder
    private func mlsRow(
      _ convo: MLSConversationModel,
      participants: [MLSParticipantViewModel],
      unreadCount: Int,
      lastMessage: MLSLastMessagePreview?,
      memberChange: MemberChangeInfo?
    ) -> some View {
      let hasUnread = unreadCount > 0 || isManuallyUnread

      HStack(spacing: Space.md) {
        groupAvatar(participants: participants)

        VStack(alignment: .leading, spacing: Space.hairline) {
          mlsTitleRow(convo: convo, participants: participants, hasUnread: hasUnread)
          mlsPreviewRow(
            convo: convo,
            participants: participants,
            unreadCount: unreadCount,
            lastMessage: lastMessage,
            memberChange: memberChange
          )
        }
      }
      .padding(.vertical, Space.xs)
      .contentShape(Rectangle())
    }

    @ViewBuilder
    private func mlsTitleRow(
      convo: MLSConversationModel,
      participants: [MLSParticipantViewModel],
      hasUnread: Bool
    ) -> some View {
      HStack(spacing: Space.xs) {
        HStack(spacing: Space.xs) {
          Image(systemName: "lock.fill")
            .catbirdSymbol(.inline, weight: .semibold)
            .foregroundStyle(theme.semantic(.encryptionShield))

          Text(groupName(convo, participants: participants))
            .appFont(AppTextRole.body.weight(hasUnread ? .semibold : .regular))
            .foregroundStyle(theme.text(.primary))
            .lineLimit(1)
            .truncationMode(.tail)

          if convo.isMuted {
            Image(systemName: "speaker.slash.fill")
              .catbirdSymbol(.inline)
              .foregroundStyle(theme.text(.tertiary))
              .accessibilityLabel(
                Text("Muted", comment: "Accessibility label for muted encrypted conversation icon.")
              )
          }

          if appState.mlsSyncIncompleteConversationIDs.contains(convo.conversationID) {
            Image(systemName: "exclamationmark.arrow.triangle.2.circlepath")
              .catbirdSymbol(.inline)
              .foregroundStyle(theme.semantic(.warning))
              .help(
                Text(
                  "Couldn’t update. Catbird will try again.",
                  comment: "Tooltip for incomplete MLS conversation sync."
                )
              )
              .accessibilityLabel(Text("Couldn’t update. Catbird will try again."))
              .accessibilityIdentifier("mls-sync-incomplete-row")
          }
        }

        Spacer(minLength: Space.xs)

        if isPinned {
          pinIndicator
        }

        Text(convo.updatedAt, style: .relative)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.tertiary))
          .lineLimit(1)
      }
    }

    @ViewBuilder
    private func mlsPreviewRow(
      convo: MLSConversationModel,
      participants: [MLSParticipantViewModel],
      unreadCount: Int,
      lastMessage: MLSLastMessagePreview?,
      memberChange: MemberChangeInfo?
    ) -> some View {
      HStack(spacing: Space.sm) {
        if ChatPendingSendStore.shared.hasFailedSend(
          for: ChatPendingSendKey(accountDID: currentUserDID, conversationID: convo.conversationID)
        ) {
          notDeliveredLabel
        } else if let memberChange {
          Text(memberChange.text)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.semantic(.warning))
            .lineLimit(1)
            .truncationMode(.tail)
        } else if let lastMessage {
          Text(lastMessage.text)
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
            .truncationMode(.tail)
        } else {
          Text(
            "\(participants.count) members",
            comment: "Fallback subtitle showing number of members in an encrypted conversation (%lld = member count)"
          )
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)
        }

        Spacer(minLength: Space.xs)

        if unreadCount > 0 {
          unreadPill(count: unreadCount)
        } else if isManuallyUnread {
          manualUnreadDot(isMuted: convo.isMuted)
        }
      }
    }

  // MARK: - Not Delivered Label

  private var notDeliveredLabel: some View {
    HStack(spacing: Space.xs) {
      Image(systemName: "exclamationmark.circle.fill")
        .accessibilityHidden(true)
      Text(
        "Not Delivered",
        comment: "Conversation row alert when one or more outgoing messages failed to send"
      )
    }
    .appFont(AppTextRole.subheadline)
    .foregroundStyle(theme.semantic(.danger))
    .lineLimit(1)
  }

    // MARK: - Pin & Unread Indicators

    private var pinIndicator: some View {
      Image(systemName: "pin.fill")
        .appFont(AppTextRole.caption2)
        .foregroundStyle(theme.text(.tertiary))
        .accessibilityLabel(Text("Pinned", comment: "Accessibility label for pinned conversation icon."))
    }

    private func manualUnreadDot(isMuted: Bool) -> some View {
      Circle()
        .fill(isMuted ? theme.text(.tertiary) : theme.newMark)
        .frame(width: Space.sm, height: Space.sm)
        .accessibilityLabel(
          Text("Marked as unread", comment: "Accessibility label for manually unread indicator.")
        )
    }

    private func unreadPill(count: Int) -> some View {
      Text(count, format: .number)
        .appFont(AppTextRole.caption2.weight(.semibold))
        .foregroundStyle(theme.onAccent)
        .padding(.horizontal, Space.sm)
        .padding(.vertical, Space.hairline)
        .background(theme.accentChrome, in: Radius.capsule)
    }
  }

  extension MacOSUnifiedConversationRow {

  // MARK: - Helpers

  private func displayName(for members: [ChatBskyActorDefs.ProfileViewBasic]) -> String {
    if members.isEmpty {
      return String(localized: "Conversation", comment: "Fallback title for a conversation with no visible members")
    }
    if members.count == 1, let member = members.first {
      return member.displayName.macOSNonEmpty ?? member.handle.description
    }
    let names = Array(members.prefix(3).map { $0.displayName.macOSNonEmpty ?? $0.handle.description })
    return names.joined(separator: ", ")
  }

  /// Verified badge for a 1:1 conversation only. A multi-member name is a
  /// joined list, where a single checkmark would be ambiguous.
  private func verifiedBadgeKind(
    for members: [ChatBskyActorDefs.ProfileViewBasic]
  ) -> VerificationBadgeKind? {
    guard members.count == 1, let member = members.first else { return nil }
    return VerificationBadge.kind(for: member.verification, did: member.did)
  }

  private func lastMessageText(_ message: ChatBskyConvoDefs.ConvoViewLastMessageUnion) -> String {
    switch message {
    case .chatBskyConvoDefsMessageView(let msg):
      return msg.text
    case .chatBskyConvoDefsDeletedMessageView:
      return String(localized: "Message deleted", comment: "Last message preview when the message was deleted")
    case .chatBskyConvoDefsSystemMessageView:
      return String(localized: "System message", comment: "Last message preview for a system message")
    case .unexpected:
      return ""
    }
  }

  private func groupName(_ convo: MLSConversationModel, participants: [MLSParticipantViewModel]) -> String {
    // One-on-one chats follow the other person's current profile; groups keep their title.
    MLSConversationDisplayTitle.resolve(
      storedTitle: convo.title,
      participants: participants,
      currentUserDID: currentUserDID
    ) ?? String(localized: "Group", comment: "Fallback title for an unnamed group conversation")
  }

  @ViewBuilder
  private func groupAvatar(participants: [MLSParticipantViewModel]) -> some View {
    let otherParticipants = participants.filter { $0.id != currentUserDID }
    let displayParticipants = Array(otherParticipants.prefix(2))

    ZStack {
      if displayParticipants.count >= 2 {
        CatbirdAvatar(
          url: displayParticipants[1].avatarURL,
          displayName: displayParticipants[1].displayName,
          handle: displayParticipants[1].handle,
          size: AvatarSize.xs,
          did: displayParticipants[1].id
        )
        .offset(x: Space.sm, y: Space.sm)

        CatbirdAvatar(
          url: displayParticipants[0].avatarURL,
          displayName: displayParticipants[0].displayName,
          handle: displayParticipants[0].handle,
          size: AvatarSize.xs,
          did: displayParticipants[0].id
        )
        .overlay {
          Circle().strokeBorder(theme.surface(.canvas), lineWidth: 2)
        }
        .offset(x: -Space.xs, y: -Space.xs)
      } else if let participant = displayParticipants.first {
        CatbirdAvatar(
          url: participant.avatarURL,
          displayName: participant.displayName,
          handle: participant.handle,
          size: AvatarSize.md,
          did: participant.id
        )
      } else {
        Circle()
          .fill(theme.surface(.elevated))
          .overlay {
            Image(systemName: "person.2.fill")
              .catbirdSymbol(.compact)
              .foregroundStyle(theme.text(.tertiary))
          }
      }
    }
    .frame(width: AvatarSize.md, height: AvatarSize.md)
  }
}
#endif
