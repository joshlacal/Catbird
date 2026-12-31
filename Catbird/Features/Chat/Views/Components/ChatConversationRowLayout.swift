import SwiftUI

/// The one conversation-list row layout for Bluesky DMs and encrypted chats: same
/// avatar size, spacing, fonts, unread dot and timestamp. A lock marks encrypted
/// rows, and a stored composer draft replaces the preview with "Draft: …".
struct ChatConversationRowLayout<Avatar: View, TitleAccessory: View, Preview: View>: View {
  let title: String
  let isEncrypted: Bool
  let isMuted: Bool
  let unreadCount: Int
  var isPinned: Bool = false
  var isManuallyUnread: Bool = false
  let date: Date?
  let draftText: String?
  var hasFailedSend: Bool = false
  /// The preview line as plain text, for VoiceOver.
  let previewAccessibilityText: String
  @ViewBuilder let avatar: () -> Avatar
  /// Small marks after the name (verification, a sync warning).
  @ViewBuilder let titleAccessory: () -> TitleAccessory
  @ViewBuilder let preview: () -> Preview

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.locale) private var locale

  private var hasUnread: Bool { unreadCount > 0 || isManuallyUnread }
  private var previewLine: ChatListPreviewLine {
    .resolve(draftText: draftText, hasFailedSend: hasFailedSend)
  }
  private var timestamp: String? {
    date.map { ChatListTimestampFormatter.label(for: $0, locale: locale) }
  }

  var body: some View {
    HStack(alignment: .center, spacing: Space.md) {
      unreadDot
      avatar()
        .frame(width: AvatarSize.lg, height: AvatarSize.lg)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Space.xs) {
        titleRow
        previewView
      }
    }
    .padding(.vertical, Space.sm)
    .contentShape(Rectangle())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilitySummary)
    .accessibilityAddTraits(.isButton)
    .alignmentGuide(.listRowSeparatorLeading) { _ in
      Space.sm + Space.md + AvatarSize.lg + Space.md
    }
    .alignmentGuide(.listRowSeparatorTrailing) { dimensions in dimensions.width }
  }

  private var unreadDot: some View {
    Circle()
      .fill(isMuted ? theme.text(.tertiary) : theme.newMark)
      .frame(width: Space.sm, height: Space.sm)
      .opacity(hasUnread ? 1 : 0)
      .accessibilityHidden(true)
  }

  private var titleRow: some View {
    HStack(spacing: Space.xs) {
      if isEncrypted {
        Image(systemName: "lock.fill")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.semantic(.encryptionShield))
          .accessibilityHidden(true)
      }
      Text(title)
        .appFont(AppTextRole.callout.weight(hasUnread ? .semibold : .regular))
        .foregroundStyle(theme.text(.primary))
        .lineLimit(1)
      titleAccessory()
      if isMuted {
        Image(systemName: "bell.slash.fill")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .accessibilityHidden(true)
      }
      Spacer(minLength: Space.sm)
      if isPinned {
        Image(systemName: "pin.fill")
          .appFont(AppTextRole.caption2)
          .foregroundStyle(theme.text(.tertiary))
          .accessibilityHidden(true)
      }
      if let timestamp {
        Text(timestamp)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
      }
    }
  }

  @ViewBuilder
  private var previewView: some View {
    Group {
      switch previewLine {
      case .notDelivered:
        HStack(spacing: Space.xs) {
          Image(systemName: "exclamationmark.circle.fill")
            .accessibilityHidden(true)
          Text(
            "Not Delivered",
            comment: "Conversation row alert when one or more outgoing messages failed to send"
          )
        }
        .foregroundStyle(theme.semantic(.danger))
      case .draft(let text):
        let label = Text("Draft:", comment: "Prefix of a conversation row preview showing unsent composer text")
          .foregroundStyle(theme.semantic(.danger))
        Text("\(label) \(text)", comment: "Conversation row preview of a draft. %1$@ is the Draft: prefix, %2$@ the draft text.")
          .foregroundStyle(theme.text(.secondary))
      case .lastMessage:
        preview()
          .foregroundStyle(theme.text(.secondary))
      }
    }
    .appFont(AppTextRole.footnote)
    .lineLimit(2)
    .multilineTextAlignment(.leading)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var accessibilitySummary: String {
    var parts: [String] = []
    if isEncrypted {
      parts.append(String(localized: "Encrypted chat with \(title)", comment: "VoiceOver prefix for an encrypted conversation row. %@ is the chat name."))
    } else {
      parts.append(String(localized: "Conversation with \(title)", comment: "VoiceOver prefix for a direct message row (%@ = participant name)"))
    }
    if isPinned {
      parts.append(String(localized: "Pinned", comment: "VoiceOver status when a conversation is pinned"))
    }
    if unreadCount > 0 {
      parts.append(String(localized: "\(unreadCount) unread messages", comment: "VoiceOver unread count for a conversation (%lld = unread message count)"))
    } else if isManuallyUnread {
      parts.append(
        String(
          localized: "Marked as unread",
          comment: "VoiceOver status when a conversation is manually marked unread"
        )
      )
    }
    if isMuted {
      parts.append(String(localized: "Muted", comment: "VoiceOver status when a conversation is muted"))
    }
    switch previewLine {
    case .notDelivered:
      parts.append(
        String(
          localized: "Not Delivered",
          comment: "VoiceOver status when a conversation has failed outgoing messages"
        )
      )
      if !previewAccessibilityText.isEmpty {
        parts.append(previewAccessibilityText)
      }
    case .draft(let text):
      parts.append(String(localized: "Draft: \(text)", comment: "VoiceOver for a conversation row showing an unsent draft. %@ is the draft text."))
    case .lastMessage:
      parts.append(previewAccessibilityText)
    }
    if let timestamp {
      parts.append(timestamp)
    }
    return parts.joined(separator: ", ")
  }
}
