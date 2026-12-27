import SwiftUI

/// An always-accessible tactile filter rail shown above Top and Latest post search results.
/// Supports one-tap facet toggles, anchored inline popovers for Date range / Replies / Language,
/// per-chip dismissal for active filters, and opening `SearchFiltersSheet` for typed/exclusion filters.
public struct SearchFilterBar: View {
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.locale) private var environmentLocale

  public let filterState: SearchFilterState
  public let locale: Locale?
  public let onUpdateFilters: ((SearchFilterState) -> Void)?
  public let onFiltersTap: () -> Void
  public let onResetFilters: (() -> Void)?

  @State private var isShowingDatePopover = false
  @State private var isShowingRepliesPopover = false
  @State private var isShowingLanguagePopover = false

  private var resolvedLocale: Locale {
    locale ?? environmentLocale
  }

  public init(
    filterState: SearchFilterState,
    locale: Locale? = nil,
    onUpdateFilters: ((SearchFilterState) -> Void)? = nil,
    onFiltersTap: @escaping () -> Void,
    onResetFilters: (() -> Void)? = nil
  ) {
    self.filterState = filterState
    self.locale = locale
    self.onUpdateFilters = onUpdateFilters
    self.onFiltersTap = onFiltersTap
    self.onResetFilters = onResetFilters
  }

  public init(
    activeFilterCount: Int,
    summaryItems: [SearchFilterSummaryItem] = [],
    onFiltersTap: @escaping () -> Void,
    onResetFilters: (() -> Void)? = nil
  ) {
    self.filterState = SearchFilterState()
    self.locale = nil
    self.onUpdateFilters = nil
    self.onFiltersTap = onFiltersTap
    self.onResetFilters = onResetFilters
  }

  private var activeFilterCount: Int {
    filterState.activeFilterCount
  }

  private var sortedLanguages: [LanguageOption] {
    LanguageOption.supportedLanguages.sorted {
      if $0.isPreferred != $1.isPreferred { return $0.isPreferred }
      return $0.localizedName(in: resolvedLocale)
        .localizedStandardCompare($1.localizedName(in: resolvedLocale)) == .orderedAscending
    }
  }

  public var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: Space.sm) {
        filtersChip
        dateRangeChip
        mediaToggleChip
        followingToggleChip
        videoToggleChip
        repliesChip
        languageChip
        activeTypedFilterChips
        clearFiltersButton
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.sm)
    }
    .background(theme.surface(.canvas))
    .overlay(alignment: .bottom) {
      CatbirdHairline(extent: .fullWidth)
    }
  }

  // MARK: - Leading Filters Chip

  private var filtersChip: some View {
    Button(action: onFiltersTap) {
      HStack(spacing: Space.xs) {
        Image(systemName: "slider.horizontal.3")
          .accessibilityHidden(true)
        Text("Filters", comment: "Button chip to open post search filters")
        if activeFilterCount > 0 {
          Text(activeFilterCount, format: .number)
            .appFont(AppTextRole.caption2.weight(.semibold), monospacedDigits: true)
            .foregroundStyle(theme.onAccent)
            .padding(.horizontal, Space.xs)
            .frame(minWidth: Space.lg, minHeight: Space.lg)
            .background(Capsule(style: .continuous).fill(theme.accentChrome))
        }
      }
    }
    .buttonStyle(.catbird(activeFilterCount > 0 ? .tonal : .outline, size: .sm))
    .accessibilityIdentifier("searchFiltersButton")
    .accessibilityLabel(
      activeFilterCount > 0
        ? Text(
          "Filters, \(activeFilterCount) active",
          comment: "Accessibility label for search filters button showing number of active filters"
        )
        : Text("Filters", comment: "Accessibility label for search filters button")
    )
  }

  // MARK: - Date Range Inline Popover Chip

  private var dateRangeChip: some View {
    Group {
      if filterState.hasDateFilter {
        activeDismissibleChip(
          title: Text(filterState.dateRange.localizedDisplayName),
          dismissAccessibilityLabel: Text(
            "Remove date range filter",
            comment: "Accessibility label to clear the active date range search filter"
          ),
          accessibilityIdentifier: "searchFilterChip.dateRange",
          onPrimaryTap: { isShowingDatePopover = true },
          onDismiss: {
            mutateFilters { $0.selectDateRange(.anytime) }
          }
        )
      } else {
        Button {
          isShowingDatePopover = true
        } label: {
          Text("Date range", comment: "Inline search filter chip for selecting a post date range")
        }
        .buttonStyle(.catbird(.outline, size: .sm))
        .accessibilityIdentifier("searchFilterChip.dateRange")
      }
    }
    .popover(isPresented: $isShowingDatePopover, arrowEdge: .top) {
      SearchFilterDatePopover(
        selectedRange: filterState.dateRange,
        onSelect: { range in
          isShowingDatePopover = false
          if range == .custom {
            mutateFilters { $0.selectDateRange(.custom) }
            onFiltersTap()
          } else {
            mutateFilters { $0.selectDateRange(range) }
          }
        }
      )
      .presentationCompactAdaptation(.popover)
    }
  }

  // MARK: - One-Tap Boolean Toggle Chips

  private var mediaToggleChip: some View {
    inlineToggleChip(
      title: Text("Media only", comment: "Inline search filter toggle for posts with media"),
      isActive: filterState.hasMedia,
      accessibilityIdentifier: "searchFilterChip.mediaOnly"
    ) {
      mutateFilters { $0.hasMedia.toggle() }
    }
  }

  private var followingToggleChip: some View {
    inlineToggleChip(
      title: Text("Following", comment: "Inline search filter toggle for posts from followed accounts"),
      isActive: filterState.following,
      accessibilityIdentifier: "searchFilterChip.following"
    ) {
      mutateFilters { $0.following.toggle() }
    }
  }

  private var videoToggleChip: some View {
    inlineToggleChip(
      title: Text("Video only", comment: "Inline search filter toggle for posts with video"),
      isActive: filterState.hasVideo,
      accessibilityIdentifier: "searchFilterChip.videoOnly"
    ) {
      mutateFilters { $0.hasVideo.toggle() }
    }
  }

  private func inlineToggleChip(
    title: Text,
    isActive: Bool,
    accessibilityIdentifier: String,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: Space.xs) {
        title
        if isActive {
          Image(systemName: "xmark")
            .appFont(AppTextRole.caption2.weight(.semibold))
            .accessibilityHidden(true)
        }
      }
    }
    .buttonStyle(.catbird(isActive ? .primary : .outline, size: .sm))
    .accessibilityIdentifier(accessibilityIdentifier)
    .accessibilityAddTraits(isActive ? .isSelected : [])
    .catbirdAnimation(MotionIntent.instant, value: isActive)
  }

  // MARK: - Replies Inline Popover Chip

  private var repliesChip: some View {
    Group {
      if filterState.replyMode != .any {
        activeDismissibleChip(
          title: Text(filterState.replyMode.localizedDisplayName),
          dismissAccessibilityLabel: Text(
            "Remove replies filter",
            comment: "Accessibility label to clear the active replies search filter"
          ),
          accessibilityIdentifier: "searchFilterChip.replies",
          onPrimaryTap: { isShowingRepliesPopover = true },
          onDismiss: {
            mutateFilters { $0.replyMode = .any }
          }
        )
      } else {
        Button {
          isShowingRepliesPopover = true
        } label: {
          Text("Replies", comment: "Inline search filter chip for filtering replies")
        }
        .buttonStyle(.catbird(.outline, size: .sm))
        .accessibilityIdentifier("searchFilterChip.replies")
      }
    }
    .popover(isPresented: $isShowingRepliesPopover, arrowEdge: .top) {
      SearchFilterRepliesPopover(
        selectedMode: filterState.replyMode,
        onSelect: { mode in
          isShowingRepliesPopover = false
          mutateFilters { $0.replyMode = mode }
        }
      )
      .presentationCompactAdaptation(.popover)
    }
  }

  // MARK: - Language Inline Popover Chip

  private var languageChip: some View {
    Group {
      if let code = filterState.language?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty {
        let languageLabel = resolvedLocale.localizedString(forLanguageCode: code) ?? code.uppercased()
        activeDismissibleChip(
          title: Text(verbatim: languageLabel),
          dismissAccessibilityLabel: Text(
            "Remove language filter",
            comment: "Accessibility label to clear the active language search filter"
          ),
          accessibilityIdentifier: "searchFilterChip.language",
          onPrimaryTap: { isShowingLanguagePopover = true },
          onDismiss: {
            mutateFilters { $0.language = nil }
          }
        )
      } else {
        Button {
          isShowingLanguagePopover = true
        } label: {
          Text("Language", comment: "Inline search filter chip for selecting a post language")
        }
        .buttonStyle(.catbird(.outline, size: .sm))
        .accessibilityIdentifier("searchFilterChip.language")
      }
    }
    .popover(isPresented: $isShowingLanguagePopover, arrowEdge: .top) {
      SearchFilterLanguagePopover(
        selectedLanguage: filterState.language,
        languages: sortedLanguages,
        locale: resolvedLocale,
        onSelect: { code in
          isShowingLanguagePopover = false
          mutateFilters { $0.language = code }
        }
      )
      .presentationCompactAdaptation(.popover)
    }
  }

  // MARK: - Active Typed / Exclusion Filter Chips

  private var activeTypedFilterChips: some View {
    ForEach(filterState.activeTypedFilters(locale: resolvedLocale)) { item in
      activeDismissibleChip(
        title: Text(verbatim: item.text),
        dismissAccessibilityLabel: Text(
          "Remove \(item.text) filter",
          comment: "Accessibility label to clear a specific active search filter chip"
        ),
        accessibilityIdentifier: "searchFilterChip.\(item.kind.rawValue)",
        onPrimaryTap: onFiltersTap,
        onDismiss: {
          mutateFilters { $0.clearTypedFilter(item.kind) }
        }
      )
    }
  }

  // MARK: - Clear Action

  @ViewBuilder
  private var clearFiltersButton: some View {
    if activeFilterCount > 0, let onResetFilters {
      Button(action: onResetFilters) {
        Text("Clear", comment: "Button to clear all active search filters")
      }
      .buttonStyle(.catbird(.quiet, size: .sm))
      .accessibilityIdentifier("searchFiltersClearButton")
      .accessibilityLabel(
        Text("Clear filters", comment: "Accessibility label for button to reset search filters")
      )
    }
  }

  // MARK: - Shared Active Dismissible Pill

  private func activeDismissibleChip(
    title: Text,
    dismissAccessibilityLabel: Text,
    accessibilityIdentifier: String,
    onPrimaryTap: @escaping () -> Void,
    onDismiss: @escaping () -> Void
  ) -> some View {
    HStack(spacing: 0) {
      Button(action: onPrimaryTap) {
        title
      }
      .buttonStyle(.catbird(.onAccent, size: .sm))
      .accessibilityIdentifier(accessibilityIdentifier)
      .accessibilityAddTraits(.isSelected)

      CatbirdIconButton(
        systemImage: "xmark",
        label: dismissAccessibilityLabel,
        size: .sm,
        style: .onAccent,
        action: onDismiss
      )
      .accessibilityIdentifier("\(accessibilityIdentifier).dismiss")
    }
    .background {
      Capsule(style: .continuous)
        .fill(theme.accentChrome)
        .frame(height: ControlHeight.sm)
    }
  }

  private func mutateFilters(_ update: (inout SearchFilterState) -> Void) {
    guard let onUpdateFilters else {
      onFiltersTap()
      return
    }
    var updated = filterState
    update(&updated)
    onUpdateFilters(updated)
  }
}

// MARK: - Inline Popover Menus

private struct SearchFilterDatePopover: View {
  let selectedRange: SearchDateRange
  let onSelect: (SearchDateRange) -> Void

  @Environment(\.catbirdTheme) private var theme

  private var presetRanges: [SearchDateRange] {
    [.anytime, .today, .week, .month, .year]
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(presetRanges) { range in
        SearchFilterPopoverRow(
          title: Text(range.localizedDisplayName),
          isSelected: selectedRange == range
        ) {
          onSelect(range)
        }
      }

      CatbirdHairline(extent: .fullWidth)
        .padding(.vertical, Space.xs)

      SearchFilterPopoverRow(
        title: Text(SearchDateRange.custom.localizedDisplayName),
        isSelected: selectedRange == .custom,
        showsDisclosure: true
      ) {
        onSelect(.custom)
      }
    }
    .padding(.vertical, Space.xs)
    .frame(minWidth: 200)
    .background(theme.surface(.elevated))
  }
}

private struct SearchFilterRepliesPopover: View {
  let selectedMode: SearchReplyMode
  let onSelect: (SearchReplyMode) -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(SearchReplyMode.allCases) { mode in
        SearchFilterPopoverRow(
          title: Text(mode.localizedDisplayName),
          isSelected: selectedMode == mode
        ) {
          onSelect(mode)
        }
      }
    }
    .padding(.vertical, Space.xs)
    .frame(minWidth: 200)
    .background(theme.surface(.elevated))
  }
}

private struct SearchFilterLanguagePopover: View {
  let selectedLanguage: String?
  let languages: [LanguageOption]
  let locale: Locale
  let onSelect: (String?) -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        SearchFilterPopoverRow(
          title: Text("Any language", comment: "Search filter option to include posts in any language"),
          isSelected: selectedLanguage == nil || selectedLanguage?.isEmpty == true
        ) {
          onSelect(nil)
        }

        CatbirdHairline(extent: .fullWidth)
          .padding(.vertical, Space.xs)

        ForEach(languages) { language in
          SearchFilterPopoverRow(
            title: Text(verbatim: language.localizedName(in: locale)),
            isSelected: selectedLanguage == language.code
          ) {
            onSelect(language.code)
          }
        }
      }
      .padding(.vertical, Space.xs)
    }
    .frame(minWidth: 220, maxHeight: 320)
    .background(theme.surface(.elevated))
  }
}

private struct SearchFilterPopoverRow: View {
  let title: Text
  let isSelected: Bool
  var showsDisclosure = false
  let action: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Button(action: action) {
      HStack(spacing: Space.sm) {
        title
          .appFont(isSelected ? AppTextRole.subheadline.weight(.semibold) : AppTextRole.subheadline)
          .foregroundStyle(isSelected ? theme.accentText : theme.text(.primary))
          .lineLimit(1)
        Spacer(minLength: Space.md)
        if isSelected && !showsDisclosure {
          Image(systemName: "checkmark")
            .appFont(AppTextRole.footnote.weight(.semibold))
            .foregroundStyle(theme.accentText)
            .accessibilityHidden(true)
        } else if showsDisclosure {
          Image(systemName: "chevron.right")
            .appFont(AppTextRole.caption.weight(.semibold))
            .foregroundStyle(theme.text(.tertiary))
            .accessibilityHidden(true)
        }
      }
      .padding(.horizontal, Space.lg)
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}
