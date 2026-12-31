//
//  CircleNotificationsSection.swift
//  Catbird
//

import Petrel
import PetrelCatbird
import SwiftUI

/// Section displaying private Circle notifications inside `NotificationsView`.
struct CircleNotificationsSection: View {
  let appState: AppState
  let navigationPath: Binding<CatbirdNavigationPath>

  init(appState: AppState, navigationPath: Binding<CatbirdNavigationPath>) {
    self.appState = appState
    self.navigationPath = navigationPath
  }

  var body: some View {
    let model = appState.circleNotificationsModel
    if !model.notifications.isEmpty || model.error != nil {
      Section {
        if let error = model.error {
          CatbirdNotice(
            tone: .warning,
            title: Text("Unable to load Circle activity"),
            message: Text(contentFreeErrorMessage(for: error)),
            actionTitle: Text("Retry")
          ) {
            Task {
              do {
                try await model.refresh()
              } catch {
                // Error is recorded in model.error
              }
            }
          }
          .catbirdNoticeRow()
          .padding(.horizontal, Space.screenMargin)
          .padding(.vertical, Space.sm)
          .listRowSeparator(.visible)
        }

        ForEach(model.notifications, id: \.id) { notification in
          CircleNotificationRow(
            notification: notification,
            onTap: {
              handleNotificationTap(notification)
            },
            onAvatarTap: {
              navigationPath.wrappedValue.append(NavigationDestination.profile(notification.actor.did.didString()))
            }
          )
          .listRowInsets(EdgeInsets())
          .listRowSeparator(.visible)
          .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
          .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
          .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
        }
#if DEBUG
        if let transport = appState.e2eCircleTransport {
          Button("Trigger Circle Push") {
            Task {
              await transport.enqueueGenericActivity()
              await appState.notificationManager.handlePush(["kind": "circle_activity"])
            }
          }
          .accessibilityIdentifier("e2e.circleActivityPush")
        }
#endif
      } header: {
        CatbirdSectionHeader("Circle Activity")
          .textCase(nil)
      }
    }
  }

  private func handleNotificationTap(_ notification: BlueCatbirdCircleDefs.Notification) {
    switch notification.reason {
    case .value_reply, .value_like:
      if let subject = notification.subject {
        navigationPath.wrappedValue.append(NavigationDestination.circlePost(subject, notification.circle))
      }
      // If subject is nil, fail closed: do not navigate
    case .value_invite:
      navigationPath.wrappedValue.append(NavigationDestination.circleDetail(notification.circle))
    case .unknown:
      break
    }
  }

  static func contentFreeErrorMessage(for error: CircleError) -> String {
    switch error {
    case .upstreamUnavailable:
      return String(localized: "Circle service is temporarily unavailable.", comment: "Content-free error message in Circle notifications when the service is down.")
    case .accessRemoved:
      return String(localized: "Access to Circle activity was removed.", comment: "Content-free error message in Circle notifications when membership was removed.")
    case .accessExpired:
      return String(localized: "Circle access expired. Please reauthorize.", comment: "Content-free error message in Circle notifications when authorization expired.")
    case .unsupportedPDS, .protocolRevisionMismatch:
      return String(localized: "Circle features are not supported by this server.", comment: "Content-free error message in Circle notifications when server lacks Circle support.")
    case .authRequired:
      return String(localized: "Authentication required to view Circle activity.", comment: "Content-free error message in Circle notifications when authentication is required.")
    case .notAuthorized:
      return String(localized: "Not authorized to view Circle activity.", comment: "Content-free error message in Circle notifications when not authorized.")
    case .accountRestricted:
      return String(
        localized: "Catbird’s moderators restricted this account, so it can’t use Circles.",
        comment: "Content-free error message in Circle notifications when Catbird's moderators took the account down."
      )
    case .networkError, .clientNotInitialized, .invalidResponse, .missingLikeUri, .spaceWriteRejected, .invalidParameter,
      .keyVersionConflict, .encryptionUnavailable, .ineligibleMember, .ownerMismatch, .keysTemporarilyUnavailable,
      .keyStoreUnavailable, .memberListNeedsConfirmation, .keyChangeUnrecorded:
      return String(localized: "Unable to load Circle activity. Please check your connection and try again.", comment: "Generic content-free error message when Circle notifications fail to load.")
    }
  }

  private func contentFreeErrorMessage(for error: CircleError) -> String {
    Self.contentFreeErrorMessage(for: error)
  }
}

/// Row view for an individual Circle notification.
struct CircleNotificationRow: View {
  let notification: BlueCatbirdCircleDefs.Notification
  let onTap: () -> Void
  let onAvatarTap: () -> Void
  @Environment(\.locale) private var locale
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Button(action: onTap) {
      HStack(alignment: .top, spacing: NotificationRowMetrics.textGap) {
        CatbirdKindMark(systemImage: mark.symbol, hue: mark.hue)
          .frame(width: NotificationRowMetrics.markColumnWidth, height: ControlHeight.minHitTarget)

        VStack(alignment: .leading, spacing: Space.xs) {
          HStack(spacing: Space.xs) {
            Button(action: onAvatarTap) {
              CatbirdAvatar(
                url: notification.actor.finalAvatarURL(),
                displayName: notification.actor.displayName,
                handle: notification.actor.handle.description,
                size: AvatarSize.md,
                did: notification.actor.did.didString(),
                labels: notification.actor.labels
              )
              .frame(minHeight: ControlHeight.minHitTarget)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer(minLength: Space.xs)
            Text(formattedTimestamp(notification.indexedAt.date))
              .appFont(AppTextRole.subheadline)
              .foregroundStyle(theme.text(.secondary))
          }

          HStack(spacing: Space.xs) {
            Text(notification.actor.displayName ?? notification.actor.handle.description)
              .appFont(AppTextRole.body.weight(.semibold))
              .foregroundStyle(theme.text(.primary))
            Text(actionDescription)
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.primary))
          }

          CatbirdBadge(Text(notification.circle.name), systemImage: "person.2.circle")
        }
      }
      .padding(.leading, NotificationRowMetrics.leadingInset)
      .padding(.trailing, Space.screenMargin)
      .padding(.vertical, Space.md)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      if let primaryAction = primarySwipeAction {
        Button {
          onTap()
        } label: {
          Label(primaryAction.title, systemImage: primaryAction.systemImage)
        }
        .tint(theme.accentChrome)
      }

      Button {
        onAvatarTap()
      } label: {
        Label("View Profile", systemImage: "person.crop.circle")
      }
      .tint(theme.hue(.slate).fill)
    }
    .accessibilityLabel(accessibilitySummary)
    .accessibilityAction(
      named: Text("View profile", comment: "VoiceOver action on a Circle notification row to view the actor's profile.")
    ) {
      onAvatarTap()
    }
    .accessibilityIdentifier("circle.notification.\(notification.id)")
  }

  private var primarySwipeAction: (title: LocalizedStringKey, systemImage: String)? {
    switch notification.reason {
    case .value_invite:
      return ("Open Circle", "person.2.circle")
    case .value_reply, .value_like:
      guard notification.subject != nil else { return nil }
      return ("View Post", "arrow.up.right.square")
    case .unknown:
      return nil
    }
  }

  /// The marks of the matching public notifications.
  private var mark: (symbol: String, hue: CatbirdHue) {
    switch notification.reason {
    case .value_reply: (NotificationType.reply.icon, NotificationType.reply.hue)
    case .value_like: (NotificationType.like.icon, NotificationType.like.hue)
    case .value_invite: ("person.fill.badge.plus", NotificationType.follow.hue)
    case .unknown: ("bell.fill", .slate)
    }
  }

  private var actionDescription: LocalizedStringResource {
    switch notification.reason {
    case .value_reply:
      return LocalizedStringResource("replied in", comment: "Verb phrase after actor name for a Circle reply notification (followed by the Circle name pill).")
    case .value_like:
      return LocalizedStringResource("liked your post in", comment: "Verb phrase after actor name for a Circle like notification (followed by the Circle name pill).")
    case .value_invite:
      return LocalizedStringResource("invited you to", comment: "Verb phrase after actor name for a Circle invitation notification (followed by the Circle name pill).")
    case .unknown:
      return LocalizedStringResource("posted activity in", comment: "Fallback verb phrase after actor name for an unknown Circle notification reason (followed by the Circle name pill).")
    }
  }

  private var accessibilitySummary: Text {
    let actorName = notification.actor.displayName ?? notification.actor.handle.description
    switch notification.reason {
    case .value_reply:
      return Text(
        "\(actorName) replied in \(notification.circle.name)",
        comment: "Accessibility label for a Circle reply notification — %1$@ is the actor's name, %2$@ is the Circle name."
      )
    case .value_like:
      return Text(
        "\(actorName) liked your post in \(notification.circle.name)",
        comment: "Accessibility label for a Circle like notification — %1$@ is the actor's name, %2$@ is the Circle name."
      )
    case .value_invite:
      return Text(
        "\(actorName) invited you to \(notification.circle.name)",
        comment: "Accessibility label for a Circle invitation notification — %1$@ is the actor's name, %2$@ is the Circle name."
      )
    case .unknown:
      return Text(
        "\(actorName) posted activity in \(notification.circle.name)",
        comment: "Fallback accessibility label for an unknown Circle notification reason — %1$@ is the actor's name, %2$@ is the Circle name."
      )
    }
  }

  private func formattedTimestamp(_ date: Date) -> String {
    let formatter = RelativeDateTimeFormatter()
    formatter.locale = locale
    formatter.unitsStyle = .abbreviated
    return formatter.localizedString(for: date, relativeTo: Date())
  }
}
