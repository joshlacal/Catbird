import SwiftUI

// MARK: - Active Filter Summary & Segment Helpers

extension FeedFilterSettingsView {
  static let selectableContentTypes: [FeedContentType] = [.any, .text, .media]

  func shortSegmentTitle(for type: FeedContentType) -> String {
    switch type {
    case .any:
      return String(localized: "All", comment: "Segmented post type option showing all posts")
    case .text:
      return String(localized: "Text", comment: "Segmented post type option showing text-only posts")
    case .media:
      return String(localized: "Media", comment: "Segmented post type option showing media-only posts")
    case .conflicting:
      return type.title
    }
  }

  var activeFilterChips: [ActiveFeedFilterChip] {
    var chips: [ActiveFeedFilterChip] = []
    appendSyncedFilterChips(into: &chips)
    appendLocalFilterChips(into: &chips)
    if mutedWordCount > 0 {
      let label =
        mutedWordCount == 1
        ? String(localized: "1 muted word", comment: "Active filter summary chip for one muted word")
        : String(
          localized: "\(mutedWordCount) muted words",
          comment: "Active filter summary chip for multiple muted words — variable is the count"
        )
      chips.append(
        ActiveFeedFilterChip(
          id: "mutedWords",
          title: label,
          isSynced: true,
          accessibilityLabel: label,
          accessibilityIdentifier: "feed.activeFilter.mutedWords",
          onClear: nil
        )
      )
    }
    return chips
  }

  private struct VisibilityFilterDescriptor {
    let id: String
    let synced: Bool
    let chipID: String
  }

  private func appendSyncedFilterChips(into chips: inout [ActiveFeedFilterChip]) {
    guard let editor = currentEditor, editor.hasLoaded else { return }
    appendVisibilityFilterChips(editor: editor, into: &chips)
    appendReplyDetailFilterChips(editor: editor, into: &chips)
  }

  private func appendVisibilityFilterChips(
    editor: FeedPreferenceEditor,
    into chips: inout [ActiveFeedFilterChip]
  ) {
    let filterSettings = currentAppState.feedFilterSettings
    let visibilityItems: [VisibilityFilterDescriptor] = [
      .init(id: "Hide Replies", synced: editor.confirmed?.hideReplies ?? false, chipID: "feed.activeFilter.replies"),
      .init(id: "Hide Reposts", synced: editor.confirmed?.hideReposts ?? false, chipID: "feed.activeFilter.reposts"),
      .init(
        id: "Hide Quote Posts",
        synced: editor.confirmed?.hideQuotePosts ?? false,
        chipID: "feed.activeFilter.quotes"
      )
    ]

    for item in visibilityItems {
      let sources = FeedFilterSources(local: filterSettings.isFilterEnabled(name: item.id), synced: item.synced)
      guard sources.isHidden else { continue }
      let name = FeedFilter.localizedName(for: item.id)
      chips.append(
        ActiveFeedFilterChip.clearable(
          id: item.id,
          name: name,
          isSynced: sources.synced,
          accessibilityID: item.chipID
        ) { requestShowVisibility(item.id, sources: sources) }
      )
    }
  }

  private func appendReplyDetailFilterChips(
    editor: FeedPreferenceEditor,
    into chips: inout [ActiveFeedFilterChip]
  ) {
    guard !repliesAreHidden else { return }

    if editor.displayedHideRepliesByUnfollowed {
      let name = String(
        localized: "Unfollowed Replies",
        comment: "Short active filter chip for hiding replies to unfollowed accounts"
      )
      chips.append(
        ActiveFeedFilterChip(
          id: "unfollowedReplies",
          title: "\(name) ×",
          isSynced: true,
          accessibilityLabel: String(
            localized: "Hide Replies to People You Don’t Follow",
            comment: "Accessibility label for unfollowed replies chip"
          ),
          accessibilityIdentifier: "feed.activeFilter.unfollowedReplies",
          onClear: { editor.scheduleSubmit(.unfollowedReplies(false)) }
        )
      )
    }

    if let minLikes = editor.displayedReplyLikeThreshold, minLikes > 0 {
      let title = String(
        localized: "Replies ≥ \(minLikes) ×",
        comment: "Active filter chip showing minimum likes for replies — variable is the like count"
      )
      chips.append(
        ActiveFeedFilterChip(
          id: "replyMinLikes",
          title: title,
          isSynced: true,
          accessibilityLabel: String(
            localized: "Minimum \(minLikes) likes for replies",
            comment: "Accessibility label for minimum likes reply filter chip"
          ),
          accessibilityIdentifier: "feed.activeFilter.replyMinLikes",
          onClear: { editor.scheduleSubmit(.minimumLikes(nil)) }
        )
      )
    }
  }

  private func appendLocalFilterChips(into chips: inout [ActiveFeedFilterChip]) {
    let settings = currentAppState.feedFilterSettings
    appendPostTypeLocalChips(settings: settings, into: &chips)
    appendEmbedAndThreadLocalChips(settings: settings, into: &chips)
  }

  private func appendPostTypeLocalChips(
    settings: FeedFilterSettings,
    into chips: inout [ActiveFeedFilterChip]
  ) {
    if settings.contentType != .any {
      chips.append(
        .clearable(
          id: "contentType",
          name: settings.contentType.title,
          isSynced: false,
          accessibilityID: "feed.activeFilter.contentType"
        ) { settings.setContentType(.any) }
      )
    }
    if settings.isFilterEnabled(name: "Hide Link Posts") {
      chips.append(
        .clearable(
          id: "hideLinkPosts",
          name: String(localized: "Hide Link Posts", comment: "Active filter chip for hiding link posts"),
          isSynced: false,
          accessibilityID: "feed.activeFilter.hideLinkPosts"
        ) { settings.setFilter(id: "Hide Link Posts", enabled: false) }
      )
    }
  }

  private func appendEmbedAndThreadLocalChips(
    settings: FeedFilterSettings,
    into chips: inout [ActiveFeedFilterChip]
  ) {
    if settings.hideBlockedEmbeds {
      chips.append(
        .clearable(
          id: "hideBlockedQuotes",
          name: String(localized: "Hide Blocked Quotes", comment: "Active filter chip for hiding blocked quotes"),
          isSynced: false,
          accessibilityID: "feed.activeFilter.hideBlockedQuotes"
        ) { settings.setHideBlockedEmbeds(false) }
      )
    }
    if settings.hideReplyGatedPosts {
      chips.append(
        .clearable(
          id: "hideReplyGated",
          name: String(localized: "Hide Reply-Gated", comment: "Active filter chip for hiding reply-gated posts"),
          isSynced: false,
          accessibilityID: "feed.activeFilter.hideReplyGated"
        ) { settings.setHideReplyGatedPosts(false) }
      )
    }
    if settings.isFilterEnabled(name: "Hide Duplicate Posts") {
      chips.append(
        .clearable(
          id: "hideDuplicates",
          name: String(
            localized: "Hide Repeated Parents",
            comment: "Active filter chip for hiding repeated parent posts"
          ),
          isSynced: false,
          accessibilityID: "feed.activeFilter.hideDuplicates"
        ) { settings.setFilter(id: "Hide Duplicate Posts", enabled: false) }
      )
    }
  }
}

// MARK: - Active Filter Summary Strip

struct ActiveFeedFilterChip: Identifiable {
  let id: String
  let title: String
  let isSynced: Bool
  let accessibilityLabel: String
  let accessibilityIdentifier: String
  let onClear: (() -> Void)?

  static func clearable(
    id: String,
    name: String,
    isSynced: Bool,
    accessibilityID: String,
    onClear: @escaping () -> Void
  ) -> ActiveFeedFilterChip {
    ActiveFeedFilterChip(
      id: id,
      title: "\(name) ×",
      isSynced: isSynced,
      accessibilityLabel: name,
      accessibilityIdentifier: accessibilityID,
      onClear: onClear
    )
  }
}

struct ActiveFilterSummaryStrip: View {
  let chips: [ActiveFeedFilterChip]
  let syncedEnabled: Bool

  private var syncedCount: Int { chips.filter(\.isSynced).count }
  private var localCount: Int { chips.filter { !$0.isSynced }.count }

  private var totalLabel: String {
    chips.count == 1
      ? String(localized: "1 active filter", comment: "Summary header when one feed filter is active")
      : String(
        localized: "\(chips.count) active filters",
        comment: "Summary header when multiple feed filters are active — variable is the count"
      )
  }

  private var scopeBreakdown: String {
    switch (syncedCount, localCount) {
    case (let synced, let local) where synced > 0 && local > 0:
      return String(
        localized: "\(synced) synced, \(local) on this device",
        comment: "Breakdown of active synced and local feed filters"
      )
    case (let synced, _) where synced > 0:
      return String(localized: "\(synced) synced", comment: "Breakdown when only synced feed filters are active")
    default:
      return String(
        localized: "\(localCount) on this device",
        comment: "Breakdown when only device-local feed filters are active"
      )
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
        Text(totalLabel)
          .appFont(AppTextRole.footnote.weight(.medium))
          .monospacedDigit()
          .foregroundStyle(.secondary)
        Spacer(minLength: Space.sm)
        Text(scopeBreakdown)
          .appFont(AppTextRole.caption)
          .monospacedDigit()
          .foregroundStyle(.secondary)
      }
      .accessibilityElement(children: .combine)

      LabelChipFlowLayout(horizontalSpacing: Space.sm, verticalSpacing: Space.xs) {
        ForEach(chips) { chip in
          if let onClear = chip.onClear {
            CatbirdChip(
              title: Text(chip.title),
              size: .sm,
              action: onClear
            )
            .monospacedDigit()
            .disabled(chip.isSynced && !syncedEnabled)
            .accessibilityLabel(chip.accessibilityLabel)
            .accessibilityHint("Turns off this filter")
            .accessibilityIdentifier(chip.accessibilityIdentifier)
          } else {
            CatbirdBadge(Text(chip.title), tone: .neutral)
              .monospacedDigit()
              .accessibilityLabel(chip.accessibilityLabel)
              .accessibilityIdentifier(chip.accessibilityIdentifier)
          }
        }
      }
    }
    .padding(.vertical, Space.xs)
  }
}
