//
//  CircleFeedItemRow.swift
//  Catbird
//

import Petrel
import PetrelCatbird
import SwiftUI

/// One Circle feed row: a plaintext post, an opened encrypted post, the state
/// of an encrypted post that is not readable yet (Review Focus 5), or, for a
/// post variant this build does not know (an encrypted post reaching a client
/// without encryption support), an update prompt.
struct CircleFeedItemRow: View {
  let item: BlueCatbirdCircleDefs.FeedItem
  let opened: CircleOpenedItem?
  let ownerHandle: String?
  var retryError: String?
  @Binding var path: CatbirdNavigationPath
  let appState: AppState
  var onRetry: (() -> Void)?

  var body: some View {
    if let row = PostView.circleRow(
      item: item, opened: opened, path: $path, appState: appState, isSelectable: false
    ) {
      row
        .catbirdAccessibleContainerAction(CatbirdAccessibilityCopy.openPost) {
          openThread()
        }
    } else {
      CircleEncryptedStatusRow(
        state: Self.statusState(item: item, opened: opened),
        ownerHandle: ownerHandle,
        retryError: retryError,
        onRetry: onRetry
      )
    }
  }

  /// The post with its replies. A row whose post has no address opens nothing.
  static func threadDestination(for item: BlueCatbirdCircleDefs.FeedItem) -> NavigationDestination? {
    item.post.postURI.map { .circlePost($0, item.circle) }
  }

  private func openThread() {
    guard let destination = Self.threadDestination(for: item) else { return }
    path.append(destination)
  }

  /// Resolves the renderable `FeedViewPost` for a Circle feed item.
  /// Encrypted Circles never fall back to `item.post.feedViewPost` and require
  /// an encrypted item with an opened `.post` result.
  static func resolvedFeedViewPost(
    item: BlueCatbirdCircleDefs.FeedItem, opened: CircleOpenedItem?
  ) -> AppBskyFeedDefs.FeedViewPost? {
    if item.circle.isEncrypted {
      return item.post.isEncrypted ? opened?.feedViewPost : nil
    }
    return item.post.feedViewPost ?? opened?.feedViewPost
  }

  /// The placeholder for a row that is not a renderable post.
  static func statusState(
    item: BlueCatbirdCircleDefs.FeedItem, opened: CircleOpenedItem?
  ) -> CircleEncryptedStatusRow.State {
    if case .unexpected = item.post { return .updateRequired }
    if item.circle.isEncrypted && !item.post.isEncrypted { return .unverifiable }
    switch opened {
    case .pendingKey?: return .waitingForKey
    case .unverifiable?: return .unverifiable
    case .postedBeforeJoined?: return .postedBeforeJoined
    case .unavailable?: return .unavailable
    case .retryLater?: return .waiting
    case .post?, nil: return .opening
    }
  }

  /// Identity that changes when the row's content or counts change.
  static func identity(item: BlueCatbirdCircleDefs.FeedItem, opened: CircleOpenedItem?) -> String {
    let uri = item.post.postURI?.uriString() ?? "unknown"
    guard let post = Self.resolvedFeedViewPost(item: item, opened: opened)?.post else {
      return "\(uri)-\(statusIdentity(item: item, opened: opened))"
    }
    return "\(uri)-\(post.replyCount ?? 0)-\(post.likeCount ?? 0)-\(post.viewer?.like != nil)"
  }

  private static func statusIdentity(
    item: BlueCatbirdCircleDefs.FeedItem, opened: CircleOpenedItem?
  ) -> String {
    if case .unexpected = item.post { return "update" }
    if item.circle.isEncrypted && !item.post.isEncrypted { return "unverifiable" }
    switch opened {
    case .pendingKey(_, let version)?: return "pending-\(version)"
    case .unverifiable?: return "unverifiable"
    case .postedBeforeJoined?: return "before-joined"
    case .unavailable?: return "unavailable"
    case .retryLater?: return "retry"
    default: return item.post.postURI == nil ? "update" : "opening"
    }
  }
}

/// Placeholder for an encrypted Circle post that cannot be shown yet.
struct CircleEncryptedStatusRow: View {
  enum State: Equatable, Sendable {
    case opening
    /// The MLS client (and so the opener) is not up yet (I11).
    case waiting
    case waitingForKey
    case unverifiable
    /// Sealed before this member's access began (I12).
    case postedBeforeJoined
    /// A post variant this build cannot read.
    case updateRequired
    /// This device's key store could not be read right now (I3).
    case unavailable

    var title: String {
      String(localized: "Encrypted post", comment: "Placeholder row title for an end-to-end encrypted Circle post.")
    }
  }

  /// Title and detail for `state` (shared by feed rows and thread placeholders).
  static func copy(for state: State, ownerHandle: String?) -> (title: String, detail: String) {
    let title = state.title
    switch state {
    case .opening:
      return (title, String(localized: "Opening…", comment: "Status detail while decrypting an encrypted Circle post."))
    case .waiting:
      return (title, String(localized: "Waiting…", comment: "Status detail while waiting for encryption services or author epoch to open a Circle post."))
    case .postedBeforeJoined:
      return (title, String(localized: "Posted before you joined", comment: "Status detail when an encrypted Circle post was sealed before this member gained key access."))
    case .waitingForKey:
      if let ownerHandle {
        return (
          title,
          String(
            localized: "Waiting for @\(ownerHandle) to refresh your access.",
            comment: "Status detail when waiting for the Circle owner to wrap a new key — %1$@ is the owner's handle (without @)."
          )
        )
      }
      return (
        title,
        String(
          localized: "Waiting for the Circle owner to refresh your access.",
          comment: "Status detail when waiting for the Circle owner to wrap a new key and their handle is not yet known."
        )
      )
    case .unverifiable:
      return (title, String(localized: "Couldn’t verify this post’s author", comment: "Status detail when an encrypted Circle post's signature or author epoch fails verification."))
    case .updateRequired:
      return (title, String(localized: "Update Catbird to view this post", comment: "Status detail when a Circle post uses an unknown newer format requiring an app update."))
    case .unavailable:
      return (title, String(localized: "Unavailable on this device right now", comment: "Status detail when the device keychain is unavailable so the Circle post cannot be decrypted."))
    }
  }

  static func iconName(for state: State) -> String {
    switch state {
    case .opening, .waiting: return "lock"
    case .postedBeforeJoined: return "clock.badge.xmark"
    case .waitingForKey: return "lock.badge.clock"
    case .unverifiable: return "lock.trianglebadge.exclamationmark"
    case .updateRequired: return "arrow.down.app"
    case .unavailable: return "lock.slash"
    }
  }

  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.openURL) private var openURL

  let state: State
  let ownerHandle: String?
  var retryError: String?
  var onRetry: (() -> Void)?
  var onUpdateApp: (() -> Void)?

  var body: some View {
    HStack(alignment: .top, spacing: Space.md) {
      Image(systemName: iconName)
        .appFont(AppTextRole.title3)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .frame(width: AvatarSize.md, height: AvatarSize.md)
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: Space.xs) {
        Text(title)
          .appFont(AppTextRole.subheadline.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.primary))
        Text(detail)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
          .fixedSize(horizontal: false, vertical: true)
        if let retryError {
          Text(retryError)
            .appFont(AppTextRole.caption)
            .foregroundStyle(catbirdTheme.semantic(.danger))
            .fixedSize(horizontal: false, vertical: true)
        }
      }

      Spacer(minLength: 0)

      trailingAccessory
    }
    .padding(.horizontal, Space.screenMargin)
    .padding(.vertical, Space.md)
    .accessibilityElement(children: hasInlineAction ? .contain : .combine)
  }

  @ViewBuilder
  private var trailingAccessory: some View {
    if state == .opening || state == .waiting {
      ProgressView()
        .controlSize(.small)
    } else if let action = recoveryAction {
      Button {
        action.perform()
      } label: {
        Label(action.title, systemImage: action.systemImage)
      }
      .buttonStyle(.catbird(.tonal, size: .sm))
      .accessibilityLabel(action.accessibilityLabel)
    }
  }

  private var hasInlineAction: Bool {
    recoveryAction != nil
  }

  private struct RecoveryAction {
    let title: LocalizedStringKey
    let systemImage: String
    let accessibilityLabel: Text
    let perform: () -> Void
  }

  private var recoveryAction: RecoveryAction? {
    switch state {
    case .unavailable:
      guard let onRetry else { return nil }
      return RecoveryAction(
        title: "Retry",
        systemImage: "arrow.clockwise",
        accessibilityLabel: Text(
          "Retry opening encrypted post",
          comment: "Accessibility label for retrying an unavailable encrypted Circle post."
        ),
        perform: onRetry
      )
    case .waitingForKey:
      guard let onRetry else { return nil }
      return RecoveryAction(
        title: "Refresh",
        systemImage: "arrow.clockwise",
        accessibilityLabel: Text(
          "Refresh Circle access",
          comment: "Accessibility label for refreshing encryption keys for a pending Circle post."
        ),
        perform: onRetry
      )
    case .unverifiable:
      guard let onRetry else { return nil }
      return RecoveryAction(
        title: "Retry",
        systemImage: "arrow.clockwise",
        accessibilityLabel: Text(
          "Retry verifying encrypted post",
          comment: "Accessibility label for retrying verification of an encrypted Circle post."
        ),
        perform: onRetry
      )
    case .updateRequired:
      return RecoveryAction(
        title: "Update",
        systemImage: "arrow.down.app",
        accessibilityLabel: Text(
          "Update Catbird",
          comment: "Accessibility label for opening updates when an encrypted Circle post requires a newer app version."
        ),
        perform: {
          if let onUpdateApp {
            onUpdateApp()
          } else if let url = URL(string: "https://catbird.blue") {
            openURL(url)
          }
        }
      )
    case .opening, .waiting, .postedBeforeJoined:
      return nil
    }
  }

  private var iconName: String { Self.iconName(for: state) }
  private var title: String { Self.copy(for: state, ownerHandle: ownerHandle).title }
  private var detail: String { Self.copy(for: state, ownerHandle: ownerHandle).detail }
}
