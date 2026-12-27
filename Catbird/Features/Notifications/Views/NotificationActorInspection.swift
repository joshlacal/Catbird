import Foundation
import Petrel
import SwiftUI

// MARK: - Actor Inspection Routing & Formatting

enum NotificationActorInspectionRoute: Equatable, Sendable {
  case postLikes(String)
  case postReposts(String)
  case sheet
}

enum NotificationActorInspection {
  /// Number of additional actors beyond the avatars rendered in `AvatarStack`.
  static func overflowCount(renderedCount: Int, totalCount: Int) -> Int {
    max(0, totalCount - max(0, renderedCount))
  }

  /// VoiceOver label for the `+N` overflow button in `AvatarStack`.
  static func overflowAccessibilityLabel(totalCount: Int) -> String {
    String(
      localized: "Show all \(totalCount) people",
      comment: "Accessibility label for +N overflow pill in notification avatar stack"
    )
  }

  /// Resolves where tapping the `+N` overflow pill should navigate.
  ///
  /// Complete groups stay in `NotificationActorsSheet` without extra network calls.
  /// Truncated like/repost/feed-like groups route to existing paginated actor lists.
  static func route(for group: GroupedNotification) -> NotificationActorInspectionRoute {
    guard group.displayCount > group.notifications.count, group.relatedPostURIs.count <= 1 else {
      return .sheet
    }

    if let likesURI = likesTargetURI(for: group) {
      return .postLikes(likesURI.uriString())
    }
    if let repostsURI = repostsTargetURI(for: group) {
      return .postReposts(repostsURI.uriString())
    }
    return .sheet
  }

  private static func likesTargetURI(for group: GroupedNotification) -> ATProtocolURI? {
    switch group.type {
    case .like:
      group.subjectPost?.uri ?? group.notifications.first?.reasonSubject
    case .likeViaRepost:
      group.subjectPost?.uri ?? NotificationCard.resolvedViaRepostPostURI(from: group.notifications.first)
    case .feedgenLike:
      group.notifications.first?.reasonSubject
    default:
      nil
    }
  }

  private static func repostsTargetURI(for group: GroupedNotification) -> ATProtocolURI? {
    switch group.type {
    case .repost:
      group.subjectPost?.uri ?? group.notifications.first?.reasonSubject
    case .repostViaRepost:
      group.subjectPost?.uri ?? NotificationCard.resolvedViaRepostPostURI(from: group.notifications.first)
    default:
      nil
    }
  }

  /// Truthful truncation footer shown in `NotificationActorsSheet` when only a subset is loaded.
  static func truncationFooterText(for group: GroupedNotification, actorCount: Int) -> String? {
    let loadedCount = group.notifications.count
    let totalCount = group.displayCount
    guard totalCount > loadedCount else { return nil }
    if actorCount < loadedCount {
      return String(
        localized: "Showing people from \(loadedCount) of \(totalCount) notifications",
        comment: "A partial notification group includes multiple events from the same person"
      )
    }
    return String(
      localized: "Showing \(loadedCount) of \(totalCount) people",
      comment: "Footer in the notification actors sheet when only a subset of actors is loaded"
    )
  }
}

// MARK: - FollowGroupViewAllRow

/// Disclosure footer row appended to an expanded follow group when the server returned a subset.
struct FollowGroupViewAllRow: View {
  let totalCount: Int
  var leadingIndent: CGFloat = FollowGroupFollowerRow.defaultLeadingIndent
  let onTap: () -> Void

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.horizontalSizeClass) private var hSizeClass

  private var contentMaxWidth: CGFloat {
    hSizeClass == .compact ? .infinity : 600
  }

  var body: some View {
    Button(action: onTap) {
      HStack(spacing: Space.sm) {
        Text(
          "View all \(totalCount) followers",
          comment: "Disclosure row at the bottom of an expanded follow notification group"
        )
        .appFont(AppTextRole.headline)
        .foregroundStyle(theme.accentText)
        .lineLimit(1)

        Spacer(minLength: 0)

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
      Text("Opens full followers list", comment: "VoiceOver hint for viewing all followers from a notification group")
    )
    .padding(.leading, leadingIndent)
    .padding(.trailing, Space.lg)
    .frame(maxWidth: contentMaxWidth, alignment: .leading)
    .frame(maxWidth: .infinity, alignment: .center)
  }
}

// MARK: - NotificationActorsSheet

/// Sheet listing all actors in a grouped notification (e.g. starter pack joins, complete small
/// like/repost groups) with profile navigation, inline follow actions, and a truncation footer
/// when only a subset of actors was returned by the server.
struct NotificationActorsSheet: View {
  let group: GroupedNotification
  let onSelectProfile: (String) -> Void

  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme

  private var uniqueNotifications: [AppBskyNotificationListNotifications.Notification] {
    var seen = Set<String>()
    return group.notifications.filter { seen.insert($0.author.did.didString()).inserted }
  }

  private var sheetTitle: String {
    switch group.type {
    case .starterpackJoined:
      return String(
        localized: "Starter Pack Signups",
        comment: "Sheet title listing people who joined via a starter pack"
      )
    case .feedgenLike:
      return String(localized: "Liked Your Feed", comment: "Sheet title listing people who liked a custom feed")
    case .like, .likeViaRepost:
      return String(localized: "Liked By", comment: "Sheet title listing people who liked a post")
    case .repost, .repostViaRepost:
      return String(localized: "Reposted By", comment: "Sheet title listing people who reposted a post")
    default:
      return String(localized: "People", comment: "Fallback sheet title listing actors in a grouped notification")
    }
  }

  var body: some View {
    NavigationStack {
      List {
        ForEach(uniqueNotifications, id: \.cid) { notification in
          FollowGroupFollowerRow(
            notification: notification,
            showsDivider: false,
            leadingIndent: Space.lg,
            onTap: {
              onSelectProfile(notification.author.did.didString())
            }
          )
          .listRowInsets(EdgeInsets())
        }

        if let truncationText = NotificationActorInspection.truncationFooterText(
          for: group,
          actorCount: uniqueNotifications.count
        ) {
          Text(truncationText)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, Space.lg)
            .padding(.vertical, Space.md)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(theme.surface(.canvas))
        }
      }
      .listStyle(.plain)
      .background(theme.surface(.canvas))
      .navigationTitle(sheetTitle)
      .modifier(ActorsSheetInlineTitleModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") { dismiss() }
        }
      }
    }
    .catbirdSheetChrome(detents: [.medium, .large])
  }
}

private struct ActorsSheetInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.toolbarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
