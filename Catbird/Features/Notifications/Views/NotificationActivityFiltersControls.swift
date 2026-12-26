import Foundation
import SwiftUI

/// Pure presentation helpers for Activity Filters indicators and empty-state copy.
enum NotificationActivityFilterSummary {
  static func hasActiveFilters(_ preferences: NotificationPreferences) -> Bool {
    preferences.filterAutomatedAccounts != .off || preferences.filterSuspectedSpam
  }

  @MainActor
  static func canEdit(manager: NotificationManager, accountDID: String) -> Bool {
    manager.notificationAccountDID == accountDID && manager.canEditNotificationPreferences
  }

  static func emptyStateMessage(
    for filter: NotificationsViewModel.NotificationFilter,
    preferences: NotificationPreferences
  ) -> LocalizedStringResource {
    let hidesAutomated = preferences.filterAutomatedAccounts != .off
    let hidesSpam = preferences.filterSuspectedSpam

    if hidesAutomated && hidesSpam {
      return "Activity Filters are hiding automated accounts and suspected spam."
    }
    if hidesAutomated {
      let modeTitle = preferences.filterAutomatedAccounts.localizedTitle
      return "Activity Filters are hiding automated accounts (\(modeTitle))."
    }
    if hidesSpam {
      return "Activity Filters are hiding suspected spam."
    }

    switch filter {
    case .all:
      return "Likes, replies, follows, and mentions will show up here."
    case .mentions:
      return "Replies, mentions, and quotes will show up here."
    case .followers:
      return "People who follow you will show up here."
    case .following:
      return "Notifications from people you follow will show up here."
    case .activity:
      return "Turn on post alerts from a profile to see new posts here."
    }
  }
}

/// Leading toolbar gear icon with an accent indicator dot when any Activity Filter is active.
struct NotificationOptionsToolbarIcon: View {
  let hasActiveFilters: Bool
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Image(systemName: "gearshape")
      .imageScale(.medium)
      .overlay(alignment: .topTrailing) {
        if hasActiveFilters {
          Circle()
            .fill(theme.accentChrome)
            .overlay {
              Circle().strokeBorder(theme.surface(.primary), lineWidth: Space.hairline)
            }
            .frame(width: Space.sm, height: Space.sm)
            .offset(x: Space.hairline, y: -Space.hairline)
            .accessibilityHidden(true)
        }
      }
      .macOSHitTarget()
  }
}

/// Leading Notifications toolbar menu combining quick Activity Filter controls with navigation actions.
struct NotificationOptionsMenu: View {
  let appState: AppState
  let showsAskCatbird: Bool
  let onOpenSettings: () -> Void
  let onOpenActivityAlerts: () -> Void
  let onAskCatbird: () -> Void
  let onSaveError: (String) -> Void

  private var manager: NotificationManager { appState.notificationManager }

  private var hasActiveFilters: Bool {
    NotificationActivityFilterSummary.hasActiveFilters(manager.preferences)
  }

  private var canEditActivityFilters: Bool {
    NotificationActivityFilterSummary.canEdit(manager: manager, accountDID: appState.userDID)
  }

  var body: some View {
    Menu {
      Section("Activity Filters") {
        Picker(
          "Filter Automated Accounts",
          selection: Binding(
            get: { manager.preferences.filterAutomatedAccounts },
            set: { value in
              saveActivityFilter { $0.filterAutomatedAccounts = value }
            }
          )
        ) {
          ForEach(AutomatedAccountFilter.allCases, id: \.self) { mode in
            Text(mode.localizedTitle).tag(mode)
          }
        }
        .disabled(!canEditActivityFilters)

        Toggle(
          "Filter Suspected Spam",
          isOn: Binding(
            get: { manager.preferences.filterSuspectedSpam },
            set: { value in
              saveActivityFilter { $0.filterSuspectedSpam = value }
            }
          )
        )
        .disabled(!canEditActivityFilters)
      }

      Divider()

      Button("Notification Settings", systemImage: "gearshape", action: onOpenSettings)
      Button("Activity Alerts", systemImage: "bell.badge", action: onOpenActivityAlerts)

      if showsAskCatbird {
        Divider()
        Button("Ask Catbird", systemImage: "sparkles", action: onAskCatbird)
      }
    } label: {
      NotificationOptionsToolbarIcon(hasActiveFilters: hasActiveFilters)
    }
    .platformToolbarMenu()
    .accessibilityLabel("Notification Options")
    .accessibilityValue(
      hasActiveFilters
        ? String(
          localized: "Activity filters active",
          comment: "Accessibility value on the Notifications options button when Activity Filters are enabled."
        )
        : ""
    )
    .nuxNudge(id: .activitySubscriptions)
  }

  private func saveActivityFilter(_ update: @escaping (inout NotificationPreferences) -> Void) {
    let origin = manager
    let did = appState.userDID
    guard NotificationActivityFilterSummary.canEdit(manager: origin, accountDID: did) else { return }

    Task { @MainActor in
      do {
        _ = try await origin.updatePreferences(update, expectedAccountDID: did)
      } catch is CancellationError {
        return
      } catch {
        guard appState.userDID == did else { return }
        let message =
          UserFacingError.message(
            for: error,
            action: String(
              localized: "save your notification filters",
              comment: "Action phrase when saving Activity Filters from the Notifications toolbar fails."
            )
          )
          ?? String(
            localized: "Couldn’t save your notification filters. Try again.",
            comment: "Fallback error when saving Activity Filters from the Notifications toolbar fails."
          )
        onSaveError(message)
      }
    }
  }
}

/// Empty state for the Notifications tab, surfacing active Activity Filters and recovery actions.
struct NotificationsEmptyStateView: View {
  let selectedFilter: NotificationsViewModel.NotificationFilter
  let preferences: NotificationPreferences
  let hasMoreNotifications: Bool
  let isLoadingMore: Bool
  let onLoadMore: () -> Void
  let onOpenSettings: () -> Void
  let onRefresh: () -> Void

  private var hasActiveFilters: Bool {
    NotificationActivityFilterSummary.hasActiveFilters(preferences)
  }

  var body: some View {
    CatbirdEmptyState(
      selectedFilter == .mentions ? "Nothing Mentioned Yet" : "All Quiet Here",
      message: NotificationActivityFilterSummary.emptyStateMessage(
        for: selectedFilter,
        preferences: preferences
      ),
      mood: .neutral
    ) {
      VStack(spacing: Space.sm) {
        if hasMoreNotifications {
          Button(action: onLoadMore) {
            if isLoadingMore {
              ProgressView()
            } else {
              Text("Load More")
            }
          }
          .buttonStyle(.catbird(.tonal, size: .md))
          .disabled(isLoadingMore)
          .accessibilityIdentifier("notifications.loadMoreFiltered")
        }

        if hasActiveFilters {
          Button("Notification Settings", action: onOpenSettings)
            .buttonStyle(.catbird(.tonal, size: .md))
            .accessibilityIdentifier("notifications.emptyOpenSettings")
        }

        Button("Refresh", action: onRefresh)
          .buttonStyle(.catbird(.primary, size: .md))
      }
    }
  }
}
