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
  var leadingIndent: CGFloat = Self.defaultLeadingIndent
  let onTap: () -> Void

  @Environment(AppState.self) private var appState: AppState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.horizontalSizeClass) private var hSizeClass
  @State private var localIsFollowing: Bool?
  @State private var isUpdatingFollow = false

  /// Lines the avatar up under the group's avatar stack (card leading inset + icon column).
  static let defaultLeadingIndent = Space.x5l + Space.sm
  private static let avatarSize = AvatarSize.md

  private var contentMaxWidth: CGFloat {
    hSizeClass == .compact ? .infinity : 600
  }

  private var displayName: String {
    let trimmed = notification.author.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let trimmed, !trimmed.isEmpty { return trimmed }
    return notification.author.handle.description
  }

  private var authorDID: String {
    notification.author.did.didString()
  }

  private var isCurrentUser: Bool {
    authorDID == appState.userDID
  }

  private var isBlocked: Bool {
    notification.author.viewer?.blocking != nil || notification.author.viewer?.blockedBy == true
  }

  private var isFollowing: Bool {
    localIsFollowing ?? (notification.author.viewer?.following != nil)
  }

  private var followButtonState: FollowButtonState {
    if isBlocked { return .blocked }
    return isFollowing ? .following : .notFollowing
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: Space.sm) {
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

            Spacer(minLength: 0)
          }
          .padding(.vertical, Space.md)
          .frame(minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(
          Text("Opens profile", comment: "VoiceOver hint on a follower row in an expanded follow notification")
        )

        if !isCurrentUser {
          FollowButton(state: followButtonState, isLoading: isUpdatingFollow, size: .compact) {
            toggleFollow()
          }
          .disabled(isUpdatingFollow)
        } else {
          Image(systemName: "chevron.forward")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))
            .accessibilityHidden(true)
        }
      }

      if showsDivider {
        CatbirdHairline(extent: .leadingInset(Self.avatarSize + Space.md))
      }
    }
    .padding(.leading, leadingIndent)
    .padding(.trailing, Space.lg)
    .frame(maxWidth: contentMaxWidth, alignment: .leading)
    .frame(maxWidth: .infinity, alignment: .center)
  }

  private func toggleFollow() {
    guard !isUpdatingFollow, !isBlocked else { return }
    let previous = isFollowing
    let target = !previous
    localIsFollowing = target
    isUpdatingFollow = true
    let did = authorDID
    Task { @MainActor in
      defer { isUpdatingFollow = false }
      do {
        let succeeded = target
          ? try await appState.follow(did: did)
          : try await appState.unfollow(did: did)
        if !succeeded {
          localIsFollowing = previous
        }
      } catch {
        localIsFollowing = previous
        appState.toastManager.show(
          ToastItem(
            message: UserFacingError.message(
              for: error,
              action: target ? "follow this account" : "unfollow this account"
            ) ?? String(localized: "Couldn’t update follow state. Try again.", comment: "Error toast when follow toggle fails"),
            icon: "exclamationmark.triangle.fill"
          )
        )
      }
    }
  }
}
