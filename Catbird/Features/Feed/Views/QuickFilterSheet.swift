//
//  QuickFilterSheet.swift
//  Catbird
//
//  Lightweight filter sheet for quick feed filtering
//

import SwiftUI

/// Quick filter sheet for lightweight feed filtering, unified with synced Bluesky feed preferences.
struct QuickFilterSheet: View {
  @Environment(AppState.self) private var appState
  @Environment(SceneNavigationContext.self) private var sceneContext
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.dismiss) private var dismiss

  @State private var syncedFeedViewPref: FeedViewPreference?
  @State private var savingSyncedFilterID: String?
  @State private var openFeedFilteringOnDismiss = false

  static let quickFilterNames: [String] = [
    "Only Text Posts",
    "Only Media Posts",
    "Hide Reposts",
    "Hide Replies",
    "Hide Quote Posts",
    "Hide Link Posts"
  ]

  @MainActor
  static func hasActiveQuickFilters(in settings: FeedFilterSettings) -> Bool {
    quickFilterNames.contains { settings.isFilterEnabled(name: $0) }
  }

  @MainActor
  static func clearQuickFilters(in settings: FeedFilterSettings) {
    for filterName in quickFilterNames where settings.isFilterEnabled(name: filterName) {
      settings.setFilter(id: filterName, enabled: false)
    }
    NotificationCenter.default.post(name: NSNotification.Name("FeedFiltersChanged"), object: nil)
  }

  @MainActor
  static func syncedFeedViewPreference(for appState: AppState) -> FeedViewPreference? {
    (try? appState.preferencesManager.getLocalPreferences())?.feedViewPref
  }

  @MainActor
  static func hasAnyActiveFeedFilters(
    appState: AppState,
    syncedFeedViewPref: FeedViewPreference? = nil
  ) -> Bool {
    if hasActiveQuickFilters(in: appState.feedFilterSettings) {
      return true
    }
    if appState.appSettings.hideNonPreferredLanguages
      || appState.feedFilterSettings.isFilterEnabled(name: "Filter by Language")
      || appState.feedFilterSettings.hideReplyGatedPosts
      || !appState.feedFilterSettings.mutedRepostAuthorDIDs.isEmpty {
      return true
    }
    let synced = syncedFeedViewPref ?? syncedFeedViewPreference(for: appState)
    if let synced, (synced.hideReplies ?? false) || (synced.hideReposts ?? false) || (synced.hideQuotePosts ?? false) {
      return true
    }
    return false
  }

  /// Counts active local quick filters, synced Bluesky `feedViewPref` filters,
  /// reading-language filtering, and reply-gated post filtering.
  @MainActor
  static func activeFilterCount(in appState: AppState) -> Int {
    let local = appState.feedFilterSettings
    let synced = syncedFeedViewPreference(for: appState)

    var count = 0
    if local.isFilterEnabled(name: "Hide Reposts") || synced?.hideReposts == true {
      count += 1
    }
    if local.isFilterEnabled(name: "Hide Replies") || synced?.hideReplies == true {
      count += 1
    }
    if local.isFilterEnabled(name: "Hide Quote Posts") || synced?.hideQuotePosts == true {
      count += 1
    }
    if local.isFilterEnabled(name: "Hide Link Posts") {
      count += 1
    }
    if local.isFilterEnabled(name: "Only Text Posts") {
      count += 1
    }
    if local.isFilterEnabled(name: "Only Media Posts") {
      count += 1
    }
    if local.isFilterEnabled(name: "Filter by Language") || appState.appSettings.hideNonPreferredLanguages {
      count += 1
    }
    if let threshold = synced?.hideRepliesByLikeCount, threshold > 0 {
      count += 1
    }
    if local.hideReplyGatedPosts {
      count += 1
    }
    return count
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(spacing: Space.xl) {
          // Quick toggle filters (reconciled with synced Bluesky preferences)
          VStack(spacing: Space.md) {
            filterChip(name: "Hide Reposts", icon: "arrow.2.squarepath")
            filterChip(name: "Hide Replies", icon: "bubble.left")
            filterChip(name: "Hide Quote Posts", icon: "quote.bubble")
            filterChip(name: "Hide Link Posts", icon: "link")
          }

          CatbirdHairline()

          // Exclusive filters
          VStack(spacing: Space.md) {
            Text("Show Only", comment: "Section header for mutually exclusive feed post type filters")
              .appFont(AppTextRole.caption.weight(.semibold))
              .foregroundStyle(catbirdTheme.text(.secondary))
              .frame(maxWidth: .infinity, alignment: .leading)

            exclusiveFilterChip(name: "Only Text Posts", icon: "text.alignleft")
            exclusiveFilterChip(name: "Only Media Posts", icon: "photo")
          }

          if hasAdditionalSettingsFilters {
            CatbirdNotice(
              tone: .info,
              message: Text(
                "Additional filters (such as reading languages or hidden reposts) are active in Feed Filtering settings.",
                comment: "Notice inside Quick Filters explaining that other Settings-level feed filters are active"
              )
            )
          }

          CatbirdHairline()

          Button {
            openFeedFilteringOnDismiss = true
            dismiss()
          } label: {
            HStack(spacing: Space.sm) {
              Image(systemName: "slider.horizontal.3")
              Text("More Feed Filters…", comment: "Button in Quick Filters sheet to open full Feed Filtering settings")
              Spacer()
              Image(systemName: "chevron.forward")
                .appFont(AppTextRole.caption.weight(.semibold))
            }
            .frame(maxWidth: .infinity)
          }
          .buttonStyle(.catbird(.tonal, size: .lg, fullWidth: true))
          .accessibilityIdentifier("quickFilters.moreSettings")
        }
        .padding(Space.lg)
      }
      .navigationTitle("Quick Filters")
      .modifier(NavigationTitleDisplayModeModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Clear") {
            clearAllQuickFilters()
          }
          .disabled(!hasAnyQuickFilterEnabled)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") {
            dismiss()
          }
          .appFont(AppTextRole.body.weight(.semibold))
        }
      }
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
    .task(id: appState.userDID) {
      syncedFeedViewPref = Self.syncedFeedViewPreference(for: appState)
      if let prefs = try? await appState.preferencesManager.getPreferences() {
        syncedFeedViewPref = prefs.feedViewPref
      }
    }
    .onDisappear {
      guard openFeedFilteringOnDismiss else { return }
      openFeedFilteringOnDismiss = false
      Task { @MainActor in
        sceneContext.presentSettings(.followingFeed)
      }
    }
  }

  private func syncedState(for filterName: String) -> Bool {
    guard let pref = syncedFeedViewPref else { return false }
    switch filterName {
    case "Hide Reposts": return pref.hideReposts ?? false
    case "Hide Replies": return pref.hideReplies ?? false
    case "Hide Quote Posts": return pref.hideQuotePosts ?? false
    default: return false
    }
  }

  private var hasAdditionalSettingsFilters: Bool {
    appState.appSettings.hideNonPreferredLanguages
      || appState.feedFilterSettings.isFilterEnabled(name: "Filter by Language")
      || appState.feedFilterSettings.hideReplyGatedPosts
      || !appState.feedFilterSettings.mutedRepostAuthorDIDs.isEmpty
  }

  @ViewBuilder
  private func filterChip(name: String, icon: String) -> some View {
    let isLocalEnabled = appState.feedFilterSettings.isFilterEnabled(name: name)
    let isSyncedEnabled = syncedState(for: name)
    let sources = FeedFilterSources(local: isLocalEnabled, synced: isSyncedEnabled)
    let isEnabled = sources.isHidden
    let isSaving = savingSyncedFilterID == name

    Button {
      handleToggle(filterName: name, sources: sources)
    } label: {
      HStack(spacing: Space.md) {
        Image(systemName: icon)
          .frame(width: Space.xl)
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text(FeedFilter.localizedName(for: name))
          if isSyncedEnabled {
            Text("Synced in Bluesky Settings", comment: "Subtitle on a quick filter chip when enabled in synced Bluesky preferences")
              .appFont(AppTextRole.caption)
          }
        }
        Spacer()
        if isSaving {
          ProgressView()
            .controlSize(.small)
        } else if isEnabled {
          Image(systemName: "checkmark.circle.fill")
        }
      }
      .frame(maxWidth: .infinity)
    }
    .buttonStyle(.catbird(isEnabled ? .primary : .muted, size: .lg, fullWidth: true))
    .disabled(savingSyncedFilterID != nil)
  }

  private func handleToggle(filterName: String, sources: FeedFilterSources) {
    if sources.synced {
      // Turning off a filter that is active in synced Bluesky settings updates both server & local state
      // so Quick Filters and Settings never disagree.
      savingSyncedFilterID = filterName
      let expectedDID = appState.userDID
      Task { @MainActor in
        defer { savingSyncedFilterID = nil }
        do {
          switch filterName {
          case "Hide Reposts":
            try await appState.preferencesManager.setFeedViewPreferences(hideReposts: false, expectedAccountDID: expectedDID)
          case "Hide Replies":
            try await appState.preferencesManager.setFeedViewPreferences(hideReplies: false, expectedAccountDID: expectedDID)
          case "Hide Quote Posts":
            try await appState.preferencesManager.setFeedViewPreferences(hideQuotePosts: false, expectedAccountDID: expectedDID)
          default:
            break
          }
          if sources.local {
            appState.feedFilterSettings.setFilter(id: filterName, enabled: false)
          }
          if let prefs = try? await appState.preferencesManager.getPreferences() {
            syncedFeedViewPref = prefs.feedViewPref
          } else {
            syncedFeedViewPref = Self.syncedFeedViewPreference(for: appState)
          }
          NotificationCenter.default.post(name: NSNotification.Name("FeedFiltersChanged"), object: nil)
        } catch {
          if let message = UserFacingError.message(for: error, action: "update this filter") {
            appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
          }
        }
      }
      return
    }

    appState.feedFilterSettings.toggleFilter(id: filterName)
    NotificationCenter.default.post(name: NSNotification.Name("FeedFiltersChanged"), object: nil)
  }

  @ViewBuilder
  private func exclusiveFilterChip(name: String, icon: String) -> some View {
    let isEnabled = appState.feedFilterSettings.isFilterEnabled(name: name)

    Button {
      if isEnabled {
        appState.feedFilterSettings.toggleFilter(id: name)
      } else {
        // Disable the other exclusive filter first
        let exclusiveFilters = ["Only Text Posts", "Only Media Posts"]
        for filterName in exclusiveFilters where filterName != name {
          if appState.feedFilterSettings.isFilterEnabled(name: filterName) {
            appState.feedFilterSettings.toggleFilter(id: filterName)
          }
        }
        // Now enable this one
        appState.feedFilterSettings.toggleFilter(id: name)
      }
      // Notify feed to reapply filters
      NotificationCenter.default.post(name: NSNotification.Name("FeedFiltersChanged"), object: nil)
    } label: {
      HStack(spacing: Space.md) {
        Image(systemName: icon)
          .frame(width: Space.xl)
        Text(FeedFilter.localizedName(for: name))
        Spacer()
        if isEnabled {
          Image(systemName: "checkmark.circle.fill")
        }
      }
      .frame(maxWidth: .infinity)
    }
    .buttonStyle(.catbird(isEnabled ? .primary : .muted, size: .lg, fullWidth: true))
  }

  private var hasAnyQuickFilterEnabled: Bool {
    Self.hasActiveQuickFilters(in: appState.feedFilterSettings)
  }

  private func clearAllQuickFilters() {
    Self.clearQuickFilters(in: appState.feedFilterSettings)
  }
}

/// Dedicated recovery view when a feed fetched posts from the server, but active filters hid every one.
struct FilteredEmptyFeedStateView: View {
  @Environment(\.catbirdTheme) private var catbirdTheme

  let onEditFilters: () -> Void
  let onClearQuickFilters: () -> Void

  var body: some View {
    VStack(spacing: Space.xl) {
      Image(systemName: "line.3.horizontal.decrease.circle")
        .appFont(size: AvatarSize.xl, weight: .medium, relativeTo: .largeTitle)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .accessibilityHidden(true)

      VStack(spacing: Space.sm) {
        Text(
          "All posts hidden by active filters",
          comment: "Empty state title when active feed filters hide every fetched post"
        )
        .appFont(AppTextRole.title2)
        .foregroundStyle(catbirdTheme.text(.primary))
        .multilineTextAlignment(.center)
        .accessibilityAddTraits(.isHeader)

        Text(
          "Posts were loaded for this feed, but your active feed filters or reading language settings hid all of them.",
          comment: "Empty state description when active feed filters hide every fetched post"
        )
        .appFont(AppTextRole.body)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .multilineTextAlignment(.center)
        .lineLimit(nil)
      }

      VStack(spacing: Space.sm) {
        Button {
          onEditFilters()
        } label: {
          Text("Edit Filters", comment: "Primary button to open feed filter settings from a filtered-empty feed")
        }
        .buttonStyle(.catbird(.primary, size: .lg))
        .accessibilityIdentifier("feed.filteredEmpty.editFilters")

        Button {
          onClearQuickFilters()
        } label: {
          Text("Clear Quick Filters", comment: "Secondary button to clear local quick filters from a filtered-empty feed")
        }
        .buttonStyle(.catbird(.tonal, size: .md))
        .accessibilityIdentifier("feed.filteredEmpty.clearQuickFilters")
      }
    }
    .padding(Space.x3l)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.clear)
    .accessibilityElement(children: .contain)
  }
}

#if DEBUG
#Preview {
  AsyncPreviewContent { appState in
    QuickFilterSheet()
        .environment(AppStateManager.shared)
  }
}
#endif

