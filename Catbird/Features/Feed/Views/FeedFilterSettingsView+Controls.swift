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
      let label = mutedWordCount == 1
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

  private func appendSyncedFilterChips(into chips: inout [ActiveFeedFilterChip]) {
    guard let editor = currentEditor, editor.hasLoaded else { return }
    let filterSettings = currentAppState.feedFilterSettings

    let visibilityItems: [(id: String, synced: Bool, chipID: String)] = [
      ("Hide Replies", editor.confirmed?.hideReplies ?? false, "feed.activeFilter.replies"),
      ("Hide Reposts", editor.confirmed?.hideReposts ?? false, "feed.activeFilter.reposts"),
      ("Hide Quote Posts", editor.confirmed?.hideQuotePosts ?? false, "feed.activeFilter.quotes")
    ]
    for item in visibilityItems {
      let sources = FeedFilterSources(local: filterSettings.isFilterEnabled(name: item.id), synced: item.synced)
      if sources.isHidden {
        let name = FeedFilter.localizedName(for: item.id)
        chips.append(
          ActiveFeedFilterChip(
            id: item.id,
            title: "\(name) ×",
            isSynced: sources.synced,
            accessibilityLabel: name,
            accessibilityIdentifier: item.chipID,
            onClear: { requestShowVisibility(item.id, sources: sources) }
          )
        )
      }
    }

    if !repliesAreHidden && editor.displayedHideRepliesByUnfollowed {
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

    if !repliesAreHidden, let minLikes = editor.displayedReplyLikeThreshold, minLikes > 0 {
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
    if settings.contentType != .any {
      let name = settings.contentType.title
      chips.append(ActiveFeedFilterChip(
        id: "contentType", title: "\(name) ×", isSynced: false, accessibilityLabel: name,
        accessibilityIdentifier: "feed.activeFilter.contentType", onClear: { settings.setContentType(.any) }
      ))
    }
    if settings.isFilterEnabled(name: "Hide Link Posts") {
      let name = String(localized: "Hide Link Posts", comment: "Active filter chip for hiding link posts")
      chips.append(ActiveFeedFilterChip(
        id: "hideLinkPosts", title: "\(name) ×", isSynced: false, accessibilityLabel: name,
        accessibilityIdentifier: "feed.activeFilter.hideLinkPosts",
        onClear: { settings.setFilter(id: "Hide Link Posts", enabled: false) }
      ))
    }
    if settings.hideBlockedEmbeds {
      let name = String(localized: "Hide Blocked Quotes", comment: "Active filter chip for hiding blocked quotes")
      chips.append(ActiveFeedFilterChip(
        id: "hideBlockedQuotes", title: "\(name) ×", isSynced: false, accessibilityLabel: name,
        accessibilityIdentifier: "feed.activeFilter.hideBlockedQuotes",
        onClear: { settings.setHideBlockedEmbeds(false) }
      ))
    }
    if settings.hideReplyGatedPosts {
      let name = String(localized: "Hide Reply-Gated", comment: "Active filter chip for hiding reply-gated posts")
      chips.append(ActiveFeedFilterChip(
        id: "hideReplyGated", title: "\(name) ×", isSynced: false, accessibilityLabel: name,
        accessibilityIdentifier: "feed.activeFilter.hideReplyGated",
        onClear: { settings.setHideReplyGatedPosts(false) }
      ))
    }
    if settings.isFilterEnabled(name: "Hide Duplicate Posts") {
      let name = String(
        localized: "Hide Repeated Parents",
        comment: "Active filter chip for hiding repeated parent posts"
      )
      chips.append(
        ActiveFeedFilterChip(
          id: "hideDuplicates",
          title: "\(name) ×",
          isSynced: false,
          accessibilityLabel: name,
          accessibilityIdentifier: "feed.activeFilter.hideDuplicates",
          onClear: { settings.setFilter(id: "Hide Duplicate Posts", enabled: false) }
        )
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

// MARK: - Detented Reply-Like Slider

enum ReplyLikeDetents {
  static let values: [Int] = [0, 2, 5, 10, 25, 50, 100]

  static func nearestIndex(for threshold: Int?) -> Int {
    guard let threshold, threshold > 0 else { return 0 }
    var bestIndex = 0
    var bestDistance = Int.max
    for (index, detent) in values.enumerated() {
      let distance = abs(detent - threshold)
      if distance < bestDistance {
        bestDistance = distance
        bestIndex = index
      }
    }
    return bestIndex
  }

  static func value(at index: Int) -> Int {
    let clamped = min(max(index, 0), values.count - 1)
    return values[clamped]
  }
}

struct ReplyLikeThresholdSliderRow: View {
  let savedThreshold: Int?
  let isDisabled: Bool
  let onCommit: (Int?) -> Void

  @Environment(\.catbirdTheme) private var theme
  @State private var sliderIndex: Double
  @State private var isDragging = false

  init(savedThreshold: Int?, isDisabled: Bool, onCommit: @escaping (Int?) -> Void) {
    self.savedThreshold = savedThreshold
    self.isDisabled = isDisabled
    self.onCommit = onCommit
    _sliderIndex = State(initialValue: Double(ReplyLikeDetents.nearestIndex(for: savedThreshold)))
  }

  private var selectedIndex: Int {
    Int(sliderIndex.rounded())
  }

  private var displayedLikes: Int {
    if isDragging {
      return ReplyLikeDetents.value(at: selectedIndex)
    }
    if let savedThreshold, savedThreshold > 0 {
      return savedThreshold
    }
    return 0
  }

  private var likesReadout: String {
    if displayedLikes == 1 {
      return String(localized: "1 like", comment: "Minimum likes threshold readout for one like")
    }
    return String(
      localized: "\(displayedLikes) likes",
      comment: "Minimum likes threshold readout — variable is the like count"
    )
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
        Text("Minimum Likes for Replies")
          .appFont(AppTextRole.body)
        Spacer(minLength: Space.sm)
        Text(likesReadout)
          .appFont(AppTextRole.headline)
          .monospacedDigit()
      }
      .accessibilityElement(children: .combine)

      Slider(
        value: $sliderIndex,
        in: 0...Double(ReplyLikeDetents.values.count - 1),
        step: 1
      ) {
        Text("Minimum Likes for Replies")
      } onEditingChanged: { editing in
        isDragging = editing
        if !editing {
          commit(detentValue: ReplyLikeDetents.value(at: selectedIndex))
        }
      }
      .disabled(isDisabled)
      .sensoryFeedback(.selection, trigger: selectedIndex)
      .accessibilityLabel("Minimum Likes for Replies")
      .accessibilityValue(likesReadout)
      .accessibilityIdentifier("feed.replyLikeThreshold.slider")

      HStack(spacing: 0) {
        ForEach(Array(ReplyLikeDetents.values.enumerated()), id: \.offset) { index, value in
          let isSelected = index == selectedIndex
          Button {
            sliderIndex = Double(index)
            commit(detentValue: value)
          } label: {
            Text("\(value)")
              .appFont(isSelected ? AppTextRole.caption.weight(.semibold) : AppTextRole.caption)
              .monospacedDigit()
              .foregroundStyle(isSelected ? theme.accentText : .secondary)
              .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .disabled(isDisabled)
          .accessibilityLabel(
            Text(
              "\(value) likes",
              comment: "Accessibility label for reply minimum likes detent button"
            )
          )
          .accessibilityAddTraits(isSelected ? .isSelected : [])
          .accessibilityIdentifier("feed.replyLikeThreshold.tick.\(value)")
        }
      }

      if let savedThreshold, !(0...100).contains(savedThreshold) {
        Text("Saved minimum: \(savedThreshold). Choose a value from 0 to 100 above to replace it.")
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, Space.xs)
    .onChange(of: savedThreshold) { _, newValue in
      if !isDragging {
        sliderIndex = Double(ReplyLikeDetents.nearestIndex(for: newValue))
      }
    }
  }

  private func commit(detentValue: Int) {
    let target: Int? = detentValue == 0 ? nil : detentValue
    if target != savedThreshold {
      onCommit(target)
    }
  }
}
