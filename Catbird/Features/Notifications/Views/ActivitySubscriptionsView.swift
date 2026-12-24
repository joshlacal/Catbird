import NukeUI
import SwiftUI
import Petrel

struct ActivitySubscriptionsView: View {
  @Environment(AppState.self) private var appState: AppState
  @Environment(SceneNavigationContext.self) private var sceneContext: SceneNavigationContext?
  /// Present only inside the Settings sheet, whose stack can't push app destinations like profiles.
  @Environment(\.settingsDraftGuard) private var settingsDraftGuard

  private var service: ActivitySubscriptionService { appState.activitySubscriptionService }

  var body: some View {
    List {
      introductionSection

      if let error = service.lastError {
        Section("Status") {
          if let message = UserFacingError.message(
            for: error,
            action: String(
              localized: "load your subscriptions",
              comment: "Action phrase interpolated into an error message when loading activity subscriptions fails"
            )
          ) {
            Text(message)
              .foregroundStyle(.red)
              .appBody()
          } else {
            Text("Couldn’t load your subscriptions. Pull to refresh to try again.")
              .foregroundStyle(.red)
              .appBody()
          }
        }
      }

      if service.isLoading && service.subscriptions.isEmpty {
        Section("Subscriptions") {
          HStack {
            ProgressView()
            Text("Loading subscriptions…")
              .appBody()
          }
        }
      } else if service.subscriptions.isEmpty {
        Section("Subscriptions") {
          Text("You aren’t subscribed to anyone yet. Visit a profile and tap the bell to get alerts when they post.")
            .appBody()
            .foregroundStyle(.secondary)
        }
      } else {
        Section("Subscriptions") {
          ForEach(service.subscriptions) { entry in
            ActivitySubscriptionRow(
              entry: entry,
              showsDisclosureChevron: settingsDraftGuard == nil,
              onOpenProfile: sceneContext.map { ctx in
                { ctx.navigationManager.navigate(to: .profile(entry.profile.did)) }
              }
            )
            .themedListRowBackground(appState.themeManager, appSettings: appState.appSettings)
          }
        }
      }

      Section("Alert Privacy") {
        if settingsDraftGuard != nil {
          SettingsLink(
            screen: .activityPrivacy,
            summary: String(
              localized: "Choose who can get alerts when you post",
              comment: "Summary for Activity Alert privacy cross-link"
            ),
            systemImage: "person.badge.shield.checkmark",
            family: .privacy
          )
        } else {
          NavigationLink {
            ActivityPrivacySettingsView()
          } label: {
            SettingsNavigationRow(
              localizedTitle: SettingsScreenID.activityPrivacy.title,
              summary: String(
                localized: "Choose who can get alerts when you post",
                comment: "Summary for Activity Alert privacy cross-link"
              ),
              systemImage: "person.badge.shield.checkmark",
              family: .privacy
            )
          }
        }
      }
    }
    #if os(iOS)
    .listStyle(.insetGrouped)
    #else
    .listStyle(.automatic)
    #endif
    .themedPrimaryBackground(appState.themeManager, appSettings: appState.appSettings)
    .navigationTitle("Activity Alerts")
    #if os(iOS)
    .toolbarTitleDisplayMode(.inline)
    #endif
    .task {
      if service.subscriptions.isEmpty && !service.isLoading {
        await service.refreshSubscriptions()
      }
    }
    .refreshable {
      await service.refreshSubscriptions()
    }
  }

  private var introductionSection: some View {
    Section("How It Works") {
      Text("Get an alert when people you subscribe to post. Change or turn off alerts here, and use the bell on any profile to add more people.")
        .appBody()
        .foregroundStyle(.secondary)
    }
  }
}

private struct ActivitySubscriptionRow: View {
  @Environment(AppState.self) private var appState: AppState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.displayScale) private var displayScale
  let entry: ActivitySubscriptionService.SubscriptionEntry
  let showsDisclosureChevron: Bool
  let onOpenProfile: (() -> Void)?
  @State private var actionError: String?

  private var service: ActivitySubscriptionService { appState.activitySubscriptionService }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.md) {
        if let onOpenProfile {
          Button(action: onOpenProfile) {
            HStack(spacing: Space.sm) {
              profileSummaryContent
              if showsDisclosureChevron {
                Image(systemName: "chevron.forward")
                  .appFont(AppTextRole.caption.weight(.semibold))
                  .foregroundStyle(theme.text(.tertiary))
                  .accessibilityHidden(true)
              }
            }
          }
          .buttonStyle(.plain)
          .accessibilityHint(
            Text("Opens profile", comment: "Accessibility hint for opening a subscribed account's profile from Settings")
          )
        } else {
          profileSummaryContent
        }

        if service.isUpdating(did: entry.id) {
          ProgressView()
        } else {
          subscriptionMenu
        }
      }

      if let actionError {
        Text(actionError)
          .appCaption()
          .foregroundStyle(.red)
      }
    }
    .padding(.vertical, 4)
  }

  private var profileSummaryContent: some View {
    HStack(spacing: Space.md) {
      avatarView

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(entry.profile.displayNameOrHandle)
          .fontWeight(.semibold)
          .appBody()
          .foregroundStyle(.primary)
          .lineLimit(1)

        Text(verbatim: "@\(entry.profile.handle)")
          .appSubheadline()
          .foregroundStyle(.secondary)
      }

      Spacer(minLength: 0)
    }
    .frame(minHeight: ControlHeight.minHitTarget)
    .contentShape(Rectangle())
  }

  private var avatarView: some View {
    let url = entry.profile.avatar.flatMap { URL(string: $0.uriString()) }
    let request = ImageRequestFactory.avatar(url, pointSize: 44, scale: displayScale)

    return LazyImage(request: request) { state in
      if let image = state.image {
        image.resizable().aspectRatio(contentMode: .fill)
      } else if state.error != nil {
        Color.systemGray5
      } else {
        Circle().fill(Color.secondary.opacity(0.2))
      }
    }
    .frame(width: 44, height: 44)
    .clipShape(Circle())
    .accessibilityHidden(true)
  }

  private var subscriptionMenu: some View {
    Menu {
      Button {
        updateSubscription(posts: true, replies: false)
      } label: {
        Label("Posts Only", systemImage: currentState == .postsOnly ? "checkmark" : "bell")
      }

      Button {
        updateSubscription(posts: false, replies: true)
      } label: {
        Label("Replies Only", systemImage: currentState == .repliesOnly ? "checkmark" : "arrowshape.turn.up.left")
      }

      Button {
        updateSubscription(posts: true, replies: true)
      } label: {
        Label("Posts & Replies", systemImage: currentState == .postsAndReplies ? "checkmark" : "bubble.left.and.bubble.right")
      }

      if currentState != .none {
        Button(role: .destructive) {
          updateSubscription(posts: false, replies: false)
        } label: {
          Label("Turn Off", systemImage: "bell.slash")
        }
      }
    } label: {
      HStack(spacing: Space.xs) {
        Text(currentState.title)
          .appFont(AppTextRole.footnote)
          .fontWeight(.semibold)
          .foregroundStyle(theme.text(.primary))
        Image(systemName: "chevron.up.chevron.down")
          .appFont(AppTextRole.caption2)
          .foregroundStyle(theme.text(.secondary))
      }
      .padding(.horizontal, Space.md)
      .frame(minHeight: ControlHeight.sm)
      .background(
        Radius.capsule
          .fill(theme.isDark ? theme.surface(.elevated) : theme.surface(.card))
      )
      .overlay {
        if theme.isTrueBlack || theme.isHighContrast {
          Radius.capsule
            .strokeBorder(theme.border(theme.isHighContrast ? .prominent : .subtle), lineWidth: 1)
        }
      }
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .accessibilityLabel(
      Text(
        "Alerts for \(entry.profile.displayNameOrHandle)",
        comment: "Accessibility label for activity alert settings menu. %@ is the user's display name or handle."
      )
    )
    .accessibilityValue(Text(currentState.title))
  }

  private var currentState: SubscriptionState {
    guard let subscription = entry.subscription else { return .none }
    switch (subscription.post, subscription.reply) {
    case (true, true): return .postsAndReplies
    case (true, false): return .postsOnly
    case (false, true): return .repliesOnly
    default: return .none
    }
  }

  private func updateSubscription(posts: Bool, replies: Bool) {
    actionError = nil

    Task {
      do {
        try await service.setSubscription(for: entry.id, posts: posts, replies: replies)
      } catch {
        actionError = UserFacingError.message(
          for: error,
          action: String(
            localized: "update this subscription",
            comment: "Action phrase interpolated into an error message when updating an activity subscription fails"
          )
        )
      }
    }
  }

  private enum SubscriptionState: Equatable {
    case none
    case postsOnly
    case postsAndReplies
    case repliesOnly

    var title: LocalizedStringResource {
      switch self {
      case .none:
        return LocalizedStringResource("Off", comment: "Activity subscription state when alerts are disabled")
      case .postsOnly:
        return LocalizedStringResource("Posts", comment: "Activity subscription state for new posts only")
      case .postsAndReplies:
        return LocalizedStringResource("Posts & Replies", comment: "Activity subscription state for both posts and replies")
      case .repliesOnly:
        return LocalizedStringResource("Replies", comment: "Activity subscription state for replies only")
      }
    }
  }
}

#if DEBUG
#Preview("ActivitySubscriptionsView") {
  NavigationStack {
    ActivitySubscriptionsView()
  }
  .previewWithAuthenticatedState()
}
#endif
