import Petrel
import SwiftUI

// MARK: - FollowGroupFollowerRow

/// One follower inside an expanded grouped-follow notification.
///
/// Each follower is its own List row inserted under the group's header row, rather than
/// content appended inside the header row. Growing a single row made List resize it a frame
/// ahead of its content, so the header slid down mid-row and back up on every toggle.
struct FollowGroupFollowerRow: View {
  let notification: AppBskyNotificationListNotifications.Notification
  let showsDivider: Bool
  let onTap: () -> Void

  @Environment(AppState.self) private var appState: AppState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.horizontalSizeClass) private var hSizeClass

  /// Lines the avatar up under the group's avatar stack (card leading inset + icon column).
  private static let leadingIndent = Space.x5l + Space.sm
  private static let avatarSize = AvatarSize.md

  private var contentMaxWidth: CGFloat {
    hSizeClass == .compact ? .infinity : 600
  }

  private var displayName: String {
    let trimmed = notification.author.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let trimmed, !trimmed.isEmpty { return trimmed }
    return notification.author.handle.description
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button(action: onTap) {
        HStack(spacing: Space.md) {
          NotificationAuthorAvatar(author: notification.author, size: Self.avatarSize)

          VStack(alignment: .leading, spacing: Space.hairline) {
            HStack(spacing: Space.xs) {
              Text(displayName)
                .appFont(AppTextRole.headline)
                .foregroundStyle(theme.text(.primary))
                .lineLimit(1)
                .truncationMode(.tail)

              if let badgeKind = VerificationBadge.kind(
                for: notification.author.verification,
                did: notification.author.did,
                hideBadges: appState.preferencesManager.hideVerificationBadges
              ) {
                VerificationBadgeView(kind: badgeKind)
                  .appFont(AppTextRole.caption)
              }
            }

            Text(verbatim: "@\(notification.author.handle)")
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(1)
          }

          Spacer(minLength: Space.sm)

          Image(systemName: "chevron.forward")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .accessibilityHidden(true)
        }
        .padding(.vertical, Space.md)
        .frame(minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityHint(
        Text("Opens profile", comment: "VoiceOver hint on a follower row in an expanded follow notification")
      )

      if showsDivider {
        CatbirdHairline(extent: .leadingInset(Self.avatarSize + Space.md))
      }
    }
    .padding(.leading, Self.leadingIndent)
    .padding(.trailing, Space.lg)
    .frame(maxWidth: contentMaxWidth, alignment: .leading)
    .frame(maxWidth: .infinity, alignment: .center)
  }
}
