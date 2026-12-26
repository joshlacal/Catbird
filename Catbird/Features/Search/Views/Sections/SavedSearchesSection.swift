//
//  SavedSearchesSection.swift
//  Catbird
//
//  Created on 10/13/25.
//  SRCH-015: Saved Searches
//

import Petrel
import SwiftUI

/// The saved searches on the Search screen: the last three used, with a link to the rest.
struct SavedSearchesSection: View {
  let savedSearches: [SavedSearch]
  let onSelect: (SavedSearch) -> Void
  let onDelete: (SavedSearch) -> Void
  let onShowAll: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.locale) private var locale

  private static let visibleCount = 3

  var body: some View {
    if !savedSearches.isEmpty {
      VStack(alignment: .leading, spacing: Space.xs) {
        DiscoverySectionHeader("Saved Searches") {
          if savedSearches.count > Self.visibleCount {
            Button(action: onShowAll) {
              Label("All Saved", systemImage: "chevron.forward")
                .labelStyle(DisclosureLinkLabelStyle())
                .appFont(AppTextRole.subheadline)
                .frame(minHeight: ControlHeight.minHitTarget)
            }
          }
        }

        VStack(spacing: 0) {
          let visible = savedSearches.prefix(Self.visibleCount)
          ForEach(visible) { search in
            row(search)
            if search.id != visible.last?.id {
              CatbirdHairline(extent: .leadingInset(Space.screenMargin + SavedSearchRowMetrics.textLeading))
            }
          }
        }
      }
    }
  }

  private func row(_ search: SavedSearch) -> some View {
    Button {
      onSelect(search)
    } label: {
      SavedSearchRow(search: search, detail: detail(for: search)) {}
        .padding(.vertical, Space.md)
        .padding(.horizontal, Space.screenMargin)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAction(named: Text("Delete", comment: "Accessibility action to delete a saved search")) {
      delete(search)
    }
    .contextMenu {
      Button {
        onSelect(search)
      } label: {
        Label("Run Search", systemImage: "magnifyingglass")
      }

      Button(role: .destructive) {
        delete(search)
      } label: {
        Label("Delete", systemImage: "trash")
      }
    }
  }

  private func delete(_ search: SavedSearch) {
    Motion.withAnimation(.exit, reduceMotion: reduceMotion) {
      onDelete(search)
    }
  }

  /// When it was last used, then what narrows it, such as "Last used 2 hr. ago · Latest · 3 filters".
  private func detail(for search: SavedSearch) -> String {
    var parts = [
      LocalizedStringResource(
        "Last used \(search.lastUsedPhrase(in: locale))",
        comment: "Relative time when a saved search was last used — variable is a relative time phrase"
      )
    ]
    if let scope = search.narrowedScope {
      parts.append(scope.localizedScopeTitle)
    }
    let filterCount = search.filters.activeFilterCount
    if filterCount > 0 {
      parts.append(
        LocalizedStringResource("\(filterCount) filters", comment: "Number of active filters saved with a search")
      )
    }
    return parts.joinedForDisplay(in: locale)
  }
}

// MARK: - Row

private enum SavedSearchRowMetrics {
  /// Where the text starts, so a separator can line up with it.
  static let textLeading = AvatarSize.md + Space.md
}

/// A saved search in a list: what you called it, what it looks for, and a line of detail.
private struct SavedSearchRow<Extras: View>: View {
  let search: SavedSearch
  let detail: String
  @ViewBuilder let extras: Extras

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack(spacing: Space.md) {
      CatbirdKindMark(systemImage: "bookmark.fill", hue: .thistle)

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(search.name)
          .appFont(AppTextRole.headline)
          .foregroundStyle(theme.text(.primary))
          .lineLimit(2)
        Text(search.query)
          .appFont(AppTextRole.footnote)
          .foregroundStyle(theme.text(.secondary))
          .lineLimit(2)
        Text(verbatim: detail)
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
        extras
      }
      .multilineTextAlignment(.leading)
      .frame(maxWidth: .infinity, alignment: .leading)

      Image(systemName: "chevron.forward")
        .appFont(AppTextRole.caption.weight(.semibold))
        .foregroundStyle(theme.text(.tertiary))
        .accessibilityHidden(true)
    }
  }
}

extension SavedSearch {
  /// The scope it searches when that isn't the usual one.
  fileprivate var narrowedScope: ContentType? {
    contentType.flatMap { $0 == .top ? nil : $0 }
  }

  /// How long ago it was last used, such as "2 hr. ago".
  fileprivate func lastUsedPhrase(in locale: Locale) -> String {
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .abbreviated
    formatter.dateTimeStyle = .named
    formatter.locale = locale
    return formatter.localizedString(for: lastUsed, relativeTo: Date())
  }
}

extension [LocalizedStringResource] {
  /// One line of small facts with a dot between them.
  fileprivate func joinedForDisplay(in locale: Locale) -> String {
    map { part in
      var part = part
      part.locale = locale
      return String(localized: part)
    }
    .joined(separator: " · ")
  }
}

// MARK: - All Saved Searches

/// Every saved search, with sorting, a filter field, and swipe to delete.
struct AllSavedSearchesView: View {
  let savedSearches: [SavedSearch]
  let onSelect: (SavedSearch) -> Void
  let onDelete: (SavedSearch) -> Void

  @Environment(\.dismiss) private var dismiss
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.locale) private var locale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  @State private var searchFilter = ""
  @State private var sortOption: SortOption = .recent
  /// Deleted while this screen is open. On iPhone the presenter hands the list over once, so a
  /// deleted search has to leave this list as well as storage.
  @State private var deletedIDs: Set<UUID> = []

  enum SortOption: String, CaseIterable {
    case recent = "Recently Used"
    case name = "Name"
    case created = "Date Created"

    var localizedTitle: LocalizedStringResource {
      switch self {
      case .recent:
        return LocalizedStringResource("Recently Used", comment: "Sort option for saved searches by last used time")
      case .name:
        return LocalizedStringResource("Name", comment: "Sort option for saved searches alphabetically by name")
      case .created:
        return LocalizedStringResource("Date Created", comment: "Sort option for saved searches by creation date")
      }
    }
  }

  private var remaining: [SavedSearch] {
    savedSearches.filter { !deletedIDs.contains($0.id) }
  }

  private var filteredSearches: [SavedSearch] {
    var searches = remaining
    if !searchFilter.isEmpty {
      searches = searches.filter {
        $0.name.localizedCaseInsensitiveContains(searchFilter)
          || $0.query.localizedCaseInsensitiveContains(searchFilter)
      }
    }
    switch sortOption {
    case .recent:
      searches.sort { $0.lastUsed > $1.lastUsed }
    case .name:
      searches.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    case .created:
      searches.sort { $0.createdAt > $1.createdAt }
    }
    return searches
  }

  var body: some View {
    let searches = filteredSearches
    NavigationStack {
      List {
        ForEach(searches) { search in
          row(search, isLast: search.id == searches.last?.id)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .background(theme.surface(.canvas))
      .overlay { emptyState }
      .navigationTitle("Saved Searches")
      .modifier(SavedSearchFilterField(text: $searchFilter))
      .toolbar {
        ToolbarItem(placement: .primaryAction) {
          Menu {
            Picker("Sort By", selection: $sortOption) {
              ForEach(SortOption.allCases, id: \.self) { option in
                Text(option.localizedTitle).tag(option)
              }
            }
          } label: {
            Image(systemName: "arrow.up.arrow.down")
          }
          .accessibilityLabel("Sort")
        }

        ToolbarItem(placement: .cancellationAction) {
          Button {
            dismiss()
          } label: {
            Image(systemName: "xmark")
          }
          .accessibilityLabel("Close")
        }
      }
    }
  }

  private func row(_ search: SavedSearch, isLast: Bool) -> some View {
    VStack(spacing: 0) {
      Button {
        onSelect(search)
        dismiss()
      } label: {
        SavedSearchRow(search: search, detail: detail(for: search)) {
          filtersPreview(search)
        }
        .padding(.horizontal, Space.screenMargin)
        .padding(.vertical, Space.md)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)

      if !isLast {
        CatbirdHairline(extent: .leadingInset(Space.screenMargin + SavedSearchRowMetrics.textLeading))
      }
    }
    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
      Button(role: .destructive) {
        Motion.withAnimation(.exit, reduceMotion: reduceMotion) {
          _ = deletedIDs.insert(search.id)
          onDelete(search)
        }
      } label: {
        Label("Delete", systemImage: "trash")
      }
    }
  }

  /// When it was made and last used, such as "Created Dec 3, 2026 · Used 2 hr. ago".
  private func detail(for search: SavedSearch) -> String {
    let created = search.createdAt.formatted(.dateTime.year().month(.abbreviated).day().locale(locale))
    return [
      LocalizedStringResource(
        "Created \(created)",
        comment: "Creation date of a saved search — variable is a formatted date"
      ),
      LocalizedStringResource(
        "Used \(search.lastUsedPhrase(in: locale))",
        comment: "Relative time when a saved search was last used — variable is a relative time phrase"
      )
    ].joinedForDisplay(in: locale)
  }

  /// The scope, order and filters it was saved with, when any of them narrow the results.
  @ViewBuilder
  private func filtersPreview(_ search: SavedSearch) -> some View {
    let items = search.filters.summaryItems(locale: locale)
    // Choosing Latest also sets the order, so the scope already says it.
    let showsSort = search.filters.sort != .top && search.narrowedScope == nil
    if search.narrowedScope != nil || showsSort || !items.isEmpty {
      LabelChipFlowLayout(horizontalSpacing: Space.sm, verticalSpacing: Space.sm) {
        if let scope = search.narrowedScope {
          CatbirdBadge(Text(scope.localizedTitle), tone: .neutral)
        }
        if showsSort {
          CatbirdBadge(
            Text(search.filters.sort.localizedDisplayName), systemImage: "arrow.up.arrow.down", tone: .neutral)
        }
        ForEach(items) { item in
          CatbirdBadge(Text(item.text), systemImage: item.icon, tone: .neutral)
        }
      }
      .padding(.top, Space.xs)
    }
  }

  @ViewBuilder
  private var emptyState: some View {
    if remaining.isEmpty {
      CatbirdEmptyState(
        LocalizedStringResource("No Saved Searches", comment: "Title of the empty saved searches list"),
        message: LocalizedStringResource(
          "Save your frequent searches for quick access.",
          comment: "Empty state description when no saved searches exist"
        )
      )
    } else if filteredSearches.isEmpty {
      ContentUnavailableView {
        Label("No Results", systemImage: "magnifyingglass")
      } description: {
        Text(
          "No searches match “\(searchFilter)”.",
          comment:
            "Empty state description when filtering saved searches yields no matches — variable is the filter query"
        )
      }
    }
  }
}

/// The field that narrows the list. Mac shows the whole list without one.
private struct SavedSearchFilterField: ViewModifier {
  @Binding var text: String

  func body(content: Content) -> some View {
    #if os(iOS)
      content
        .toolbarTitleDisplayMode(.large)
        .searchable(
          text: $text,
          placement: .navigationBarDrawer(displayMode: .automatic),
          prompt: "Search saved searches"
        )
    #else
      content
    #endif
  }
}

#Preview("Saved Searches Section") {
  let sampleSearches = [
    SavedSearch(name: "AI News", query: "artificial intelligence", filters: SearchFilterState()),
    SavedSearch(name: "Local Events", query: "events near me", filters: SearchFilterState()),
    SavedSearch(name: "Tech Updates", query: "technology", filters: SearchFilterState())
  ]

  SavedSearchesSection(
    savedSearches: sampleSearches,
    onSelect: { _ in },
    onDelete: { _ in },
    onShowAll: {}
  )
  .padding()
}

#Preview("All Saved Searches") {
  let sampleSearches = [
    SavedSearch(name: "AI News", query: "artificial intelligence", filters: SearchFilterState()),
    SavedSearch(name: "Local Events", query: "events near me", filters: SearchFilterState()),
    SavedSearch(name: "Tech Updates", query: "technology", filters: SearchFilterState())
  ]

  AllSavedSearchesView(
    savedSearches: sampleSearches,
    onSelect: { _ in },
    onDelete: { _ in }
  )
}
