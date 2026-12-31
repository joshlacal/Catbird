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
    if let synced,
       (synced.hideReplies ?? false)
       || (synced.hideReposts ?? false)
       || (synced.hideQuotePosts ?? false)
       || ((synced.hideRepliesByLikeCount ?? 0) > 0) {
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
        VStack(alignment: .leading, spacing: Space.xl) {
          showSection
          hideSection
          CatbirdHairline()
          moreFiltersRow
        }
        .padding(Space.lg)
      }
      .navigationTitle(Text("Filters", comment: "Title of the Quick Filters sheet"))
      .modifier(NavigationTitleDisplayModeModifier())
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button {
            clearAllQuickFilters()
          } label: {
            Text("Reset", comment: "Turn off every quick filter").macOSHitTarget()
          }
          .disabled(!hasAnyQuickFilterEnabled)
          .accessibilityIdentifier("quickFilters.reset")
        }
        ToolbarItem(placement: .confirmationAction) {
          Button {
            dismiss()
          } label: {
            Text("Done", comment: "Quick Filters toolbar button that closes the sheet")
              .appFont(AppTextRole.body.weight(.semibold)).macOSHitTarget()
          }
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

  // MARK: - Show

  /// Which post types the feed shows. Text and Media are mutually exclusive local filters.
  private enum ShowMode: Hashable, CaseIterable {
    case all, text, media

    var title: String {
      switch self {
      case .all:
        return String(localized: "All", comment: "Quick Filters option that shows every post type")
      case .text:
        return String(localized: "Text", comment: "Quick Filters option that shows only text posts")
      case .media:
        return String(localized: "Media", comment: "Quick Filters option that shows only posts with media")
      }
    }
  }

  private var showMode: Binding<ShowMode> {
    Binding(
      get: {
        let settings = appState.feedFilterSettings
        if settings.isFilterEnabled(name: "Only Text Posts") { return .text }
        if settings.isFilterEnabled(name: "Only Media Posts") { return .media }
        return .all
      },
      set: { newValue in
        applyShowMode(newValue)
      }
    )
  }

  private var showSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      sectionLabel(Text("Show", comment: "Quick Filters section label for which post types the feed shows"))
      showPicker
    }
  }

  @ViewBuilder
  private var showPicker: some View {
    #if os(iOS)
    if #available(iOS 26.0, *) {
      CatbirdSegmentedControl(
        segments: ShowMode.allCases.map { CatbirdSegmentedControl.Segment(value: $0, title: $0.title) },
        selection: showMode,
        accessibilityIdentifier: "quickFilters.show",
        accessibilityLabel: Self.showPickerAccessibilityLabel
      )
    } else {
      legacyShowPicker
    }
    #else
    legacyShowPicker
    #endif
  }

  private var legacyShowPicker: some View {
    Picker(selection: showMode) {
      ForEach(ShowMode.allCases, id: \.self) { mode in
        Text(verbatim: mode.title).tag(mode)
      }
    } label: {
      Text(verbatim: Self.showPickerAccessibilityLabel)
    }
    .labelsHidden()
    .accessibilityLabel(Text(verbatim: Self.showPickerAccessibilityLabel))
    .pickerStyle(.segmented)
    .accessibilityIdentifier("quickFilters.show")
  }

  private static var showPickerAccessibilityLabel: String {
    String(localized: "Post types to show", comment: "Accessibility label for the Quick Filters All, Text and Media control")
  }

  private func applyShowMode(_ mode: ShowMode) {
    let settings = appState.feedFilterSettings
    let wantsText = mode == .text
    let wantsMedia = mode == .media
    guard settings.isFilterEnabled(name: "Only Text Posts") != wantsText
      || settings.isFilterEnabled(name: "Only Media Posts") != wantsMedia
    else { return }
    settings.setFilter(id: "Only Text Posts", enabled: wantsText)
    settings.setFilter(id: "Only Media Posts", enabled: wantsMedia)
    NotificationCenter.default.post(name: NSNotification.Name("FeedFiltersChanged"), object: nil)
  }

  // MARK: - Hide

  private struct HideFilter: Identifiable {
    let name: String
    let shortTitle: String

    var id: String { name }
  }

  private static let hideFilters: [HideFilter] = [
    HideFilter(
      name: "Hide Reposts",
      shortTitle: String(localized: "Reposts", comment: "Quick Filters chip that hides reposts")
    ),
    HideFilter(
      name: "Hide Replies",
      shortTitle: String(localized: "Replies", comment: "Quick Filters chip that hides replies")
    ),
    HideFilter(
      name: "Hide Quote Posts",
      shortTitle: String(localized: "Quotes", comment: "Quick Filters chip that hides quote posts")
    ),
    HideFilter(
      name: "Hide Link Posts",
      shortTitle: String(localized: "Links", comment: "Quick Filters chip that hides posts with links")
    )
  ]

  private var hideSection: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(spacing: Space.sm) {
        sectionLabel(Text("Hide", comment: "Quick Filters section label for post kinds the feed hides"))
        Spacer(minLength: 0)
        if savingSyncedFilterID != nil {
          ProgressView()
            .controlSize(.small)
        }
      }

      LabelChipFlowLayout(horizontalSpacing: Space.sm, verticalSpacing: Space.sm) {
        ForEach(Self.hideFilters) { filter in
          hideChip(filter)
        }
      }
      .disabled(savingSyncedFilterID != nil)

      if !syncedHideTitles.isEmpty {
        Label {
          Text(
            "Hidden in your Bluesky settings too: \(ListFormatter.localizedString(byJoining: syncedHideTitles)). Turning one off here turns it off there.",
            comment: "Quick Filters caption naming hide filters that are also on in synced Bluesky settings"
          )
        } icon: {
          Image(systemName: "arrow.triangle.2.circlepath")
            .accessibilityHidden(true)
        }
        .appFont(AppTextRole.caption)
        .foregroundStyle(catbirdTheme.text(.secondary))
        .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private func hideChip(_ filter: HideFilter) -> some View {
    let isSyncedEnabled = syncedState(for: filter.name)
    let sources = FeedFilterSources(
      local: appState.feedFilterSettings.isFilterEnabled(name: filter.name),
      synced: isSyncedEnabled
    )
    let isEnabled = sources.isHidden

    return CatbirdChip(
      title: Text(verbatim: filter.shortTitle),
      systemImage: isSyncedEnabled ? "arrow.triangle.2.circlepath" : (isEnabled ? "checkmark" : nil),
      isSelected: isEnabled
    ) {
      handleToggle(filterName: filter.name, sources: sources)
    }
    .accessibilityLabel(Text(FeedFilter.localizedName(for: filter.name)))
    .accessibilityHint(
      isSyncedEnabled
        ? Text("Also on in your Bluesky settings", comment: "Accessibility hint on a Quick Filters chip that is on in synced Bluesky settings")
        : Text("")
    )
    .accessibilityIdentifier("quickFilters.\(filter.name)")
  }

  private var syncedHideTitles: [String] {
    Self.hideFilters
      .filter { syncedState(for: $0.name) }
      .map(\.shortTitle)
  }

  // MARK: - More Filters

  private var moreFiltersRow: some View {
    Button {
      openFeedFilteringOnDismiss = true
      dismiss()
    } label: {
      HStack(spacing: Space.md) {
        Image(systemName: "slider.horizontal.3")
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: Space.hairline) {
          Text("More filters", comment: "Quick Filters row that opens full Feed Filtering settings")
          Text(
            "Languages, muted reposters, reply limits",
            comment: "Subtitle naming what the More filters row in Quick Filters covers"
          )
          .appFont(AppTextRole.caption)
          .foregroundStyle(catbirdTheme.text(.secondary))
        }
        .multilineTextAlignment(.leading)
        Spacer(minLength: Space.sm)
        if additionalFilterCount > 0 {
          Text(
            "\(additionalFilterCount) on",
            comment: "Count of other feed filters that are on, shown in the Quick Filters More filters row"
          )
          .appFont(AppTextRole.footnote)
          .foregroundStyle(catbirdTheme.text(.secondary))
        }
        Image(systemName: "chevron.forward")
          .appFont(AppTextRole.caption.weight(.semibold))
          .foregroundStyle(catbirdTheme.text(.secondary))
          .accessibilityHidden(true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .buttonStyle(.catbird(.muted, size: .lg, fullWidth: true))
    .accessibilityIdentifier("quickFilters.moreSettings")
  }

  /// Settings-level filters that Quick Filters does not show, counted for the More filters row.
  private var additionalFilterCount: Int {
    let settings = appState.feedFilterSettings
    var count = 0
    if appState.appSettings.hideNonPreferredLanguages || settings.isFilterEnabled(name: "Filter by Language") {
      count += 1
    }
    if !settings.mutedRepostAuthorDIDs.isEmpty {
      count += 1
    }
    if settings.hideReplyGatedPosts {
      count += 1
    }
    if let threshold = syncedFeedViewPref?.hideRepliesByLikeCount, threshold > 0 {
      count += 1
    }
    return count
  }

  private func sectionLabel(_ text: Text) -> some View {
    text
      .appFont(AppTextRole.sectionHeading)
      .foregroundStyle(catbirdTheme.text(.primary))
      .accessibilityAddTraits(.isHeader)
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

  private var hasAnyQuickFilterEnabled: Bool {
    Self.hasActiveQuickFilters(in: appState.feedFilterSettings)
      || syncedState(for: "Hide Reposts")
      || syncedState(for: "Hide Replies")
      || syncedState(for: "Hide Quote Posts")
  }

  private func clearAllQuickFilters() {
    Self.clearQuickFilters(in: appState.feedFilterSettings)
    let clearReposts = syncedState(for: "Hide Reposts") ? false : nil
    let clearReplies = syncedState(for: "Hide Replies") ? false : nil
    let clearQuotes = syncedState(for: "Hide Quote Posts") ? false : nil
    guard clearReposts != nil || clearReplies != nil || clearQuotes != nil else { return }
    let expectedDID = appState.userDID
    Task { @MainActor in
      do {
        try await appState.preferencesManager.setFeedViewPreferences(
          hideReplies: clearReplies,
          hideReposts: clearReposts,
          hideQuotePosts: clearQuotes,
          expectedAccountDID: expectedDID
        )
        if let prefs = try? await appState.preferencesManager.getPreferences() {
          syncedFeedViewPref = prefs.feedViewPref
        } else {
          syncedFeedViewPref = Self.syncedFeedViewPreference(for: appState)
        }
        NotificationCenter.default.post(name: NSNotification.Name("FeedFiltersChanged"), object: nil)
      } catch {
        if let message = UserFacingError.message(for: error, action: "reset filters") {
          appState.toastManager.show(ToastItem(message: message, icon: "exclamationmark.triangle.fill"))
        }
      }
    }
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

      FeedFilterRecoveryActions(onEditFilters: onEditFilters, onClearQuickFilters: onClearQuickFilters)
    }
    .padding(Space.x3l)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.clear)
    .accessibilityElement(children: .contain)
  }
}

struct FeedFilterRecoveryActions: View {
  let onEditFilters: () -> Void
  let onClearQuickFilters: () -> Void

  var body: some View {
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
}

#if DEBUG
#Preview {
  AsyncPreviewContent { appState in
    QuickFilterSheet()
        .environment(AppStateManager.shared)
  }
}
#endif

