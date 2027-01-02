import CatbirdMLSCore
import SwiftUI

struct WorkspaceChannelRowPresentation {
  let channel: ChannelRecordDto
  let isSelected: Bool
  let unreadCount: Int
  let mentionCount: Int
  let isMuted: Bool
  let hasWarning: Bool

  var isRoleGated: Bool { !channel.spaceUri.hasSuffix("/default") }
  var isRestrictedPost: Bool { channel.postPolicy != .allMembers }
  var isUnreadActive: Bool { unreadCount > 0 && !isMuted }

  var leadingSymbol: String {
    if isRoleGated { return "lock.fill" }
    if isRestrictedPost { return "megaphone.fill" }
    return "number"
  }

  var accessibilityLabel: Text {
    var descriptors: [String] = []
    if isRoleGated { descriptors.append(String(localized: "private channel")) }
    if isRestrictedPost { descriptors.append(String(localized: "announcements")) }
    if channel.archived { descriptors.append(String(localized: "archived")) }
    if unreadCount > 0 { descriptors.append(String(localized: "unread")) }
    if descriptors.isEmpty {
      return Text(verbatim: "#\(channel.name)")
    }
    return Text(verbatim: "#\(channel.name), \(descriptors.joined(separator: ", "))")
  }
}

struct WorkspaceChannelRowView: View {
  let presentation: WorkspaceChannelRowPresentation
  let onTap: () -> Void
  /// Set for people who can edit the channel.
  let onEdit: (() -> Void)?
  /// Set when the channel has unread messages the person can mark as read.
  var onMarkRead: (() -> Void)?

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    Button(action: onTap) {
      Group {
        if dynamicTypeSize.isAccessibilitySize {
          VStack(alignment: .leading, spacing: Space.xs) {
            titleLine
            accessoryBadges
          }
        } else {
          HStack(spacing: Space.sm) {
            titleLine
            Spacer(minLength: Space.xs)
            accessoryBadges
          }
        }
      }
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.sm)
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
      .background {
        if presentation.isSelected {
          Radius.md.shape
            .fill(theme.surface(.elevated))
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .contextMenu {
      if let onMarkRead, presentation.unreadCount > 0 {
        Button(action: onMarkRead) {
          Label {
            Text("Mark as Read", comment: "Button that marks a workspace channel as read.")
          } icon: {
            Image(systemName: "checkmark.circle")
          }
        }
      }
      if let onEdit {
        Button(action: onEdit) {
          Label {
            Text("Edit Channel", comment: "Button that edits a workspace channel.")
          } icon: {
            Image(systemName: "pencil")
          }
        }
      }
    }
    .accessibilityAddTraits(presentation.isSelected ? .isSelected : [])
    .accessibilityLabel(presentation.accessibilityLabel)
    .accessibilityIdentifier("workspaces.channel.\(presentation.channel.rkey)")
  }

  private var titleLine: some View {
    HStack(spacing: Space.sm) {
      Image(systemName: presentation.leadingSymbol)
        .catbirdSymbol(.compact, weight: .semibold)
        .foregroundStyle(
          presentation.isSelected
            ? theme.accentChrome
            : (presentation.isMuted || presentation.channel.archived ? theme.text(.tertiary) : theme.text(.secondary))
        )
        .frame(width: IconSize.md)
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(verbatim: presentation.channel.name)
          .appFont(
            AppTextRole.body.weight(presentation.isUnreadActive || presentation.isSelected ? .semibold : .regular)
          )
          .foregroundStyle(
            presentation.channel.archived || presentation.isMuted ? theme.text(.secondary) : theme.text(.primary)
          )
          .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)

        if let topic = presentation.channel.topic?.trimmingCharacters(in: .whitespacesAndNewlines),
          !topic.isEmpty
        {
          Text(verbatim: topic)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.tertiary))
            .lineLimit(1)
        }
      }
    }
  }

  private var accessoryBadges: some View {
    HStack(spacing: Space.xs) {
      if presentation.channel.archived {
        Image(systemName: "archivebox")
          .catbirdSymbol(.inline)
          .foregroundStyle(theme.text(.tertiary))
      }
      if presentation.isMuted {
        Image(systemName: "bell.slash")
          .catbirdSymbol(.inline)
          .foregroundStyle(theme.text(.tertiary))
      }
      if presentation.hasWarning {
        Image(systemName: "exclamationmark.triangle.fill")
          .catbirdSymbol(.inline)
          .foregroundStyle(theme.semantic(.warning))
      }
      if presentation.mentionCount > 0 && !presentation.isMuted {
        CatbirdNewCount(count: presentation.mentionCount)
      } else if presentation.unreadCount > 0 && !presentation.isMuted {
        CatbirdNewDot()
      }
    }
  }
}
