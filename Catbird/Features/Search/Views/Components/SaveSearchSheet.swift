//
//  SaveSearchSheet.swift
//  Catbird
//
//  Created on 10/13/25.
//  SRCH-015: Save current search with custom name
//

import SwiftUI

/// Sheet view for saving a search with a custom name
struct SaveSearchSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.locale) private var locale

  let query: String
  let filters: SearchFilterState
  var contentType: ContentType = .top
  let onSave: (String) -> Void

  @State private var searchName = ""
  @FocusState private var isNameFieldFocused: Bool

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("Search Name", text: $searchName)
            .focused($isNameFieldFocused)
            .appFont(AppTextRole.body)

          LabeledContent {
            Text(query)
              .appFont(AppTextRole.body)
              .foregroundStyle(theme.text(.primary))
              .lineLimit(2)
          } label: {
            detailLabel("Query")
          }

          if contentType != .top {
            LabeledContent {
              CatbirdBadge(Text(contentType.localizedTitle), tone: .neutral)
            } label: {
              detailLabel("Scope")
            }
          }
        } header: {
          Text("Search Details")
        } footer: {
          Text("Give this search a memorable name for quick access later.")
        }
        .listRowBackground(Color.dynamicGroupedRowBackground(appState.themeManager, currentScheme: colorScheme))

        if hasActiveFilters {
          Section {
            activeFiltersView
          } header: {
            Text("Active Filters")
          }
          .listRowBackground(Color.dynamicGroupedRowBackground(appState.themeManager, currentScheme: colorScheme))
        }
      }
      .scrollContentBackground(.hidden)
      .background(Color.dynamicGroupedBackground(appState.themeManager, currentScheme: colorScheme))
      .navigationTitle("Save Search")
      .modifier(SaveSearchTitleStyle())
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") { saveSearch() }
            .disabled(trimmedName.isEmpty)
        }

        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
      }
      .onAppear {
        if searchName.isEmpty {
          searchName = suggestedName
        }

        // The keyboard waits until the sheet has finished rising.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
          isNameFieldFocused = true
        }
      }
    }
  }

  private func detailLabel(_ title: LocalizedStringKey) -> some View {
    Text(title)
      .appFont(AppTextRole.subheadline)
      .foregroundStyle(theme.text(.secondary))
  }

  // MARK: - Filters

  @ViewBuilder
  private var activeFiltersView: some View {
    if showsSort {
      filterRow(icon: "arrow.up.arrow.down", text: localizedSortedByLabel)
    }

    ForEach(filters.summaryItems(locale: locale)) { item in
      filterRow(icon: item.icon, text: item.text)
    }
  }

  private func filterRow(icon: String, text: String) -> some View {
    Label {
      Text(text)
        .foregroundStyle(theme.text(.primary))
    } icon: {
      Image(systemName: icon)
        .foregroundStyle(theme.text(.secondary))
    }
    .appFont(AppTextRole.subheadline)
  }

  private var localizedSortedByLabel: String {
    var sortResource = filters.sort.localizedDisplayName
    sortResource.locale = locale
    let sortName = String(localized: sortResource)
    var sortedByResource = LocalizedStringResource(
      "Sorted by \(sortName)",
      comment: "Saved search summary row showing sort order — variable is the localized sort mode name"
    )
    sortedByResource.locale = locale
    return String(localized: sortedByResource)
  }

  private var hasActiveFilters: Bool {
    showsSort || !filters.summaryItems(locale: locale).isEmpty
  }

  /// Choosing Latest also sets the order, so the scope already says it.
  private var showsSort: Bool {
    filters.sort != .top && contentType != .latest
  }

  // MARK: - Name

  private var trimmedName: String {
    searchName.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var suggestedName: String {
    // Keep the user's own casing ("iOS", "#WWDC"); only shorten long queries.
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    var name = trimmed.count > 30 ? String(trimmed.prefix(30)) + "…" : trimmed

    if let summary = filters.summaryItems(locale: locale).first {
      name += " (\(summary.text))"
    }

    return name
  }

  private func saveSearch() {
    guard !trimmedName.isEmpty else { return }

    onSave(trimmedName)
    dismiss()
  }
}

private struct SaveSearchTitleStyle: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.toolbarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}

#if DEBUG
  #Preview {
    AsyncPreviewContent { _ in
      SaveSearchSheet(
        query: "artificial intelligence",
        filters: SearchFilterState(),
        onSave: { _ in }
      )
    }
  }
#endif
